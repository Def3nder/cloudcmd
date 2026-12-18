# Papierkorb je Dateisystem – Stand und Übergabe

Fork `github.com/Def3nder/cloudcmd` (Upstream `coderaiser/cloudcmd`, Version 20.0.2, `engines.node >= 24.24.0`).
Stand: 2026-12-18. Diese Datei ersetzt die frühere `UEBERGABE.md` (Aufgabenbeschreibung). Sie hält fest, was gebaut wurde, was
entschieden wurde, was geprüft ist und was nicht. Ralf schreibt Deutsch, Skripte und Kommentare in `install.sh`/`update.sh` sind
deutsch, Code und README des Forks englisch.

## 1. Kurzfassung

- Der Fork ergänzt Cloud Commander um einen **serverseitigen Papierkorb** (`CLOUDCMD_TRASH`, `CLOUDCMD_TRASH_PATH`). Er läuft auf einem
  Debian-LXC (Proxmox) als eigene Anwendung neben WebArchiv, eingerichtet mit `install.sh` und `update.sh`.
- Früher ging der Papierkorb nur innerhalb **eines** Dateisystems; Löschen auf einer anderen Disk endete mit
  `EXDEV: Cannot move to trash across filesystems (test.txt)`. Das ist gelöst: Mit `trashPerFilesystem` bekommt jedes Dateisystem
  unter der Wurzel einen eigenen Papierkorb `.Trash-<uid>`.
- **Auf dem LXC bestätigt (Ralf):** Update lief durch, Löschen funktioniert auf `www` und `audio`, `.Trash-1000` ist in der Dateiliste
  ausgeblendet. Der WebArchiv-Scanner (`scanDir`) überspringt laut Ralf inzwischen Punkt-Ordner (in WebArchiv erledigt, hier nicht
  geprüft).

## 2. Stand des Repositorys

