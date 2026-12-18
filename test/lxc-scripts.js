import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import test from 'supertape';

// install.sh und update.sh richten den Fork als eigene Anwendung auf einem Debian-LXC ein.
// Der Dienst darf in seiner Wurzel alles schreiben und löschen, deshalb sind die Sicherheitsgrenzen hier festgenagelt.
const path = (name) => fileURLToPath(new URL(`../${name}`, import.meta.url));
const read = (name) => readFileSync(path(name), 'utf8');

const install = read('install.sh');
const update = read('update.sh');

const constant = (script, name) => {
    const regexp = RegExp(`^readonly ${name}=(?:'([^']*)'|"([^"]*)"|(\\S+))$`, 'm');
    const [
        ,
        single,
        double,
        bare,
    ] = script.match(regexp) || [];
    
    return single || double || bare;
};

const sudoLines = update
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => /\bsudo\b/.test(line))
    .filter((line) => !line.startsWith('#'))
    .filter((line) => !/^(log|log_warn|log_error|log_ok|fail|for command in)\b/.test(line));

const [, requiredBlock] = install.match(/^readonly REQUIRED_SETTINGS=\(\n([\s\S]*?)\n\)$/m) || [];
const required = requiredBlock
    .split('\n')
    .map((line) => line
        .trim()
        .replace(/^"|"$/g, ''))
    .sort();

const order = (script, ...parts) => {
    const positions = [];
    
    for (const part of parts) {
        positions.push(script.indexOf(part));
    }
    
    return positions.every((position, index) => position > 0 && (!index || position > positions[index - 1]));
};

const has = (name, script, regexp) => test(`cloudcmd: lxc scripts: ${name}`, (t) => {
    const result = regexp.test(script);
    
    t.ok(result);
    t.end();
});

const hasNot = (name, script, regexp) => test(`cloudcmd: lxc scripts: ${name}`, (t) => {
    const result = regexp.test(script);
    
    t.notOk(result);
    t.end();
});

const same = (name, actual, expected) => test(`cloudcmd: lxc scripts: ${name}`, (t) => {
    t.deepEqual(actual, expected);
    t.end();
});

for (const [file, script] of [
    ['install.sh', install],
    ['update.sh', update],
]) {
    has(
        `${file}: bash shebang`,
        script,
        /^#!\/usr\/bin\/env bash\n/,
    );
    hasNot(`${file}: LF line endings`, script, /\r\n/);
    has(`${file}: strict mode`, script, /^set -Eeuo pipefail$/m);
    hasNot(
        `${file}: reads the configuration,
does not execute it`,
        script,
        /^\s*(source|\.) /m,
    );
    same(`${file}: app directory`, constant(script, 'APP_DIR'), '/opt/cloudcmd');
    same(`${file}: service name`, constant(script, 'SERVICE'), '${SERVICE:-cloudcmd}');
    same(`${file}: default port`, constant(script, 'DEFAULT_PORT'), '3010');
}

same('install.sh: state directory', constant(install, 'STATE_DIR'), '/var/lib/cloudcmd');
same('install.sh: files root', constant(install, 'FILES_DIR'), '${STATE_DIR}/files-root');
same('install.sh: trash directory', constant(install, 'TRASH_DIR'), '${STATE_DIR}/trash');
same('install.sh: configuration directory', constant(install, 'CONF_DIR'), '/etc/cloudcmd');
same('install.sh: configuration file', constant(install, 'ENV_FILE'), '${CONF_DIR}/cloudcmd.env');
same('update.sh: files root', constant(update, 'FILES_DIR'), '/var/lib/cloudcmd/files-root');
same('update.sh: trash directory', constant(update, 'TRASH_DIR'), '/var/lib/cloudcmd/trash');
same('update.sh: configuration file', constant(update, 'ENV_FILE'), '/etc/cloudcmd/cloudcmd.env');
has('install.sh: configuration points to the files root', install, /^CLOUDCMD_ROOT=\$\{FILES_DIR\}$/m);
has('install.sh: configuration points to the trash', install, /^CLOUDCMD_TRASH_PATH=\$\{TRASH_DIR\}$/m);

