import {once} from 'node:events';
import {createServer} from 'node:http';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {
    mkdir,
    mkdtempDisposable,
    readFile,
    realpath,
    rmdir,
    symlink,
    writeFile,
} from 'node:fs/promises';
import {tryToCatch} from 'try-to-catch';
import {Server} from 'socket.io';
import {io} from 'socket.io-client';
import express from 'express';
import {test} from 'supertape';
import * as restafary from 'restafary';
import cloudcmd, {
    createConfigManager,
} from './cloudcmd.js';
import {createTrash} from './trash/index.js';

async function withTrash(run) {
    await using fixture = await mkdtempDisposable(join(await realpath(tmpdir()), 'cloudcmd-trash-'));
    const root = join(fixture.path, 'files');
    const trashPath = join(fixture.path, 'trash');
    
    await mkdir(root);
    await mkdir(trashPath, {
        mode: 0o700,
    });
    await mkdir(join(root, 'a'));
    await mkdir(join(root, 'b'));
    await writeFile(join(root, 'a', 'test.txt'), 'first');
    await writeFile(join(root, 'b', 'test.txt'), 'second');
    
    const options = {
        root,
        trashPath,
    };
    
    await run({
        root,
        trashPath,
        trash: createTrash(options),
        options,
    });
}

test('trash: retains distinct IDs and deletion times for equal names after reopening', async (t) => {
    await withTrash(async ({options, root, trash}) => {
        await trash.remove(join(root, 'a', 'test.txt'));
        await trash.remove(join(root, 'b'), ['test.txt']);
        
        const [first, second] = await createTrash(options).list();
        const result = {
            paths: [first.path, second.path].sort(),
            distinct: first.id !== second.id,
            newestFirst: Date.parse(first.deletedAt) >= Date.parse(second.deletedAt),
        };
        
        const expected = {
            paths: ['/a/test.txt', '/b/test.txt'],
            distinct: true,
            newestFirst: true,
        };
        
        t.deepEqual(result, expected);
    });
    
    t.end();
});

test('trash: copies a directory and restores it without consuming the copy', async (t) => {
    await withTrash(async ({root, trash}) => {
        await mkdir(join(root, 'out'));
        await trash.remove(join(root, 'a'));
        const [entry] = await trash.list();
        await trash.copy(entry.id, '/out');
        const afterCopy = await trash.list();
        await trash.restore(entry.id);
        const result = {
            copy: await readFile(join(root, 'out', 'a', 'test.txt'), 'utf8'),
            restored: await readFile(join(root, 'a', 'test.txt'), 'utf8'),
            afterCopy,
            afterRestore: await trash.list(),
        };
        
        const expected = {
            copy: 'first',
            restored: 'first',
            afterCopy: [entry],
            afterRestore: [],
        };
        
        t.deepEqual(result, expected);
    });
    
    t.end();
});

test('trash: restore and copy leave the entry and existing targets intact on a conflict', async (t) => {
    await withTrash(async ({root, trash}) => {
        const target = join(root, 'a', 'test.txt');
        await trash.remove(target);
        const [entry] = await trash.list();
        await writeFile(target, 'new');
        const [restoreError] = await tryToCatch(trash.restore, entry.id);
        const [copyError] = await tryToCatch(trash.copy, entry.id, '/b');
        
        const result = {
            errors: [restoreError.code, copyError.code],
            original: await readFile(target, 'utf8'),
            copyTarget: await readFile(join(root, 'b', 'test.txt'), 'utf8'),
            list: await trash.list(),
        };
        
        const expected = {
            errors: ['EEXIST', 'EEXIST'],
            original: 'new',
            copyTarget: 'second',
            list: [entry],
        };
        
        t.deepEqual(result, expected);
    });
    
    t.end();
});

test('trash: rejects a directory link escaping the root', async (t) => {
    await withTrash(async ({root, trashPath, trash}) => {
        const outside = join(trashPath, 'outside.txt');
        await writeFile(outside, 'outside');
        await symlink(trashPath, join(root, 'alias'), 'junction');
        const [removeError] = await tryToCatch(trash.remove, join(root, 'alias', 'outside.txt'));
        await trash.remove(join(root, 'a', 'test.txt'));
        const [entry] = await trash.list();
        const [copyError] = await tryToCatch(trash.copy, entry.id, '/alias');
        const result = [removeError.code, copyError.code, await readFile(outside, 'utf8')];
        
        const expected = [
            'EACCES',
            'EACCES',
            'outside',
        ];
        
        t.deepEqual(result, expected);
    });
    
    t.end();
});