- Kette auf `master`:
  - `92707901` feature: trash: add configurable server-side trash
  - `18909239` feature: trash: add file panel for deleted items
  - `ecfc253a`, `c84ccc2e` / `ad0447b8` chore: install: Fork installierbar machen, `restafary` auf Ralfs Fork gepinnt (PR #1)
  - `6314a02e` chore: install: add install.sh and update.sh to run as a standalone LXC service
  - `6ec1a488` Passwort 8 Zeichen
  - `a394b17a` feature: trash: add a trash for each filesystem (PR #2, Merge `89bd4e23`)
  - `841cf33b` feature: trash: hide the trash folder of a filesystem in the file panel (PR #3, Merge `1fa7fa8b`)
- Commit-Stil: `feature: <bereich>: …`, `chore: <bereich>: …` (wie Upstream), Co-Authored-By-Zeile gemäß Sitzungsvorgabe.
- **Nie ohne Auftrag committen oder pushen.** Ralf sagt es ausdrücklich („committe und pushe“). Pull Requests nur auf Wunsch.
- `package-lock.json` ist gitignored, es gibt keine festgeschriebenen Abhängigkeiten, `npm ci` geht nicht. Im Arbeitsverzeichnis liegen
  außerdem `graft/`, `.claude/`, `worktrees/` (Werkzeugordner, nicht Teil des Projekts).
- `restafary` kommt aus Ralfs Fork `Def3nder/node-restafary` (Commit `76e0e0a9`, Branch `trash-windows-root`); er exportiert
  `supportsRemoveHook`, ohne das `server/cloudcmd.js` bei eingeschaltetem Papierkorb beim Start abbricht.

## 3. Zielbild auf dem LXC

| Was | Wert |
|---|---|
| Anwendung | `/opt/cloudcmd` (Git-Clone von `https://github.com/Def3nder/cloudcmd.git`, öffentlich) |
| Dienst | systemd `cloudcmd`, Benutzer `ralf`, Port **3010**, `node /opt/cloudcmd/bin/cloudcmd.js --no-show-config` |
| Wurzel des Dateimanagers | `/var/lib/cloudcmd/files-root` (`CLOUDCMD_ROOT`) |
| Papierkorb der Wurzelplatte | `/var/lib/cloudcmd/trash` (Mode 0700, Eigentümer `ralf`, `CLOUDCMD_TRASH_PATH`) |
| Papierkörbe der Disks | `.Trash-1000` oben in jeder eingehängten Disk (Mode 0700, Eigentümer `ralf`) |
| HOME des Dienstes | `/var/lib/cloudcmd/home` (`.cloudcmd.json`/`.cloudcmd.menu.js`) |
| Konfiguration | `/etc/cloudcmd/cloudcmd.env` (root:ralf, 640; `EnvironmentFile`) |
| sudo-Regel | `/etc/sudoers.d/cloudcmd`: nur `systemctl start|stop|restart cloudcmd` ohne Passwort |
| Firewall | UFW: Port 3010 nur für das LAN (Standard `192.168.1.0/24`) |
| Node | System-Node unter `/usr/bin/node`, **>= 24.24.0** |

- WebArchiv ist eine **andere Anwendung** (`/opt/webarchiv-app`, Dienst `webarchiv-app`, Port 3005). Seine Archivdaten liegen auf den
  Disks `/var/lib/webarchiv/www` und `/var/lib/webarchiv/audio`, die Datenablage in `/var/lib/webarchiv/data`.
  **`data/` darf nie über den Dateimanager erreichbar sein.**
- Die Disks hängen per systemd-Drop-in (`sudo systemctl edit cloudcmd`, Datei in `/etc/systemd/system/cloudcmd.service.d/`) unter der
  Wurzel; `install.sh` fasst das nicht an:

  ```ini
  [Service]
  BindPaths=/var/lib/webarchiv/www:/var/lib/cloudcmd/files-root/webarchiv/www
  BindPaths=/var/lib/webarchiv/audio:/var/lib/cloudcmd/files-root/webarchiv/audio
  ReadWritePaths=/var/lib/webarchiv/www /var/lib/webarchiv/audio
  ```

  Zielordner müssen vorher existieren. Die Disks sind getrennte ext4-Dateisysteme (`/dev/mapper/pve-vm--210--disk--0/1/2`).
- Gemessen im Namensraum des Dienstes (`sudo nsenter -t $(systemctl show -p MainPID --value cloudcmd) -m cat /proc/self/mountinfo`):
  `files-root/webarchiv/audio` (`252:38`) und `files-root/webarchiv/www` (`252:34`) sind eigene Dateisysteme, die Wurzelplatte ist
  `252:33`. Außerdem ist `/var/lib/schichtplan` als **Unterordner der Wurzelplatte** (`252:33`) nach `files-root/schichtplan` gebunden:
  gleiches Gerät, deshalb braucht es dort keinen eigenen Papierkorb (Löschen dort sollte schon vorher gegangen sein, nicht ausprobiert).
- Im normalen Benutzer-Namensraum (ohne `nsenter`) sieht man die `BindPaths` **nicht**. Das gilt auch für `update.sh`.

## 4. `install.sh`, `update.sh`, `test/lxc-scripts.js`

Beide Skripte liegen im Wurzelverzeichnis, sind in Git ausführbar (`100755`), `.gitattributes` erzwingt LF für `*.sh`. Konfiguration wird
**gelesen, nie per `source` ausgeführt**.

- `install.sh`: prüft Voraussetzungen (u. a. Node >= `engines.node`), fragt Netz/Passwort/Anmeldename, legt Ordner an (`trash` mit Mode 700),
  erzeugt `/etc/cloudcmd/cloudcmd.env` (**nur wenn sie fehlt**), schreibt die systemd-Unit mit Härtung (`NoNewPrivileges`, `PrivateTmp`,
  `ProtectSystem=strict`, `ProtectHome=true`, `ReadWritePaths=/var/lib/cloudcmd`), die sudo-Regel und die UFW-Regel, ruft `update.sh`.
- Neu für den Papierkorb je Dateisystem: Variable `TRASH_PER_FILESYSTEM` (Standard `1`, `0` schaltet ab), in der Umgebungsvorlage
  `CLOUDCMD_TRASH_PER_FILESYSTEM=true`, Hinweistexte am Anfang und am Ende angepasst.
- `update.sh`: `git pull --ff-only origin master`, Node-Version prüfen, Dienst stoppen,
  `npm install --include=dev --ignore-scripts --allow-remote=root --no-audit --no-fund`, `npm run build:client`, `restafary`-Prüfung,
  `npm prune --omit=dev`, Dienst starten, Prüfung (ohne Zugangsdaten 401, mit 200, `/api/v1/fs/` 200, `/api/v1/trash` 200).
  `FORCE=1` erzwingt den Durchlauf. Die npm-Flags: `--ignore-scripts` (Dev-Abhängigkeiten `gritty` ziehen `node-pty`/`node-llama-cpp`),
  `--allow-remote=root` (npm 12 sperrt Fremdadress-Abhängigkeiten), `--include=dev` + `prune` (rspack braucht Dev-Abhängigkeiten zum Bau).
- `update.sh` liest `CLOUDCMD_TRASH_PER_FILESYSTEM`. `check_trash_layout` warnt bei „anderes Dateisystem“ nur noch **ohne** die
  Einstellung, mit ihr kommt eine Info. Es prüft nur die erste Ebene unter `files-root` und **sieht die `BindPaths` des Dienstes nicht**
  (auch vorher nicht): für `webarchiv/audio`/`www` hat es nie gewarnt. Ob der Papierkorb dort klappt, zeigt nur ein Löschversuch.
- **Wichtig:** Eine vorhandene `cloudcmd.env` wird nicht umgeschrieben. Auf dem LXC musste `CLOUDCMD_TRASH_PER_FILESYSTEM=true` von Hand
  ergänzt werden (`echo 'CLOUDCMD_TRASH_PER_FILESYSTEM=true' | sudo tee -a /etc/cloudcmd/cloudcmd.env`, dann
  `sudo systemctl restart cloudcmd`). Ohne die Zeile bleibt es beim alten `EXDEV`.
- `test/lxc-scripts.js`: 82 Prüfungen mit `supertape`, liest die Skripte als Text und nagelt die Sicherheitsgrenzen fest. Bei jeder
  Änderung an den Skripten mitziehen. Ausführen: `npx tape test/lxc-scripts.js`.

## 5. Wie der Papierkorb funktioniert

Dateien: `server/trash/index.js` (`createTrash`), `server/trash/filesystem.js` (`deviceOf`, `parseMountInfo`, `readMountPoints`),
`server/trash/http.js` (REST), `server/trash/operator.js` (Adapter für die Socket-Löschoperation), `server/trash/transfer.js`
(Kopieren/Wiederherstellen), `client/trash.js` und `css/trash.css` (Panel), `common/cloudfunc.js` (Filter, der `.Trash-<Zahl>` ausblendet).
Tests: `server/trash.spec.js`, `common/cloudfunc.spec.js`, `test-e2e/client/app/trash.spec.js`. Einbindung in `server/cloudcmd.js`
(`initTrash`, `remy: trashOperator(trash.remove)`, `trashHttp`, restafary-Hook), Konfiguration in `server/config.js`
(`isServerSetting`: `trash`, `trashPath`, `trashPerFilesystem`, `root`; `getPublicConfig` lässt `trashPath` aus), CLI/Env in
`bin/cloudcmd.js`, Defaults in `json/config.json`, Hilfe in `json/help.json`, Ausnahme beim Export in `server/distribute/export.js`.

**Grundregeln (`createTrash`, Start bricht bei Verletzung ab):** `trashPath` absolut, vorhanden, Verzeichnis; Papierkorb liegt **außerhalb**
von Wurzel und Anwendung (`overlaps`); unter Unix Eigentümer = Serverbenutzer und `mode & 0o077 == 0`; vor jedem Zugriff dev/ino/uid/mode
unverändert. Löschen: Elternordner per `realpath` auflösen und unter `realRoot` verlangen (Symlinks aus der Wurzel hinaus → `EACCES`), dann
`mkdtemp(item-…)`, `entry.json` (Mode 0600), `rename` nach `payload`. Wiederherstellen/Kopieren per `transfer()`, `restore` nur im selben
Dateisystem. Kein automatisches Leeren.

**Je Dateisystem (`trashPerFilesystem`, Standard aus, nur serverseitig, nur Linux):**
- Dateisystem des Elternordners per `st_dev`. Gleich wie `trashPath` → Haupt-Papierkorb (IDs `item-xxxxxx` wie bisher). Sonst vom Elternordner
  nach oben bis `dev` wechselt oder die Wurzel erreicht ist: dort liegt der Mountpunkt und der Papierkorb `.Trash-<uid>` (Mode 700,
  `mkdir` beim ersten Löschen).
- `.Trash-<uid>` muss ein echtes Verzeichnis sein (kein Link), dem Serverbenutzer gehören, Mode ohne Gruppe/andere haben und auf dem Gerät
  des Mountpunkts liegen; die inode wird nicht festgehalten (Ordner darf neu entstehen). Sonst `EACCES` und die Datei bleibt.
  Lässt er sich nicht anlegen (schreibgeschützt, voll, keine Rechte): Fehler `ENOTRASH` mit Disk und Grund, **nie** stilles Löschen.
- Auflisten: `list()` nimmt `trashPath` plus alle `.Trash-<uid>` unter der Wurzel. Die Mountpunkte kommen bei jedem Aufruf aus
  `/proc/self/mountinfo` (Namensraum des Dienstes, also auch `BindPaths`), gefiltert auf `realRoot`. Ein Mountpunkt hat nur dann einen
  eigenen Papierkorb, wenn sein Gerät weder dem von `trashPath` noch dem seines Elternordners gleicht; doppelte Ordner (gleiche dev:ino)
  zählen einmal.
- IDs: `<10 Zeichen sha256 des Mountpunkts relativ zur Wurzel>~item-xxxxxx`. Der Server findet den Papierkorb über diese Liste, nie über einen
  Pfad vom Client. Der Pfad-Hash bleibt über Neustarts gleich (Gerätenummern nicht). Einträge tragen `filesystem` (z. B. `/webarchiv/audio`).
- Innerhalb eines `.Trash-<uid>` (oder ihn selbst) zu löschen ist `EPERM`. Ausgeblendet wird der Ordner in der Dateiliste durch den Filter in
  `common/cloudfunc.js` (`/^\.Trash-\d+$/`, auch bei angezeigten Punkt-Dateien). **Das betrifft nur die Anzeige**; über den Pfad bleibt er
  erreichbar, Schreibwege sind nicht gesperrt.
- Panel: Ist ein Eintrag von einer anderen Disk dabei, erscheint die Spalte „Disk“, die Statuszeile nennt den Papierkorb.

## 6. Entscheidungen (aus den offenen Fragen)

1. Name/Ort: `.Trash-<uid>` an der Dateisystemgrenze (freedesktop-Stil).
2. Ausblenden: ja (Filter in `cloudfunc.js`), sperren: nur das Löschen im Papierkorb selbst; keine Sperre aller Schreibwege.
3. Standard: im Code **aus**; `install.sh` schreibt für neue Installationen `true`.
4. Nicht anlegbar: Löschen verweigern (`ENOTRASH`).
5. Klein halten: Logik in `server/trash/*`; `server/cloudcmd.js` +1 Zeile, `server/config.js` ±1, `bin/cloudcmd.js` +3, ein Filter in
   `common/cloudfunc.js`.
- Ralf wollte außerdem die **Pfad-Hash-IDs** statt der Gerätenummer.

## 7. Was geprüft ist und was nicht

Geprüft:
- `npx tape server/trash.spec.js test/lxc-scripts.js` unter Windows grün (zweites Dateisystem in den Tests **simuliert** über `deviceOf` und
  `mountPoints`). `common/cloudfunc.spec.js` 26 grün (über eine Kopie, siehe unten). Lint (`putout`) sauber.
- Env-Variable und Flag erreichen `createTrash` (CLI mit eigenem HOME gestartet; unter Windows bricht es dann erwartungsgemäß mit
  „requires Linux“ ab).
- Auf dem LXC (Ralf): Update, Löschen auf `www` und `audio`, `.Trash-1000` ausgeblendet.

**Nicht geprüft:**
- Wiederherstellen und Kopieren aus dem Papierkorb einer Disk **auf dem LXC** (Ralf hat sich dazu nicht geäußert).
- Zwei Tests laufen nur unter Linux und wurden bisher nicht ausgeführt: Mode 0750 am `.Trash-<uid>` und nicht beschreibbare Disk (`ENOTRASH`).
- Die Disk-Spalte im Panel im Browser; die E2E-Tests (`test-e2e`) wurden nicht gestartet.
- Mehrere Disks gleichzeitig mit anderen Randfällen (verschachtelte Mounts, gleiche Disk zweimal gebunden); die Logik ist dafür gebaut, aber nur
  simuliert getestet.

## 8. Hinweise zur Arbeitsweise

- Windows-Entwicklungsrechner: `npm install --include=dev --ignore-scripts --allow-remote=root --no-audit --no-fund`, dann
  `npm run build:client` (sonst startet der Server nicht: `dist/` fehlt). Bind-Mount-/Dateisystem-Logik **nur auf Linux** (LXC oder WSL) wirklich testen.
- Die Arbeitskopie hat CRLF (autocrlf), das Repository LF. `npx putout <Datei>` meldet dadurch auf unveränderten Dateien tausende
  `linebreak-style`-Fehler. **Nie `putout --fix` auf ganze Ordner**: es formatiert fremden Code um (so war `server/cloudcmd.js` einmal
  versehentlich verändert). Stattdessen LF-Kopie linten oder `--fix` nur auf eigene Dateien.
- `common/cloudfunc.spec.js` und `bin/cloudcmd.spec.js` laufen unter Windows nicht unverändert (Pfad aus `new URL(...).pathname`, Skript per
  Shebang). Abhilfe: Kopie mit festem Pfad kurz laufen lassen und wieder löschen.
- Stilregeln des Forks: eine Assertion pro Test, Ergebnis erst in eine Variable, kein `??`, kein `new RegExp`, 4 Leerzeichen in Leerzeilen
  innerhalb von Funktionen.
- Auf dem LXC aktualisieren: `cd /opt/cloudcmd && ./update.sh` (Branch `master`). Das Update zieht nur `master`, Änderungen kommen dort erst nach
  dem Merge an.
- Ralf bevorzugt kurze, ehrliche Rückmeldungen: ausdrücklich sagen, was **nicht** geprüft wurde.

## 9. Offene Punkte

- Wiederherstellen/Kopieren auf dem LXC bestätigen (Abschnitt 7).
- Optional: `update.sh` könnte die `BindPaths` über den Namensraum des Dienstes prüfen; das braucht `nsenter` mit sudo und ist nicht umgesetzt.
- Optional: Papierkorb-Ordner auch gegen Schreibzugriffe sperren (restafary-Fork und `fileop`); bisher nur Anzeige und Löschen im Papierkorb.
- WebArchiv: Ein einzeln gelöschter oder wiederhergestellter Artikel trennt/verbindet Artikel und Medien (gleicher Dateiname); Lesezeichen und
  Teilen-Links hängen am Pfad (anderes Projekt, hier nicht zu ändern).
