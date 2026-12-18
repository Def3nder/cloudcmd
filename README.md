# Cloud Commander v20.0.2 [![Build Status][BuildStatusIMGURL]][BuildStatusURL] [![Codacy][CodacyIMG]][CodacyURL] [![Gitter][GitterIMGURL]][GitterURL] [![Deploy on InstaPods][DeployInstaPodsIMG]][DeployInstaPodsURL] [![Support][SUPPORT_IMG]][SupportURL]

### [Main][MainURL] [Blog][BlogURL] [Support][SupportURL] [Demo][DemoURL]

[MainURL]: https://cloudcmd.io "Main"
[BlogURL]: https://blog.cloudcmd.io "Blog"
[SupportURL]: https://opencollective.com/cloudcmd
[DemoURL]: https://cloudcmd-zdp6.onrender.com
[NPM_INFO_IMG]: https://nodei.co/npm/cloudcmd.png
[SUPPORT_IMG]: https://opencollective.com/cloudcmd/tiers/badge.svg
[BuildStatusURL]: https://github.com/coderaiser/cloudcmd/actions/workflows/nodejs.yml "Build Status"
[BuildStatusIMGURL]: https://github.com/coderaiser/cloudcmd/actions/workflows/nodejs.yml/badge.svg
[CodacyURL]: https://www.codacy.com/app/coderaiser/cloudcmd
[CodacyIMG]: https://api.codacy.com/project/badge/Grade/ddda78be780549ce8754f8d47a8c0e36
[GitterURL]: https://gitter.im/cloudcmd/hello
[GitterIMGURL]: https://img.shields.io/gitter/room/coderaiser/cloudcmd.js.svg
[DeployInstaPodsIMG]: https://img.shields.io/badge/deploy%20on-InstaPods-blue
[DeployInstaPodsURL]: https://app.instapods.com/dashboard/pods/create?app=cloudcmd&ref=cloudcmd

**Cloud Commander** a file manager for the web with console and editor.

