import {readFile, stat} from 'node:fs/promises';

// st_dev of a directory, what tells two filesystems apart
export const deviceOf = async (path) => (await stat(path)).dev;

// mountinfo escapes space, tab, newline and backslash as \040, \011, \012, \134
const unescape = (path) => path.replace(/\\([0-7]{3})/g, (a, code) => String.fromCharCode(Number.parseInt(code, 8)));

export function parseMountInfo(text) {
    const mounts = [];
    
    for (const line of text.split('\n')) {
        const mountPoint = line
            .trim()
            .split(' ')[4];
        
        if (mountPoint)
            mounts.push(unescape(mountPoint));
    }
    
    return mounts;
}

// the mounts of the process itself, so bind mounts of a systemd unit are included
export async function readMountPoints() {
    return parseMountInfo(await readFile('/proc/self/mountinfo', 'utf8'));
}