test('trash: a missing original directory leaves the entry available for copy', async (t) => {
    await withTrash(async ({root, trash}) => {
        await trash.remove(join(root, 'a', 'test.txt'));
        const [entry] = await trash.list();
        await rmdir(join(root, 'a'));
        const [error] = await tryToCatch(trash.restore, entry.id);
        await trash.copy(entry.id, '/');
        const result = {
            code: error.code,
            copy: await readFile(join(root, 'test.txt'), 'utf8'),
            remaining: await trash.list(),
        };
        
        const expected = {
            code: 'ENOENT',
            copy: 'first',
            remaining: [entry],
        };
        
        t.deepEqual(result, expected);
    });
    
    t.end();
});

const config = () => createConfigManager();

const jsonHeaders = {
    'Content-Type': 'application/json',
};

if (!restafary.supportsRemoveHook)
    test('trash: startup rejects a restafary version without the remove hook', (t) => {
        const [error] = tryStartupWithoutHook();
        
        t.match(error.message, 'requires a restafary version with the custom remove hook');
        t.end();
    });
else
    test('trash: HTTP DELETE and the fileop socket use the same trash', async (t) => {
        await withTrash(async ({options, root}) => {
            const app = express();
            const server = createServer(app);
            const socket = new Server(server);
            const manager = config();
            
            const middleware = cloudcmd({
                config: {
                    ...options,
                    trash: true,
                    auth: false,
                    console: false,
                    terminal: false,
                },
                configManager: manager,
                socket,
            });
            
            app.use(middleware);
            server.listen(0, '127.0.0.1');
            await once(server, 'listening');
            const url = `http://127.0.0.1:${server.address().port}`;
            
            try {
                const deleted = await fetch(`${url}/api/v1/fs/a/test.txt`, {
                    method: 'DELETE',
                });
                
                await deleted.text();
                await removeWithSocket(url, '/b', ['test.txt']);
                const listed = await fetch(`${url}/api/v1/trash`);
                const entries = await listed.json();
                const [entry] = entries;
                
                await mkdir(join(root, 'out'));
                const copied = await fetch(`${url}/api/v1/trash/copy`, {
                    method: 'POST',
                    headers: jsonHeaders,
                    body: JSON.stringify({
                        id: entry.id,
                        to: '/out',
                    }),
                });
                
                await copied.text();
                
                const restored = await fetch(`${url}/api/v1/trash/restore`, {
                    method: 'POST',
                    headers: jsonHeaders,
                    body: JSON.stringify({
                        id: entry.id,
                    }),
                });
                
                await restored.text();
                const browserConfig = await (await fetch(`${url}/api/v1/config`)).json();
                
                const patch = await fetch(`${url}/api/v1/config`, {
                    method: 'PATCH',
                    body: JSON.stringify({
                        trash: false,
                        name: 'changed',
                    }),
                });
                
                await patch.text();
                const result = {
                    status: [
                        deleted.status,
                        listed.status,
                        copied.status,
                        restored.status,
                        patch.status,
                    ],
                    paths: entries
                        .map(({path}) => path)
                        .sort(),
                    restored: await readFile(join(root, entry.path.slice(1)), 'utf8'),
                    copied: await readFile(join(root, 'out', 'test.txt'), 'utf8'),
                    trashPathVisible: 'trashPath' in browserConfig,
                    remoteChangeApplied: manager('name') === 'changed' || !manager('trash'),
                };
                
                const expected = {
                    status: [
                        200,
                        200,
                        200,
                        200,
                        404,
                    ],
                    paths: ['/a/test.txt', '/b/test.txt'],
                    restored: entry.path === '/a/test.txt' ? 'first' : 'second',
                    copied: entry.path === '/a/test.txt' ? 'first' : 'second',
                    trashPathVisible: false,
                    remoteChangeApplied: false,
                };
                
                t.deepEqual(result, expected);
            } finally {
                await socket.close();
            }
        });
        
        t.end();
    });

function tryStartupWithoutHook() {
    try {
        cloudcmd({
            config: {
                trash: true,
            },
            configManager: config(),
        });
        return [];
    } catch(error) {
        return [error];
    }
}

async function removeWithSocket(url, directory, names) {
    const client = io(`${url}/fileop`, {
        reconnection: false,
    });
    
    try {
        const accepted = once(client, 'accept');
        await once(client, 'connect');
        client.emit('auth', '', '');
        await accepted;
        const nextId = once(client, 'id');
        
        client.emit('operation', 'remove', directory, names);
        const [id] = await nextId;
        const ended = once(client, `${id}#end`);
        
        const failed = once(client, `${id}#error`).then(([error]) => {
            throw Error(error);
        });
        
        client.emit(`${id}#start`);
        await Promise.race([ended, failed]);
    } finally {
        client.close();
    }
}
