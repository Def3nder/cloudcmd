import {lstatSync, realpathSync} from 'node:fs';
import process from 'node:process';
import {
    lstat,
    mkdtemp,
    readdir,
    readFile,
    realpath,
    rename,
    rm,
    stat,
    writeFile,
} from 'node:fs/promises';
import {
    basename,
    dirname,
    isAbsolute,
    join,
    relative,
    resolve,
    sep,
} from 'node:path';
import {tryToCatch} from 'try-to-catch';
import {transfer} from './transfer.js';

const isUndefined = (a) => typeof a === 'undefined';

const {getuid, platform} = process;
const isWindows = platform === 'win32';
const itemId = /^item-[a-z\d]{6,}$/i;
const isString = (a) => typeof a === 'string';

export function trashError(code, message) {
    return Object.assign(Error(message), {
        code,
    });
}

function contains(dir, file) {
    const path = relative(dir, file);
    return !isAbsolute(path) && path !== '..' && !path.startsWith(`..${sep}`);
}

function overlaps(a, b) {
    return contains(a, b) || contains(b, a);
}

async function saveEntry(dir, from, payload, data) {
    await writeFile(join(dir, 'entry.json'), JSON.stringify(data), {
        flag: 'wx',
        mode: 0o600,
        flush: true,
    });
    await rename(from, payload);
}

function checkName(name) {
    if (!isString(name) || !name || name === '.' || name === '..' || /[/\0]/.test(name))
        throw trashError('EINVAL', 'Invalid file name');
    
    if (isWindows && (/[\\:]/.test(name) || /[. ]$/.test(name)))
        throw trashError('EINVAL', 'Invalid file name');
}

function splitPath(path) {
    if (!isString(path) || !path.startsWith('/'))
        throw trashError('EINVAL', 'Expected a path relative to the file panel root');
    
    const parts = [];
    
    for (const name of path.split('/')) {
        if (!name)
            continue;
        
        checkName(name);
        parts.push(name);
    }
    
    return parts;
}

async function exists(path) {
    const [error] = await tryToCatch(lstat, path);
    
    if (error?.code === 'ENOENT')
        return false;
    
    if (error)
        throw error;
    
    return true;
}

