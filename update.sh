#!/usr/bin/env bash
#
# Aktualisiert Cloud Commander (Fork Def3nder/cloudcmd, Dienst cloudcmd) auf dem Server: holt den neuesten Stand aus
# Git (Branch master), installiert die Abhängigkeiten, baut die Browser-Dateien (dist/, das macht npm über das Skript
# "prepare", es dauert einige Minuten), startet den Dienst neu und prüft Anmeldung, Wurzel und Papierkorb.
#
# Bringt der Pull keinen neuen Commit und läuft der Dienst, endet es sofort ohne Änderung (FORCE=1 erzwingt das Update,
# z. B. nach einer Änderung an cloudcmd.env oder um Abhängigkeiten neu aufzulösen; install.sh tut das).
#
# Aufruf als normaler Benutzer (nicht root):  ./update.sh
# Ohne Passwort: sudo braucht es nur für systemctl stop/start, das erlaubt /etc/sudoers.d/cloudcmd aus install.sh.
# Fehlt die Regel, fragt es einmal am Anfang nach dem Passwort.
# Einstellbar über Umgebungsvariablen:  SERVICE=cloudcmd FORCE=1 ./update.sh

set -Eeuo pipefail
IFS=$'\n\t'

readonly APP_DIR='/opt/cloudcmd'
readonly BRANCH='master'
readonly SERVICE="${SERVICE:-cloudcmd}"
readonly ENV_FILE='/etc/cloudcmd/cloudcmd.env'
readonly FILES_DIR='/var/lib/cloudcmd/files-root'
readonly TRASH_DIR='/var/lib/cloudcmd/trash'
readonly DEFAULT_PORT=3010

previous_commit=''
service_stopped=0

# Farben nur im Terminal; in eine Datei umgeleitet bleibt die Ausgabe ohne Steuerzeichen.
if [[ -t 1 && -t 2 ]]; then
  readonly RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' RESET=$'\e[0m'
else
  readonly RED='' GREEN='' YELLOW='' RESET=''
fi

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

# Fehler rot (auf stderr), Warnungen gelb, Erfolg grün.
log_color() {
  local color=$1
  shift
  printf '%s[%s] %s%s\n' "$color" "$(date '+%Y-%m-%d %H:%M:%S')" "$*" "$RESET"
}
log_error() { log_color "$RED" "$@" >&2; }
log_warn() { log_color "$YELLOW" "$@"; }
log_ok() { log_color "$GREEN" "$@"; }

fail() {
  log_error "FEHLER: $*"
  exit 1
}

on_error() {
  local exit_code=$?
  log_error "FEHLER: Schritt in Zeile ${BASH_LINENO[0]} fehlgeschlagen (Exit-Code ${exit_code})."
  if (( service_stopped )); then
    log_error "Der Dienst $SERVICE ist gestoppt und wurde NICHT neu gestartet."
  fi
  if [[ -n "$previous_commit" ]]; then
    log_error "Vorheriger Stand: ${previous_commit:0:12}. Zurück mit:"
    log_error "  cd $APP_DIR && git reset --hard $previous_commit && FORCE=1 ./update.sh"
  fi
  exit "$exit_code"
}
trap on_error ERR

# Liest KEY=Wert aus der Konfiguration, ohne sie als Shell-Code auszuführen (umschließende Anführungszeichen fallen weg).
env_value() {
  sed -n "s/^[[:space:]]*$1=//p" "$ENV_FILE" | tail -n 1 | sed 's/^"\(.*\)"$/\1/'
}

# HTTP-Statuscode einer Anfrage an den Dienst; ohne Zugangsdaten, wenn $2 leer ist. Das Passwort geht über stdin
# an curl (-K -), damit es nicht in der Prozessliste erscheint.
http_code() {
  local path=$1 auth=${2:-}
  if [[ -n "$auth" ]]; then
    printf 'user = "%s"\n' "$auth" | curl -s -K - --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}${path}" || true
  else
    curl -s --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}${path}" || true
  fi
}

