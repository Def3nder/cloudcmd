#!/usr/bin/env bash
#
# Einrichtung von Cloud Commander (Fork Def3nder/cloudcmd, Norton-Commander-Oberfläche im Browser) als eigene
# Anwendung auf einem Debian-LXC. Einmalig, mehrfach aufrufbar.
#   1. Ordner anlegen: /var/lib/cloudcmd/files-root (Wurzel des Dateimanagers), /var/lib/cloudcmd/trash
#      (Papierkorb, Mode 700), /var/lib/cloudcmd/home (Einstellungen), /etc/cloudcmd (Konfiguration)
#   2. Konfiguration /etc/cloudcmd/cloudcmd.env erzeugen (Anmeldung ist Pflicht; Konsole, Terminal und
#      Konfigurationsdialog sind aus; Papierkorb an). Eine vorhandene Datei bleibt unverändert.
#   3. systemd-Dienst cloudcmd anlegen, für den Systemstart anmelden
#   4. sudo-Regel /etc/sudoers.d/cloudcmd: der Benutzer darf NUR diesen Dienst ohne Passwort starten, stoppen und neu
#      starten – update.sh läuft damit ohne Passworteingabe (auch per ssh)
#   5. Port per UFW nur für das eigene Netz (oder eine einzelne Adresse) freigeben
#   6. ./update.sh ausführen (Abhängigkeiten, Browser-Dateien bauen, Start, Prüfung)
#
# Cloud Commander darf in der Wurzel alles schreiben und löschen. Deshalb NICHT ins offene Internet: nur im LAN oder per
# VPN erreichbar machen; über einen Reverse Proxy nur mit Zugriffsliste (nur LAN), HTTPS und Websocket-Unterstützung
# (socket.io für Kopieren, Verschieben, Löschen und Fortschritt).
#
# Papierkorb (CLOUDCMD_TRASH): Der Fork verschiebt gelöschte Dateien mit einem Umbenennen in den Papierkorb. Das geht nur
# innerhalb EINES Dateisystems, und die echten Pfade müssen unter der Wurzel liegen (Verknüpfungen auf andere Orte lehnt
# er ab). Mit CLOUDCMD_TRASH_PER_FILESYSTEM=true (Standard dieses Skripts) legt er für jede unter files-root eingehängte
# Disk einen eigenen Papierkorb an: den Ordner .Trash-<uid> oben in der Disk, nur für den Dienstbenutzer (Mode 700).
# Die Disk muss dafür für den Dienstbenutzer beschreibbar sein. Ohne die Einstellung scheitert Löschen auf einer
# anderen Disk mit "Cannot move to trash across filesystems" – die Datei bleibt unverändert. update.sh weist darauf hin.
#
# Voraussetzung: Node.js passend zu "engines" in package.json (derzeit 24.24 oder neuer), npm, git, curl.
#
# Der Fork ist öffentlich (kein Deploy-Key nötig). Als Benutzer, der den Dienst betreiben soll (z. B. ralf):
#   sudo install -d -o ralf -g ralf /opt/cloudcmd
#   git clone https://github.com/Def3nder/cloudcmd.git /opt/cloudcmd
#   cd /opt/cloudcmd && ./install.sh
#
# Aufruf als normaler Benutzer (nicht root):  ./install.sh
# Optional:
#   FM_PASSWORD='…' ./install.sh                # Anmeldepasswort vorgeben (mind. 8 Zeichen; ohne Angabe: Abfrage bzw. Zufallswert)
#   FM_USER=name   ./install.sh                 # Anmeldename (Standard: der aufrufende Benutzer)
#   ALLOW_FROM=192.168.1.0/24 PORT=3010 ./install.sh   # erlaubtes Netz für die UFW-Regel ('-' = keine Regel), Port
#   TRASH=0 ./install.sh                        # Papierkorb ausgeschaltet (Löschen ist dann endgültig)
#   TRASH_PER_FILESYSTEM=0 ./install.sh         # nur ein Papierkorb (Löschen auf anderen Disks scheitert dann)
#   SUDOERS=0 ./install.sh                      # keine sudo-Regel anlegen (update.sh fragt dann nach dem Passwort)

set -Eeuo pipefail
IFS=$'\n\t'