export function createTrash({root, trashPath, publicPath}) {
    if (!isString(trashPath) || !isAbsolute(trashPath))
        throw Error('trashPath must be an absolute path');
    
    if (isWindows && root === '/')
        throw Error('Trash requires a file panel root on one drive');
    
    const rootPath = resolve(root);
    const realRoot = realpathSync(rootPath);
    const storage = realpathSync(trashPath);
    const storageStat = lstatSync(storage);
    
    if (!lstatSync(realRoot).isDirectory() || !storageStat.isDirectory())
        throw Error('The file panel root and trashPath must be directories');
    
    if (overlaps(realRoot, storage) || publicPath && overlaps(realpathSync(publicPath), storage))
        throw Error('trashPath must be separate from the file panel root and the application files');
    
    if (getuid && (storageStat.uid !== getuid() || storageStat.mode & 0o077))
        throw Error('trashPath must be owned by the server user with permissions 0700');
    
    const busy = new Set();
    
    async function checkStorage() {
        const info = await lstat(storage);
        
        if (!info.isDirectory() || info.dev !== storageStat.dev || info.ino !== storageStat.ino || getuid && (info.uid !== getuid() || info.mode & 0o077))
            throw trashError('EACCES', 'The trash directory has changed');
    }
    
    async function checkDir(dir) {
        const canonical = await realpath(dir);
        
        if (!contains(realRoot, canonical) || !(await stat(canonical)).isDirectory())
            throw trashError('EACCES', 'Directory is outside the file panel root or is not a directory');
        
        return canonical;
    }
    
    async function move(source) {
        await checkStorage();
        const path = resolve(source);
        const base = contains(rootPath, path) ? rootPath : realRoot;
        
        if (!contains(base, path) || !relative(base, path))
            throw trashError('EACCES', 'Cannot move this path to trash');
        
        const name = basename(path);
        checkName(name);
        
        const parent = await checkDir(dirname(path));
        const from = join(parent, name);
        const info = await lstat(from);
        
        if (!info.isFile() && !info.isDirectory() && !info.isSymbolicLink())
            throw trashError('ENOTSUP', 'This file type cannot be moved to trash');
        
        const dir = await mkdtemp(join(storage, 'item-'));
        const payload = join(dir, 'payload');
        
        const data = {
            root: realRoot,
            path: '/' + relative(base, path)
                .split(sep)
                .join('/'),
            deletedAt: new Date().toISOString(),
            type: info.isDirectory() ? 'directory' : info.isSymbolicLink() ? 'link' : 'file',
            size: info.size,
        };
        
        const [error] = await tryToCatch(saveEntry, dir, from, payload, data);
        
        if (error) {
            if (!await exists(payload))
                await tryToCatch(rm, dir, {
                    recursive: true,
                    force: true,
                });
            
            throw error;
        }
    }
    
    async function removeFiles(path, names) {
        if (isUndefined(names))
            return await move(path);
        
        if (!Array.isArray(names))
            throw trashError('EINVAL', 'Expected an array of file names');
        
        for (const name of names)
            checkName(name);
        
        for (const name of names)
            await move(join(path, name));
    }
    
    async function remove(path, names) {
        const [error] = await tryToCatch(removeFiles, path, names);
        
        if (error?.code === 'EXDEV')
            throw trashError('EXDEV', 'Cannot move to trash across filesystems');
        
        if (error?.path)
            throw trashError(error.code, `Could not move to trash (${error.code})`);
        
        if (error)
            throw error;
    }
    
    async function read(id) {
        if (!isString(id) || !itemId.test(id))
            throw trashError('EINVAL', 'Invalid trash entry ID');
        
        const dir = join(storage, id);
        const payload = join(dir, 'payload');
        const info = await lstat(dir);
        
        if (!info.isDirectory() || !await exists(payload))
            throw trashError('ENOENT', 'Trash entry not found');
        
        const record = JSON.parse(await readFile(join(dir, 'entry.json'), 'utf8'));
        
        if (record.root !== realRoot)
            throw trashError('ENOENT', 'Trash entry not found');
        
        const parts = splitPath(record.path);
        const name = parts.pop();
        
        checkName(name);
        
        if (!isString(record.deletedAt) || !Number.isFinite(Date.parse(record.deletedAt)))
            throw trashError('EIO', 'Invalid trash entry metadata');
        
        const entry = {
            id,
            name,
            path: record.path,
            deletedAt: record.deletedAt,
            type: record.type,
            size: record.size,
        };
        
        return {
            dir,
            payload,
            entry,
            parts,
        };
    }
    
    async function list() {
        await checkStorage();
        const result = [];
        
        for (const id of await readdir(storage)) {
            if (!itemId.test(id))
                continue;
            
            const [error, data] = await tryToCatch(read, id);
            
            if (error?.code === 'ENOENT')
                continue;
            
            if (error)
                throw error;
            
            result.push(data.entry);
        }
        
        return result.sort((a, b) => b.deletedAt.localeCompare(a.deletedAt) || a.id.localeCompare(b.id));
    }
    
    async function transferEntry(id, to, restore) {
        await checkStorage();
        const {
            dir,
            payload,
            entry,
            parts,
        } = await read(id);
        const target = restore ? parts : splitPath(to);
        const destinationDir = await checkDir(join(realRoot, ...target));
        const destination = join(destinationDir, entry.name);
        
        if (restore && (await lstat(payload)).dev !== (await stat(destinationDir)).dev)
            throw trashError('EXDEV', 'Cannot restore across filesystems');
        
        await transfer(payload, destination);
        
        if (restore) {
            const retired = join(storage, `restored-${id}`);
            await rename(dir, retired);
            await tryToCatch(rm, retired, {
                recursive: true,
                force: true,
            });
        }
        
        return entry;
    }
    
    async function send(id, to, restore = false) {
        if (busy.has(id))
            throw trashError('EBUSY', 'Trash entry is already in use');
        
        busy.add(id);
        const [error, entry] = await tryToCatch(transferEntry, id, to, restore);
        
        busy.delete(id);
        
        if (error)
            throw error;
        
        return entry;
    }
    
    return {
        remove,
        list,
        copy: async (id, to) => await send(id, to),
        restore: async (id) => await send(id, null, true),
    };
}