# Der Papierkorb des Forks verschiebt per Umbenennen: nur im selben Dateisystem wie $TRASH_DIR, und die echten Pfade
# müssen unter der Wurzel liegen. Mit CLOUDCMD_TRASH_PER_FILESYSTEM=true hat jede eingehängte Disk einen eigenen Papierkorb
# (.Trash-<uid> oben in der Disk). Hier wird gemeldet, was unter $FILES_DIR nicht stimmt (nur die erste Ebene; Disks, die
# systemd per BindPaths nur im Namensraum des Dienstes einhängt, sieht dieses Skript nicht).
check_trash_layout() {
  local trash_dev entry entry_dev
  trash_dev=$(stat -c %d -- "$TRASH_DIR")
  shopt -s nullglob dotglob
  for entry in "$FILES_DIR"/*; do
    if [[ -L "$entry" ]]; then
      log_warn "WARNUNG: $entry ist eine Verknüpfung – der Papierkorb lehnt Pfade ab, die die Wurzel verlassen. Stattdessen den Ordner dort einhängen oder anlegen."
      continue
    fi
    [[ -d "$entry" ]] || continue
    entry_dev=$(stat -c %d -- "$entry")
    if [[ "$entry_dev" != "$trash_dev" ]]; then
      if (( trash_per_filesystem )); then
        log "$entry liegt auf einem anderen Dateisystem als $TRASH_DIR – dort legt der Dienst den Papierkorb .Trash-<uid> an (Disk muss beschreibbar sein)."
      else
        log_warn "WARNUNG: $entry liegt auf einem anderen Dateisystem als der Papierkorb $TRASH_DIR – Löschen dort scheitert (\"Cannot move to trash across filesystems\"), die Datei bleibt unverändert. Abhilfe: CLOUDCMD_TRASH_PER_FILESYSTEM=true in $ENV_FILE."
      fi
    fi
    if [[ ! -w "$entry" ]]; then
      log_warn "WARNUNG: $entry ist für $(id -un) nicht beschreibbar (Eigentümer prüfen)."
    fi
  done
  shopt -u nullglob dotglob
}

for command in node npm git sudo systemctl curl sort stat; do
  command -v "$command" >/dev/null 2>&1 || fail "Benötigtes Programm fehlt: $command"
done

[[ ${EUID} -ne 0 ]] || fail 'Bitte als Benutzer ralf starten, nicht als root.'
[[ -d "$APP_DIR/.git" ]] || fail "Kein Git-Repository unter $APP_DIR (siehe install.sh)."
[[ -r "$ENV_FILE" ]] || fail "Konfiguration fehlt oder ist nicht lesbar: $ENV_FILE (./install.sh ausführen)."
[[ -f "/etc/systemd/system/${SERVICE}.service" ]] || fail "Dienst $SERVICE ist nicht eingerichtet (./install.sh ausführen)."

port=$(env_value PORT)
readonly port="${port:-$DEFAULT_PORT}"
username=$(env_value CLOUDCMD_USERNAME)
readonly username
[[ -n "$username" && -n "$(env_value CLOUDCMD_PASSWORD)" ]] || fail "$ENV_FILE enthält keine Anmeldedaten (CLOUDCMD_USERNAME/CLOUDCMD_PASSWORD)."
# Ohne Anmeldung würde jeder im Netz in der Wurzel schreiben und löschen – so gar nicht erst starten.
for setting in CLOUDCMD_AUTH=true CLOUDCMD_CONSOLE=false CLOUDCMD_TERMINAL=false "CLOUDCMD_ROOT=${FILES_DIR}"; do
  [[ "$(env_value "${setting%%=*}")" == "${setting#*=}" ]] || fail "$ENV_FILE muss ${setting} enthalten (Sicherheitsgrenze, siehe install.sh)."
done
trash_enabled=0
trash_per_filesystem=0
if [[ "$(env_value CLOUDCMD_TRASH)" == true ]]; then
  trash_enabled=1
  if [[ "$(env_value CLOUDCMD_TRASH_PER_FILESYSTEM)" == true ]]; then trash_per_filesystem=1; fi
  [[ "$(env_value CLOUDCMD_TRASH_PATH)" == "$TRASH_DIR" ]] || fail "$ENV_FILE muss CLOUDCMD_TRASH_PATH=$TRASH_DIR enthalten."
  [[ -d "$TRASH_DIR" ]] || fail "Papierkorb $TRASH_DIR fehlt (./install.sh ausführen)."
fi

cd "$APP_DIR"
current_branch=$(git branch --show-current)
[[ "$current_branch" == "$BRANCH" ]] || fail "Aktiver Branch ist '$current_branch', erwartet wird '$BRANCH'."

# Nur Änderungen an verfolgten Dateien blockieren; Unverfolgtes (node_modules, dist, package-lock.json) stört nicht.
if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
  git status --short --untracked-files=no >&2
  fail 'Das Arbeitsverzeichnis enthält lokale Änderungen. Update wurde nicht gestartet.'
fi

# Die Node-Anforderung steht in package.json (engines) und folgt dem Fork; erst nach dem Pull prüfen (siehe unten).
node_version=$(node -p 'process.versions.node')

previous_commit=$(git rev-parse HEAD)

log "Aktualisiere $BRANCH ..."
# Der Fork ist öffentlich: Pull per HTTPS ohne Zugangsdaten. Scheitert der Pull, läuft der Dienst unverändert weiter.
git pull --ff-only origin "$BRANCH" \
  || fail "git pull fehlgeschlagen ($(git remote get-url origin)). Netzwerk und Zugriff auf github.com prüfen."

local_commit=$(git rev-parse HEAD)
remote_commit=$(git rev-parse "origin/$BRANCH")
[[ "$local_commit" == "$remote_commit" ]] || fail 'Lokaler Stand entspricht nach dem Pull nicht dem Remote-Branch.'
log "Git-Stand bestätigt: ${local_commit:0:12} (vorher ${previous_commit:0:12})"
# Wurde update.sh selbst aktualisiert, läuft ab hier noch die alte Fassung; die neue wirkt beim nächsten Aufruf.

min_node=$(node -p 'require(process.argv[1]).engines.node.replace(/^>=\s*/, "")' "$APP_DIR/package.json")
[[ "$min_node" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "engines.node in $APP_DIR/package.json nicht lesbar: $min_node"
[[ "$(printf '%s\n%s\n' "$min_node" "$node_version" | sort -V | head -n 1)" == "$min_node" ]] \
  || fail "Node.js $min_node oder neuer wird benötigt, gefunden: $node_version. Node aktualisieren (der Dienst läuft unverändert weiter)."

# Kein neuer Commit und der Dienst läuft: nichts zu tun, kein Stopp, kein sudo. FORCE=1 erzwingt den vollen Durchlauf. Läuft
# der Dienst nicht – etwa nach einem abgebrochenen Update mit genau diesem Commit –, geht es trotzdem weiter.
if [[ "$local_commit" == "$previous_commit" && -f dist/cloudcmd.js && "${FORCE:-0}" != 1 ]]; then
  if systemctl is-active --quiet "$SERVICE"; then
    log_ok "Bereits aktuell: $SERVICE läuft mit Commit ${local_commit:0:12}. Update abgebrochen, nichts geändert."
    log 'Trotzdem aktualisieren (Abhängigkeiten, Browser-Dateien, Neustart):  FORCE=1 ./update.sh'
    exit 0
  fi
  log_warn "Commit unverändert, aber $SERVICE läuft nicht – das Update wird trotzdem durchgeführt."
fi

# sudo braucht das Update nur zum Stoppen und Starten des Dienstes (Regel aus install.sh, auch per ssh ohne Passwort).
if sudo -n -l systemctl stop "$SERVICE" >/dev/null 2>&1 && sudo -n -l systemctl start "$SERVICE" >/dev/null 2>&1; then
  log "sudo ohne Passwort für $SERVICE (sudo-Regel aus install.sh)."
else
  log_warn "Hinweis: keine sudo-Regel für $SERVICE – bitte das sudo-Passwort eingeben (einrichten: ./install.sh)."
  sudo -v
fi

# npm ersetzt node_modules und dist/: nicht unter dem laufenden Dienst (Cloud Commander lädt Teile erst bei Bedarf nach).
if systemctl is-active --quiet "$SERVICE"; then
  log "Stoppe systemd-Dienst $SERVICE ..."
  sudo systemctl stop "$SERVICE"
fi
service_stopped=1

# --include=dev: Die Browser-Dateien werden mit rspack gebaut, das braucht die Entwicklungs-Abhängigkeiten. Die Install-Skripte
# der Abhängigkeiten laufen NICHT (--ignore-scripts): node-pty (Terminal, über gritty) müsste sonst mit node-gyp gebaut werden,
# node-llama-cpp lädt Programme herunter – beides braucht Cloud Commander hier nicht (Terminal ist aus). Den Bau von dist/ (npm-Skript
# "prepare") startet deshalb dieses Skript selbst. Ab npm 12 sperrt npm Pakete von Fremdadressen; der Fork hängt direkt an
# einem restafary-Tarball (Löschen-Hook für den Papierkorb), den erlaubt allow-remote=root (npm vor Version 12 kennt die
# Einstellung nicht und meldet nur eine Warnung).
log 'Installiere die Abhängigkeiten und baue die Browser-Dateien (dauert einige Minuten) ...'
npm install --include=dev --ignore-scripts --allow-remote=root --no-audit --no-fund
npm run build:client
[[ -f dist/cloudcmd.js ]] || fail 'dist/cloudcmd.js fehlt nach npm install (Bau der Browser-Dateien fehlgeschlagen, siehe oben).'
# Der Papierkorb braucht den Löschen-Hook aus dem restafary des Forks; der Server bräche sonst beim Start ab.
node --input-type=module -e "import('restafary').then(m => process.exit(m.supportsRemoveHook ? 0 : 1))" \
  || fail 'Das installierte restafary hat keinen Löschen-Hook (supportsRemoveHook) – der Papierkorb liefe nicht.'
# Werkzeuge zum Bauen werden zur Laufzeit nicht gebraucht (dist/ bleibt).
npm prune --omit=dev --no-audit --no-fund
log "Installiert: cloudcmd $(node -p 'require("./package.json").version') (Commit ${local_commit:0:12})"

# Nur Warnung: Cloud Commander gehört deshalb nur ins LAN/VPN, nie ins offene Internet.
log 'Prüfe die Abhängigkeiten auf bekannte Sicherheitslücken ...'
npm audit --omit=dev --audit-level=high >/dev/null 2>&1 \
  || log_warn 'WARNUNG: npm audit meldet Befunde mit Stufe "high" in den Abhängigkeiten (Details: npm audit --omit=dev). Das Update wird fortgesetzt; den Dienst nicht ins Internet stellen.'

log "Starte systemd-Dienst $SERVICE ..."
sudo systemctl start "$SERVICE"
service_stopped=0

if ! systemctl is-active --quiet "$SERVICE"; then
  systemctl status "$SERVICE" --no-pager >&2 || true
  fail "Dienst $SERVICE ist nach dem Start nicht aktiv."
fi

# Prüfung wie ein Benutzer: ohne Anmeldung 401, mit Anmeldung 200, die Wurzel ist lesbar, der Papierkorb antwortet.
# Höchstens 30 s auf den Start warten.
without=''
for _ in $(seq 1 15); do
  without=$(http_code /)
  [[ "$without" == 401 || "$without" == 200 ]] && break
  sleep 2
done
if [[ "$without" == 200 ]]; then
  fail "Der Dienst antwortet auf Port $port OHNE Anmeldung (200) – sofort stoppen: sudo systemctl stop $SERVICE"
elif [[ "$without" != 401 ]]; then
  log_warn "WARNUNG: Der Dienst antwortet auf Port $port nach 30 s mit '${without}' statt 401 (journalctl -u $SERVICE -n 50)."
else
  credentials="${username}:$(env_value CLOUDCMD_PASSWORD)"
  with=$(http_code / "$credentials")
  if [[ "$with" != 200 ]]; then
    log_warn "WARNUNG: Anmeldung am Dienst liefert '${with}' statt 200 (journalctl -u $SERVICE -n 50)."
  fi
  listing=$(http_code /api/v1/fs/ "$credentials")
  if [[ "$listing" == 200 ]]; then
    log_ok "Wurzel $FILES_DIR im Dateimanager erreichbar."
  else
    log_warn "WARNUNG: Die Wurzel liefert '${listing}' statt 200 ($FILES_DIR vorhanden und lesbar?)."
  fi
  if (( trash_enabled )); then
    trash=$(http_code /api/v1/trash "$credentials")
    if [[ "$trash" == 200 ]]; then
      log_ok "Papierkorb antwortet ($TRASH_DIR)."
    else
      log_warn "WARNUNG: Der Papierkorb liefert '${trash}' statt 200 (journalctl -u $SERVICE -n 50)."
    fi
  else
    log 'Papierkorb ist ausgeschaltet (CLOUDCMD_TRASH=false): Löschen ist endgültig.'
  fi
  unset credentials
  log_ok 'Anmeldung wirkt: ohne Zugangsdaten 401, mit Zugangsdaten 200.'
fi

if (( trash_enabled )); then check_trash_layout; fi

systemctl status "$SERVICE" --no-pager --lines=5
log_ok "Update erfolgreich abgeschlossen. $SERVICE läuft mit Commit ${local_commit:0:12} auf Port $port."