// createTrash() in server/trash/index.js verlangt: Eigentümer = Serverbenutzer, Mode 700, getrennt von Wurzel und Anwendung.
has('install.sh: trash is private and owned by the service user', install, /sudo install -d -o "\$run_user" -g "\$run_group" -m 700 "\$TRASH_DIR"/);
hasNot('install.sh: trash is not nested in the files root', install, /^readonly TRASH_DIR="\$\{FILES_DIR\}/m);
hasNot('install.sh: trash is not nested in the application', install, /^readonly TRASH_DIR="\$\{APP_DIR\}/m);
has('install.sh: trash is on by default', install, /^readonly TRASH="\$\{TRASH:-1\}"$/m);
has('install.sh: trash path in the configuration is checked', install, /muss CLOUDCMD_TRASH_PATH=\$TRASH_DIR enthalten/);
has('update.sh: reports symlinks and other filesystems below the root', update, /check_trash_layout\(\) \{[\s\S]*?stat -c %d[\s\S]*?-L "\$entry"/);
has('install.sh: a trash for each filesystem is on by default', install, /^readonly TRASH_PER_FILESYSTEM="\$\{TRASH_PER_FILESYSTEM:-1\}"$/m);
has('install.sh: the value of the trash for each filesystem is checked', install, /TRASH_PER_FILESYSTEM muss 0 oder 1 sein/);
has('install.sh: configuration sets the trash for each filesystem', install, /^CLOUDCMD_TRASH_PER_FILESYSTEM=\$\{trash_per_filesystem\}$/m);
has('install.sh: the trash for each filesystem needs the trash', install, /if \(\( TRASH && TRASH_PER_FILESYSTEM \)\); then trash_per_filesystem=true; fi/);
has('update.sh: reads the trash for each filesystem from the configuration', update, /CLOUDCMD_TRASH_PER_FILESYSTEM\)" == true/);
has('update.sh: another filesystem is only a warning without the trash for each filesystem', update, /if \(\( trash_per_filesystem \)\); then\n\s+log [\s\S]*?else\n\s+log_warn "WARNUNG: \$entry liegt auf einem anderen Dateisystem/);

same('install.sh: required settings', required, [
    'CLOUDCMD_AUTH=true',
    'CLOUDCMD_CONFIG_DIALOG=false',
    'CLOUDCMD_CONSOLE=false',
    'CLOUDCMD_ROOT=${FILES_DIR}',
    'CLOUDCMD_TERMINAL=false',
]);

for (const line of [
    'CLOUDCMD_AUTH=true',
    'CLOUDCMD_CONSOLE=false',
    'CLOUDCMD_TERMINAL=false',
    'CLOUDCMD_CONFIG_DIALOG=false',
    'CLOUDCMD_EXPORT=false',
    'CLOUDCMD_IMPORT=false',
    'CLOUDCMD_OPEN=false',
])
    has(`install.sh: writes ${line}`, install, RegExp(`^${line}$`, 'm'));

has('update.sh: refuses to start without the security settings', update, /for setting in CLOUDCMD_AUTH=true CLOUDCMD_CONSOLE=false CLOUDCMD_TERMINAL=false "CLOUDCMD_ROOT=\$\{FILES_DIR\}"; do/);
has('install.sh: password goes to the configuration via stdin', install, /sudo tee "\$ENV_FILE" >\/dev\/null <<EOF/);
has('update.sh: password goes to curl via stdin', update, /printf 'user = "%s"\\n' "\$auth" \| curl -s -K -/);
has('install.sh: configuration is readable for root and the group only', install, /sudo install -o root -g "\$run_group" -m 640 \/dev\/null "\$ENV_FILE"/);
has('install.sh: never opens the service to all addresses', install, /\*\/0 \]\]; then\n\s*fail 'Cloud Commander darf nicht für alle Adressen freigegeben werden\.'/);

const password = RegExp(constant(install, 'PASSWORD_PATTERN'));

same('install.sh: password pattern accepts a long password', password.test('abcdefghij12'), true);
same('install.sh: password pattern rejects a short password', password.test('kurz'), false);

for (const bad of [
    'abcdefghij"12',
    'abcdefghij\\12',
    'abcdefghij$12',
    'abcdefghij 12',
    'abcdefghij`12',
])
    same(
        `install.sh: password pattern rejects ${bad}`,
        password.test(bad),
        false,
    );

has('install.sh: unit writes only below the state directory', install, /^ReadWritePaths=\$\{STATE_DIR\}$/m);
has('install.sh: unit has no new privileges', install, /^NoNewPrivileges=true$/m);
has('install.sh: unit has a private tmp', install, /^PrivateTmp=true$/m);
has('install.sh: unit protects the system', install, /^ProtectSystem=strict$/m);
has('install.sh: unit protects home', install, /^ProtectHome=true$/m);
has('install.sh: unit drops capabilities', install, /^CapabilityBoundingSet=$/m);
has('install.sh: unit reads the configuration', install, /^EnvironmentFile=\$\{ENV_FILE\}$/m);
has('install.sh: unit keeps the settings file out of the user home', install, /^Environment=HOME=\$\{HOME_DIR\}$/m);
has('install.sh: unit does not print the config with the password hash', install, /^ExecStart=\$\{node_bin\} \$\{APP_DIR\}\/bin\/cloudcmd\.js --no-show-config$/m);
has('install.sh: refuses a Node below /home', install, /\[\[ "\$node_bin" != \/home\/\* \]\]/);

same('install.sh: sudoers file', constant(install, 'SUDOERS_FILE'), '/etc/sudoers.d/${SERVICE}');
has('install.sh: sudo rule only for start, stop and restart', install, /for action in start stop restart; do\n\s*sudoers_cmds\+=\("\$\{bin\} \$\{action\} \$\{SERVICE\}"\)/);
same('install.sh: sudo rule is checked before it is installed', order(install, 'sudo visudo -cqf "$sudoers_tmp"', 'sudo install -o root -g root -m 440 "$sudoers_tmp" "$SUDOERS_FILE"'), true);

same('update.sh: sudo only for the service', sudoLines, [
    'if sudo -n -l systemctl stop "$SERVICE" >/dev/null 2>&1 && sudo -n -l systemctl start "$SERVICE" >/dev/null 2>&1; then',
    'sudo -v',
    'sudo systemctl stop "$SERVICE"',
    'sudo systemctl start "$SERVICE"',
]);

same('update.sh: branch', constant(update, 'BRANCH'), 'master');
same('update.sh: pulls, stops, installs, builds, prunes, starts', order(update, 'git pull --ff-only origin "$BRANCH"', 'sudo systemctl stop "$SERVICE"', 'npm install --include=dev --ignore-scripts --allow-remote=root', 'npm run build:client', 'npm prune --omit=dev', 'sudo systemctl start "$SERVICE"'), true);
has('update.sh: takes the Node version from package.json', update, /min_node=\$\(node -p 'require\(process\.argv\[1\]\)\.engines\.node/);
has('install.sh: takes the Node version from package.json', install, /min_node=\$\(node -p 'require\(process\.argv\[1\]\)\.engines\.node/);
has('update.sh: checks the built browser files', update, /\[\[ -f dist\/cloudcmd\.js \]\] \|\| fail/);
has('update.sh: checks the restafary delete hook', update, /supportsRemoveHook/);
has('update.sh: expects 401 without credentials', update, /elif \[\[ "\$without" != 401 \]\]/);
has('update.sh: fails when the service answers without credentials', update, /OHNE Anmeldung \(200\)/);
has('update.sh: checks the trash API', update, /\/api\/v1\/trash/);
has('install.sh: runs update.sh with FORCE=1', install, /env SERVICE="\$SERVICE" FORCE=1 "\$APP_DIR\/update\.sh"/);

for (const name of ['install.sh', 'update.sh']) {
    test(`cloudcmd: lxc scripts: ${name}: bash syntax`, (t) => {
        const {error, status} = spawnSync('bash', ['-n', path(name)]);
        
        if (error)
            return t.end();
        
        t.equal(status, 0);
        t.end();
    });
}