![Cloud Commander](https://cloudcmd.io/img/logo/cloudcmd.png "Cloud Commander")

## Install

### Install the fork on an LXC

#### As a service with `install.sh` and `update.sh` (Debian LXC, systemd)

Use Node.js 24.24.0 or newer, npm, Git, and curl in the container. Run the
scripts as the account that will run Cloud Commander (not as root).

```sh
sudo install -d -o "$USER" -g "$USER" /opt/cloudcmd
git clone https://github.com/Def3nder/cloudcmd.git /opt/cloudcmd
cd /opt/cloudcmd && ./install.sh
```

`install.sh` creates `/var/lib/cloudcmd/files-root` (the file panel root),
`/var/lib/cloudcmd/trash` (mode 0700, owned by the service account) and
`/var/lib/cloudcmd/home`, writes `/etc/cloudcmd/cloudcmd.env` (login required,
console, terminal and config dialog off, trash on, one trash for each disk), installs the systemd unit
`cloudcmd` (it may write only below `/var/lib/cloudcmd`), a sudo rule for
starting and stopping just that service, and a UFW rule for your LAN (default
`192.168.1.0/24`, port 3010), then runs `update.sh`. Set a password with
`FM_PASSWORD=…`, skip the trash with `TRASH=0` and use a single trash with
`TRASH_PER_FILESYSTEM=0`.

`update.sh` pulls `master`, runs `npm install --include=dev` (npm builds the browser
assets with the `prepare` script, a few minutes), prunes the build tools, restarts
the service and checks that the login works (401 without, 200 with credentials),
that the root is readable and that the trash answers. `FORCE=1 ./update.sh` runs
even without a new commit.

Keep Cloud Commander in the LAN or behind a VPN. It can write and delete
everything in the root. A disk mounted below `files-root` has its own filesystem.
With `CLOUDCMD_TRASH_PER_FILESYSTEM=true` (the default of `install.sh`) deleting
there moves the item into the trash of that disk, see
[Trash for each filesystem](#trash-for-each-filesystem). Without it deleting there
fails with "Cannot move to trash across filesystems" (the file stays). An
existing `/etc/cloudcmd/cloudcmd.env` is not rewritten: add
`CLOUDCMD_TRASH_PER_FILESYSTEM=true` to it and restart the service.
`update.sh` reports such cases for the folders directly below the root.

To put disks below the root without Proxmox mount points, add a systemd drop-in
with `sudo systemctl edit cloudcmd`. Create each target folder first:

```ini
[Service]
BindPaths=/var/lib/webarchiv/www:/var/lib/cloudcmd/files-root/webarchiv/www
BindPaths=/var/lib/webarchiv/audio:/var/lib/cloudcmd/files-root/webarchiv/audio
ReadWritePaths=/var/lib/webarchiv/www /var/lib/webarchiv/audio
```

#### By hand

```sh
mkdir -p "$HOME/cloudcmd-app"
cd "$HOME/cloudcmd-app"
npm install 'git+https://github.com/Def3nder/cloudcmd.git#master'
```

The Git installation builds the browser assets and installs the pinned
`restafary` fork from `Def3nder/node-restafary` (branch `trash-windows-root`:
DELETE hook and absolute Windows root paths). From a local clone of `master`,
`npm install --include=dev` installs the dependencies and builds the assets.
npm 12 blocks Git and URL dependencies by default. The fork and `restafary`
are both such dependencies, so allow them for this one command:

```sh
npm install --allow-git=all --allow-remote=all 'git+https://github.com/Def3nder/cloudcmd.git#master'
```

From a local clone, `npm install --include=dev --allow-remote=root` is enough.
With npm 11 or older, the flags are not needed.

```sh
install -d -m 0700 "$HOME/cloudcmd-data/files" "$HOME/cloudcmd-data/trash"
IP=127.0.0.1 "$HOME/cloudcmd-app/node_modules/.bin/cloudcmd" \
    --port 8000 --no-open --no-console --no-terminal \
    --root "$HOME/cloudcmd-data/files" --trash --trash-path "$HOME/cloudcmd-data/trash"
```

Use existing data directories if they meet the requirements below. The
example binds to the container's loopback interface. To open it from another
computer, forward the port through an SSH connection to the container.

```sh
ssh -N -L 8000:127.0.0.1:8000 user@LXC_IP
```

Open `http://127.0.0.1:8000` on your computer.

### Install the published upstream package

```
npm i cloudcmd -g
```

## Start

For starting just type in console:

```sh
cloudcmd
```

## How to use?

Open url `http://localhost:8000` in browser.

### Server-side trash

Set `trash: true` and an absolute `trashPath` in the server configuration,
or start Cloud Commander with `--trash --trash-path /data/trash`. Trash is
disabled by default.

Use an explicit file panel root and an existing, private trash directory on
the same filesystem. For example, mount `/data` once and use `/data/files`
as the root and `/data/trash` as the trash directory. Keep the trash outside
the file panel root and the application files. On Unix, give the server user
ownership and mode `0700`. On Windows, restrict access with filesystem ACLs.
Use a persistent volume for the trash. Trash requires a version of
`restafary` that exports `supportsRemoveHook`.

With trash enabled, file panel deletes and HTTP DELETE requests move items
into the trash. A move across filesystems fails with the original intact,
unless the trash is kept for each filesystem.

Choose **Open Trash** from a panel's context menu. The list shows when each
item was deleted, and the original path of the selected item appears below
the list. Press **F5** to copy that item into the other panel's directory,
or choose **Restore** from its context menu to return it to its original
location. **Close Trash** returns the panel to its previous directory.

The server API provides:

| Request | Action |
|---|---|
| `GET /api/v1/trash` | List entries with their IDs, original paths within the root, and deletion times. |
| `POST /api/v1/trash/copy` | Copy an entry using `{"id":"…","to":"/destination"}`. Keep the trash entry. |
| `POST /api/v1/trash/restore` | Restore an entry using `{"id":"…"}` to its original directory. |

Copy and restore require an existing destination directory and a free name.
Send POST requests with `Content-Type: application/json`.
Restore copies the contents before removing the trash entry. A failed
directory transfer can leave a partial destination, with the original entry
still in the trash. This API has no automatic purge.

#### Trash for each filesystem

Moving an item into the trash is a rename, which only works within one
filesystem. Set `trashPerFilesystem: true`, start with `--trash-per-filesystem`
or set `CLOUDCMD_TRASH_PER_FILESYSTEM=true` and each filesystem mounted below
the root gets its own trash: a folder `.Trash-<uid>` (the user ID of the
server user) at the top of that filesystem, private to the server user (mode
`0700`). `trashPath` stays the trash of the filesystem it is on. The setting is
off by default and only the server configuration can change it. It needs Linux,
because the mount points come from `/proc/self/mountinfo` of the server
process, which includes bind mounts of a systemd unit.

- A mount point of the same filesystem as its parent, for example a bind mount
  of a folder, has no trash of its own.
- The trash folder is created on the first delete. If it cannot be created
  because the disk is read-only, full or not writable for the server user, the
  delete fails and the original stays. Nothing is deleted for good.
- An existing `.Trash-<uid>` that is a link, not a directory, owned by someone
  else or open to the group or others is refused.
- The folder lies inside the root. The file panel hides folders named
  `.Trash-<number>`, also when dot files are shown. This only affects the list:
  the folder can still be reached by its path. Moving that folder or anything
  in it to the trash is refused. Other programs that
  read the disk should skip folders that start with a dot.
- **Open Trash** lists the entries of all trash folders together. Entries of
  another filesystem show the folder where the trash lives, and their IDs start
  with a ten character hash of that folder's path, for example
  `3fa9c01b27~item-a1b2c3`. The server finds the trash folder from the ID and
  never trusts a path from the client.
- Restore and copy work as before. Restore needs the original directory on the
  same filesystem as the entry, which is where the entry was deleted.

### View

You will see something similar to this.
![View](https://cloudcmd.io/img/screen/view.png "View")

## Using as Middleware

Cloud Commander could be used as middleware for `node.js` applications based on [socket.io](http://socket.io "Socket.IO") and [express](http://expressjs.com "Express"):

Init `package.json`:

```
npm init -y
```

Install dependencies:

```
npm i cloudcmd express socket.io -S
```

And create `index.js`:

```js
import http from 'node:http';
import {cloudcmd} from 'cloudcmd';
import {Server} from 'socket.io';
import express from 'express';

const app = express();

const port = 1337;
const prefix = '/';

const server = http.createServer(app);
const socket = new Server(server, {
    path: `${prefix}socket.io`,
});

const config = {
    name: 'cloudcmd :)',
};

const filePicker = {
    data: {
        FilePicker: {
            key: 'key',
        },
    },
};

// override option from json/modules.json
const modules = {
    filePicker,
};

const {
    createConfigManager,
    configPath,
} = cloudcmd;

const configManager = createConfigManager({
    configPath,
});

app.use(prefix, cloudcmd({
    socket, // used by Config, Edit (optional) and Console (required)
    config, // config data (optional)
    modules, // optional
    configManager, // optional
}));

server.listen(port);
```

## Docker

The docker images are provided for multiple architectures and types. The following list shows all existing images:

| Architecture   | Type         |
|----------------|--------------|
| amd64          | linux        |
| arm64 (arm/v8) | linux        |
| amd64          | linux-alpine |
| arm64 (arm/v8) | linux-alpine |

`Cloud Commander` could be used as a [docker container](https://hub.docker.com/r/coderaiser/cloudcmd/ "Docker container") this way:

```sh
docker run -it --rm -v ~:/root -v /:/mnt/fs -w=/root -p 8000:8000 coderaiser/cloudcmd
```

Config would be read from home directory, hosts root file system would be mount to `/mnt/fs`,
`8000` port would be exposed to hosts port.

Also you could use [docker compose](https://docs.docker.com/compose/ "Docker Compose") with `docker-compose.yml`:

```yml
version: '2'
services:
  web:
    ports:
      - 8000:8000
    volumes:
      - ~:/root
      - /:/mnt/fs
    image: coderaiser/cloudcmd
```

When you create this file run:

```sh
docker-compose up
```

## Documentation

More documentation you can find on https://cloudcmd.io/.

## Get involved

There is a lot ways to be involved in `Cloud Commander` development:

- support project on patreon: https://patreon.com/coderaiser;
- if you find a bug or got idea to share [create an issue](https://github.com/coderaiser/cloudcmd/issues/new "Create issue");
- if you fixed a bug, typo or implemented new feature [create pull request](https://github.com/coderaiser/cloudcmd/compare "Create pull request");
- if you know languages you can help with [site translations](https://github.com/coderaiser/cloudcmd/wiki "Cloud Commander community wiki");

## License

MIT