readonly APP_DIR='/opt/cloudcmd'
readonly SERVICE="${SERVICE:-cloudcmd}"
readonly DEFAULT_PORT=3010
# Wurde PORT beim Aufruf ausdrücklich gesetzt, gilt er auch für eine vorhandene Konfiguration.
port_explicit="${PORT+x}"
initial_port="${PORT:-$DEFAULT_PORT}"
readonly STATE_DIR='/var/lib/cloudcmd'
readonly FILES_DIR="${STATE_DIR}/files-root"
readonly TRASH_DIR="${STATE_DIR}/trash"
readonly HOME_DIR="${STATE_DIR}/home"
readonly CONF_DIR='/etc/cloudcmd'
readonly ENV_FILE="${CONF_DIR}/cloudcmd.env"
readonly DEFAULT_ALLOW_FROM='192.168.1.0/24'
readonly UNIT_FILE="/etc/systemd/system/${SERVICE}.service"
readonly SUDOERS="${SUDOERS:-1}"
readonly TRASH="${TRASH:-1}"
readonly TRASH_PER_FILESYSTEM="${TRASH_PER_FILESYSTEM:-1}"
readonly SUDOERS_FILE="/etc/sudoers.d/${SERVICE}"
# Anmeldepasswort: mindestens 8 Zeichen, ohne Anführungszeichen, Backslash, $, Leerzeichen und Backtick (steht
# in der systemd-Umgebungsdatei in "…").
readonly PASSWORD_PATTERN='^[A-Za-z0-9._~!@#%^*+=:,/?-]{8,}$'
# Diese Werte müssen in der Konfiguration stehen, sonst startet der Dienst nicht (Sicherheitsgrenze).
readonly REQUIRED_SETTINGS=(
  CLOUDCMD_AUTH=true
  CLOUDCMD_CONSOLE=false
  CLOUDCMD_TERMINAL=false
  CLOUDCMD_CONFIG_DIALOG=false
  "CLOUDCMD_ROOT=${FILES_DIR}"
)

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
  log "FEHLER: $*" >&2
  exit 1
}

on_error() {
  local exit_code=$?
  log "FEHLER: Schritt in Zeile ${BASH_LINENO[0]} fehlgeschlagen (Exit-Code ${exit_code})." >&2
  log 'Das Script ist wiederholbar: nach der Korrektur einfach erneut aufrufen.' >&2
  exit "$exit_code"
}
trap on_error ERR

# KEY=Wert aus der systemd-Umgebungsdatei lesen (umschließende Anführungszeichen fallen weg).
env_value() {
  sed -n "s/^[[:space:]]*$1=//p" "$ENV_FILE" | tail -n 1 | sed 's/^"\(.*\)"$/\1/'
}

for command in node npm git sudo systemctl curl sort stat; do
  command -v "$command" >/dev/null 2>&1 || fail "Benötigtes Programm fehlt: $command"
done

[[ ${EUID} -ne 0 ]] || fail 'Bitte als normaler Benutzer (z. B. ralf) starten, nicht als root.'
[[ -d "$APP_DIR/.git" ]] || fail "Kein Git-Repository unter $APP_DIR (siehe Kopf dieses Skripts: git clone)."
[[ -f "$APP_DIR/package.json" && -x "$APP_DIR/update.sh" ]] || fail "$APP_DIR/update.sh fehlt oder ist nicht ausführbar (chmod +x install.sh update.sh)."
[[ -d /run/systemd/system ]] || fail 'systemd ist auf diesem System nicht aktiv.'
[[ "$initial_port" =~ ^[0-9]+$ ]] || fail "Ungültiger Port: $initial_port"
[[ "$TRASH" =~ ^[01]$ ]] || fail 'TRASH muss 0 oder 1 sein.'
[[ "$TRASH_PER_FILESYSTEM" =~ ^[01]$ ]] || fail 'TRASH_PER_FILESYSTEM muss 0 oder 1 sein.'

run_user=$(id -un)
run_group=$(id -gn)
# Die Node-Anforderung steht in package.json (engines) und folgt dem Fork.
min_node=$(node -p 'require(process.argv[1]).engines.node.replace(/^>=\s*/, "")' "$APP_DIR/package.json")
[[ "$min_node" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "engines.node in $APP_DIR/package.json nicht lesbar: $min_node"
node_version=$(node -p 'process.versions.node')
[[ "$(printf '%s\n%s\n' "$min_node" "$node_version" | sort -V | head -n 1)" == "$min_node" ]] \
  || fail "Node.js $min_node oder neuer wird benötigt, gefunden: $node_version. Node aktualisieren (z. B. NodeSource: apt-get install --only-upgrade nodejs)."
node_bin=$(readlink -f "$(command -v node)")
# Die Unit sperrt /home; ein per nvm installiertes Node ist dafür ungeeignet.
[[ "$node_bin" != /home/* ]] || fail "Node liegt unter $node_bin (nvm?). Bitte ein System-Node (/usr/bin/node) installieren."

allow_from="${ALLOW_FROM-}"
if [[ -z "${ALLOW_FROM+x}" ]]; then
  if [[ -t 0 ]]; then
    read -r -p "Netz oder Adresse, die Cloud Commander erreichen darf (UFW; '-' = keine Regel) [$DEFAULT_ALLOW_FROM]: " allow_from
  fi
  allow_from="${allow_from:-$DEFAULT_ALLOW_FROM}"
fi
[[ "$allow_from" == '-' ]] && allow_from=''
if [[ -n "$allow_from" && ! "$allow_from" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]]; then
  fail "Ungültige Adresse für die UFW-Regel: $allow_from"
fi
if [[ "$allow_from" == 0.0.0.0/0 || "$allow_from" == */0 ]]; then
  fail 'Cloud Commander darf nicht für alle Adressen freigegeben werden.'
fi

# Anmeldedaten jetzt abfragen, nicht mitten im Ablauf (nur wenn es noch keine Konfiguration gibt).
username="${FM_USER:-$run_user}"
password="${FM_PASSWORD-}"
generated_password=''
if [[ ! -f "$ENV_FILE" ]]; then
  [[ "$username" =~ ^[A-Za-z0-9._-]+$ ]] || fail "Ungültiger Anmeldename: $username"
  if [[ -z "$password" && -t 0 ]]; then
    read -r -s -p 'Passwort für Cloud Commander (mind. 8 Zeichen; Enter = zufällig erzeugen): ' password
    echo
    if [[ -n "$password" ]]; then
      read -r -s -p 'Passwort wiederholen: ' password_again
      echo
      [[ "$password" == "$password_again" ]] || fail 'Die Passwörter stimmen nicht überein.'
    fi
  fi
  if [[ -z "$password" ]]; then
    password=$(node -e 'process.stdout.write(require("crypto").randomBytes(18).toString("base64url"))')
    generated_password="$password"
  fi
  [[ "$password" =~ $PASSWORD_PATTERN ]] \
    || fail 'Das Passwort braucht mindestens 8 Zeichen aus A-Z a-z 0-9 und . _ ~ ! @ # % ^ * + = : , / ? - (keine Leerzeichen, Anführungszeichen, \ oder $).'
fi

# Sudo-Passwort jetzt abfragen, nicht mitten im Ablauf.
sudo -v

# --- Verzeichnisse --------------------------------------------------------
log "Lege $FILES_DIR, $TRASH_DIR und $HOME_DIR an ..."
sudo install -d -o "$run_user" -g "$run_group" -m 750 "$STATE_DIR" "$FILES_DIR" "$HOME_DIR"
# Der Fork verlangt für den Papierkorb: dem Dienstbenutzer gehörend, Mode 700, getrennt von der Wurzel und der Anwendung.
sudo install -d -o "$run_user" -g "$run_group" -m 700 "$TRASH_DIR"
sudo install -d -o root -g "$run_group" -m 750 "$CONF_DIR"

# --- Konfiguration --------------------------------------------------------
# Außerhalb des Repositorys; systemd lädt sie per EnvironmentFile, update.sh liest sie für die Prüfung nach dem Start.
if [[ ! -f "$ENV_FILE" ]]; then
  log "Erzeuge $ENV_FILE ..."
  trash_enabled=false
  if (( TRASH )); then trash_enabled=true; fi
  trash_per_filesystem=false
  if (( TRASH && TRASH_PER_FILESYSTEM )); then trash_per_filesystem=true; fi
  sudo install -o root -g "$run_group" -m 640 /dev/null "$ENV_FILE"
  # Über stdin, damit das Passwort nicht in der Prozessliste erscheint. Cloud Commander speichert nur einen Hash
  # im Speicher; im Klartext steht es allein in dieser Datei (root:${run_group}, 640).
  sudo tee "$ENV_FILE" >/dev/null <<EOF
# Von install.sh erzeugt. Änderungen wirken nach: sudo systemctl restart ${SERVICE}
# Werte in "..." setzen, wenn sie Sonderzeichen enthalten. Die Zeilen unter "Sicherheit" nicht ändern:
# install.sh und update.sh prüfen sie, der Dienst arbeitet mit Schreibrechten in der ganzen Wurzel.
PORT=${initial_port}
# Nur auf einer Adresse lauschen (Standard: alle; die Firewall begrenzt den Zugriff):
# IP=192.168.1.20

# Anmeldung (HTTP Basic)
CLOUDCMD_USERNAME=${username}
CLOUDCMD_PASSWORD="${password}"

# Wurzel des Dateimanagers: hier Disks einhängen oder Ordner anlegen
CLOUDCMD_ROOT=${FILES_DIR}

# Papierkorb: gleiches Dateisystem wie die gelöschten Dateien, außerhalb der Wurzel, Eigentümer = Dienstbenutzer, Mode 700
CLOUDCMD_TRASH=${trash_enabled}
CLOUDCMD_TRASH_PATH=${TRASH_DIR}
# Für jede unter die Wurzel eingehängte Disk ein eigener Papierkorb (.Trash-<uid> oben in der Disk, Mode 700)
CLOUDCMD_TRASH_PER_FILESYSTEM=${trash_per_filesystem}

# Sicherheit
CLOUDCMD_AUTH=true
CLOUDCMD_CONSOLE=false
CLOUDCMD_TERMINAL=false
CLOUDCMD_CONFIG_DIALOG=false
CLOUDCMD_CONFIG_AUTH=false
CLOUDCMD_CONFIG_PORT=false
CLOUDCMD_CONTACT=false
CLOUDCMD_OPEN=false
CLOUDCMD_EXPORT=false
CLOUDCMD_IMPORT=false

# Anzeige
CLOUDCMD_CONFIRM_COPY=true
CLOUDCMD_CONFIRM_MOVE=true
CLOUDCMD_SHOW_DOT_FILES=true
EOF
else
  log "$ENV_FILE existiert bereits (Anmeldedaten und Papierkorb-Einstellung bleiben unverändert)."
  configured_port=$(env_value PORT)
  if [[ -z "$configured_port" ]]; then
    log "Ergänze PORT=${initial_port} in $ENV_FILE ..."
    printf 'PORT=%s\n' "$initial_port" | sudo tee -a "$ENV_FILE" >/dev/null
  elif [[ "$configured_port" != "$initial_port" ]]; then
    if [[ -n "$port_explicit" ]]; then
      log "Ändere den Port in $ENV_FILE: ${configured_port} -> ${initial_port} ..."
      sudo sed -i "s/^PORT=.*/PORT=${initial_port}/" "$ENV_FILE"
    else
      log "Behalte den eingetragenen Port ${configured_port} (ändern: PORT=... ./install.sh)."
    fi
  fi
fi
unset password password_again
for setting in "${REQUIRED_SETTINGS[@]}"; do
  [[ "$(env_value "${setting%%=*}")" == "${setting#*=}" ]] || fail "$ENV_FILE muss ${setting} enthalten (Sicherheitsgrenze)."
done
if [[ "$(env_value CLOUDCMD_TRASH)" == true ]]; then
  [[ "$(env_value CLOUDCMD_TRASH_PATH)" == "$TRASH_DIR" ]] || fail "$ENV_FILE muss CLOUDCMD_TRASH_PATH=$TRASH_DIR enthalten (angelegt und geschützt von install.sh)."
fi
[[ -n "$(env_value CLOUDCMD_USERNAME)" ]] || fail "$ENV_FILE enthält keinen CLOUDCMD_USERNAME."
[[ "$(env_value CLOUDCMD_PASSWORD)" =~ $PASSWORD_PATTERN ]] || fail "$ENV_FILE enthält kein CLOUDCMD_PASSWORD mit mindestens 8 Zeichen (erlaubte Zeichen: siehe PASSWORD_PATTERN in install.sh)."
service_port=$(env_value PORT)
[[ "$service_port" =~ ^[0-9]+$ ]] || fail "$ENV_FILE enthält keinen gültigen PORT."

# --- systemd-Dienst -------------------------------------------------------
log "Schreibe $UNIT_FILE ..."
unit=$(cat <<EOF
[Unit]
Description=Cloud Commander (Fork Def3nder/cloudcmd)
After=network.target

[Service]
Type=simple
User=${run_user}
Group=${run_group}
WorkingDirectory=${APP_DIR}
EnvironmentFile=${ENV_FILE}
# Cloud Commander liest/schreibt ~/.cloudcmd.json: in einem eigenen Ordner statt im Home des Benutzers.
Environment=HOME=${HOME_DIR}
ExecStart=${node_bin} ${APP_DIR}/bin/cloudcmd.js --no-show-config
Restart=on-failure
RestartSec=5

# Einschränkungen: kein Rechtezuwachs, eigenes /tmp, Dateisystem schreibgeschützt, keine Linux-Capabilities.
# Schreiben darf der Dienst nur unter ${STATE_DIR} (Wurzel samt dort eingehängter Disks, Papierkorb, Einstellungen);
# das Anwendungsverzeichnis ${APP_DIR} bleibt schreibgeschützt.
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
CapabilityBoundingSet=
ReadWritePaths=${STATE_DIR}

[Install]
WantedBy=multi-user.target
EOF
)
if [[ -f "$UNIT_FILE" ]] && [[ "$(cat "$UNIT_FILE")" == "$unit" ]]; then
  log 'Die Dienstdatei ist bereits aktuell.'
else
  printf '%s\n' "$unit" | sudo tee "$UNIT_FILE" >/dev/null
  sudo chmod 644 "$UNIT_FILE"
fi
sudo systemctl daemon-reload
sudo systemctl enable "$SERVICE"
log "Dienst $SERVICE ist für den Systemstart angemeldet."

# --- sudo ohne Passwort, nur für den Dienst -------------------------------
# update.sh muss den Dienst stoppen und starten (npm install ersetzt node_modules). Diese Regel erlaubt genau das
# (und nichts sonst) ohne Passwort.
if [[ "$SUDOERS" == 1 ]]; then
  systemctl_bin=$(readlink -f "$(command -v systemctl)")
  # Debian (usrmerge): /bin/systemctl und /usr/bin/systemctl sind dieselbe Datei; sudo meldet sie
  # über secure_path als /usr/bin/systemctl. Beide Pfade erlauben, damit die Regel sicher greift.
  sudoers_bins=()
  for bin in "$systemctl_bin" /usr/bin/systemctl /bin/systemctl; do
    if [[ ! -x "$bin" ]]; then continue; fi
    seen=0
    for known in "${sudoers_bins[@]}"; do
      if [[ "$known" == "$bin" ]]; then seen=1; fi
    done
    if (( ! seen )); then sudoers_bins+=("$bin"); fi
  done
  sudoers_cmds=()
  for bin in "${sudoers_bins[@]}"; do
    for action in start stop restart; do
      sudoers_cmds+=("${bin} ${action} ${SERVICE}")
    done
  done
  (( ${#sudoers_cmds[@]} )) || fail 'systemctl nicht gefunden – sudo-Regel kann nicht angelegt werden.'
  sudoers_content="# Von install.sh erzeugt: ${run_user} darf den Dienst ${SERVICE} ohne Passwort steuern (für update.sh).
# Entfernen:  sudo rm ${SUDOERS_FILE}
${run_user} ALL=(root) NOPASSWD: $(IFS=','; printf '%s' "${sudoers_cmds[*]}" | sed 's/,/, /g')"
  if sudo test -f "$SUDOERS_FILE" && [[ "$(sudo cat "$SUDOERS_FILE")" == "$sudoers_content" ]]; then
    log "sudo-Regel $SUDOERS_FILE ist bereits aktuell."
  else
    sudoers_tmp=$(mktemp)
    printf '%s\n' "$sudoers_content" > "$sudoers_tmp"
    # Erst prüfen, dann installieren: eine fehlerhafte Datei in sudoers.d würde sudo komplett sperren.
    if ! sudo visudo -cqf "$sudoers_tmp"; then
      rm -f -- "$sudoers_tmp"
      fail 'Die erzeugte sudo-Regel ist ungültig und wurde NICHT installiert.'
    fi
    sudo install -o root -g root -m 440 "$sudoers_tmp" "$SUDOERS_FILE"
    rm -f -- "$sudoers_tmp"
    log "sudo-Regel angelegt: $SUDOERS_FILE ($run_user darf $SERVICE ohne Passwort starten/stoppen)."
  fi
else
  log "Keine sudo-Regel (SUDOERS=0): update.sh fragt nach dem sudo-Passwort."
fi

# --- Port und Firewall ----------------------------------------------------
if ! sudo systemctl is-active --quiet "$SERVICE" && command -v ss >/dev/null 2>&1; then
  if [[ -n $(ss -ltnH "sport = :${service_port}") ]]; then
    # Mit sudo zeigt ss auch Programme anderer Benutzer.
    sudo ss -ltnp "sport = :${service_port}" >&2 || true
    fail "Port $service_port wird bereits von einem anderen Programm benutzt (siehe oben). Anderen Port wählen: PORT=... ./install.sh"
  fi
fi

if [[ -n "$allow_from" ]]; then
  # ufw liegt in /usr/sbin, das für normale Benutzer nicht im PATH steht; sudo findet es.
  if sudo sh -c 'command -v ufw' >/dev/null 2>&1; then
    log "Gebe Port $service_port per UFW nur für $allow_from frei ..."
    sudo ufw allow from "$allow_from" to any port "$service_port" proto tcp
    if sudo ufw status | grep -Eq "^${service_port}(/tcp)?[[:space:]]+ALLOW[[:space:]]+Anywhere"; then
      log "WARNUNG: Es gibt eine allgemeine UFW-Regel für Port $service_port (ALLOW Anywhere). Bitte mit 'sudo ufw status numbered' prüfen und entfernen."
    fi
    sudo ufw status | grep -qi '^Status: active' || log 'Hinweis: UFW ist nicht aktiv, die Regel wirkt erst nach "sudo ufw enable" (vorher SSH freigeben: sudo ufw allow OpenSSH).'
  else
    log "Hinweis: ufw ist nicht installiert. Port $service_port bitte anderweitig auf $allow_from beschränken."
  fi
fi

# --- Abhängigkeiten, Browser-Dateien, Start -------------------------------
log 'Starte update.sh (Abhängigkeiten, Browser-Dateien bauen, Start, Prüfung) ...'
# FORCE=1: voller Durchlauf mit Neustart, denn Unit und Konfiguration können sich eben geändert haben.
env SERVICE="$SERVICE" FORCE=1 "$APP_DIR/update.sh"

cat <<EOF

Einrichtung abgeschlossen. Cloud Commander lauscht auf Port ${service_port} (HTTP).

Aufruf:        http://<IP-dieses-Servers>:${service_port}/   (Anmeldename: $(env_value CLOUDCMD_USERNAME))
Bedienung:     Tab wechselt das Fenster, F5 kopieren, F6 verschieben/umbenennen, F7 Ordner, F8 löschen, F4 bearbeiten.
               Hochladen: im Menü (F9) oder per Drag & Drop auf das Fenster.
Wurzel:        ${FILES_DIR}
               Hier die Archivordner bereitstellen. Für den Papierkorb müssen es ECHTE Ordner oder Mountpunkte sein
               (keine Verknüpfungen). Eine unter die Wurzel eingehängte Disk (Proxmox: Mountpunkt mit
               mp=${FILES_DIR}/<Name>, oder BindPaths= in einem systemd-Drop-in) hat ein eigenes Dateisystem. Mit
               CLOUDCMD_TRASH_PER_FILESYSTEM=true legt der Dienst dort einen Papierkorb .Trash-<uid> an; die Disk muss
               für den Dienstbenutzer beschreibbar sein. Ohne die Einstellung scheitert Löschen dort (update.sh meldet das).
               Der Ordner .Trash-<uid> liegt dann IN der Disk: Programme, die die Disk lesen, sollten Ordner mit Punkt am
               Anfang überspringen.
Papierkorb:    ${TRASH_DIR}   (Mode 700; im Menü des Fensters "Open Trash"; es gibt kein automatisches Leeren)
               Eine bestehende ${ENV_FILE} bekommt die neue Zeile nicht von selbst: CLOUDCMD_TRASH_PER_FILESYSTEM=true
               dort eintragen, dann: sudo systemctl restart ${SERVICE}
Konfiguration: ${ENV_FILE}   (Anmeldedaten, Port, Papierkorb; danach: sudo systemctl restart ${SERVICE})
Updates:       ${APP_DIR}/update.sh   (git pull, Abhängigkeiten, Browser-Dateien, Neustart, Prüfung)
Dienststatus:  sudo systemctl status ${SERVICE}
Protokoll:     journalctl -u ${SERVICE} -f
EOF
if [[ -n "$generated_password" ]]; then
  printf '\nErzeugtes Passwort (wird nur jetzt angezeigt, steht danach nur in %s):\n  %s\n' "$ENV_FILE" "$generated_password"
fi
