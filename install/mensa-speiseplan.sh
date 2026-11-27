#!/bin/bash
# =============================================================================
# Firmenmensa – Wochen-Speiseplan · Proxmox LXC Installer (Community-Scripts-Stil)
#
# Repo:        https://github.com/HatchetMan111/MensaSpeiseplan
# App:         Schlanker Wochen-Speiseplan (React/Vite-Frontend + Flask-JSON-API
#              + SQLite) für eine Kantine/Firmenmensa, inkl. OpenMensa-Feed.
# Stack:       Python-venv + Gunicorn + Node (einmaliger Asset-Build), systemd
# Web-UI:      http://<CT-IP>:8770
#
# Einzeiler:
#   bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/MensaSpeiseplan/main/install/mensa-speiseplan.sh)"
#
# Modi:
#   (keine)        Neu-Installation (nächste freie CT-ID)
#   --update       App-Code + Assets aktualisieren, Service neu starten
#   --uninstall    Container entfernen
#   --status       Service-/HTTP-Status des bestehenden Containers
#   --id <N>       Explizite CT-ID (für --update/--uninstall/--status)
#   --ram <MB>     RAM in MB (Standard 2048)
#   --disk <GB>    Disk in GB (Standard 8)
#   --cores <N>    vCPU (Standard 2)
#   --hostname X   CT-Hostname (Standard: mensa-speiseplan)
#   --port <N>     Web-Port im CT (Standard 8770)
#   --name X       Name der Kantine (Standard: Firmenmensa)
#   --city X       Ort der Kantine (Standard: leer)
#   --admin-pass X Admin-Passwort (Standard: generiert, wird ausgegeben)
#   --reset-pass   Setzt das Admin-Passwort auch bei bestehender Installation
#   --bridge X     Linux-Bridge (Standard: vmbr0)
#   --storage X    Storage für das Rootfs (Standard: local-lvm)
#   --yes          Keine Rückfrage (für Automatisierung)
#
# set -Eeuo pipefail + ERR-Trap: vollständige Fehlerkette (Stacktrace, Logs,
# Exit-Codes). Bei Fehler wird ein `bash -x`-Log angeboten.
# =============================================================================

set -Eeuo pipefail

# ---------- Variablen (oben, Community-Scripts-Konform) ----------------------
APP_NAME="mensa-speiseplan"
APP_TITLE="Firmenmensa"
# App-Metadaten (Doku oben; identische Werte im In-Container-Script gesetzt)
# shellcheck disable=SC2034
APP_DIR="/opt/mensa-speiseplan"
APP_REPO="https://github.com/HatchetMan111/MensaSpeiseplan.git"
APP_BRANCH="main"
APP_PORT="${MENSA_PORT:-8770}"

CTID=""
CT_HOSTNAME="mensa-speiseplan"
CT_RAM=2048
CT_DISK=8
CT_CORES=2
CT_BRIDGE="vmbr0"
CT_STORAGE="local-lvm"
CT_TEMPLATE=""
CT_UNPRIVILEGED=1
CT_ONBOOT=1
ASSUME_YES=0
RESET_PASS=0
MODE="install"
# Roh-URL des Installers (für Reinstall-Hinweise in der Fehlerkette)
ONE_LINER="https://raw.githubusercontent.com/HatchetMan111/MensaSpeiseplan/main/install/mensa-speiseplan.sh"

# App-Defaults (Konsistenz mit Inner-Script)
MENSA_NAME="Firmenmensa"
MENSA_CITY=""
ADMIN_PASS=""

# Farben / Helper
RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
BLUE=$'\033[0;34m'; BOLD=$'\033[1m'; NC=$'\033[0m'
info()  { echo -e "${BLUE}ℹ${NC} $*"; }
ok()    { echo -e "${GREEN}✔${NC} $*"; }
warn()  { echo -e "${YELLOW}⚠${NC} $*"; }
err()   { echo -e "${RED}✗${NC} $*" >&2; }
header(){ echo -e "\n${BOLD}=== $* ===${NC}"; }
die()   { err "$*"; exit 1; }

# Fehlerkette: vollständiger Kontext + bash -x-Angebot
on_error() {
  local ec=$1 line=$2
  echo -e "\n${RED}${BOLD}████████  INSTALLATION FEHLGESCHLAGEN  ████████${NC}" >&2
  err "Exit-Code : $ec"
  err "Befehl/Zeile: Zeile $line"
  err "Modus      : $MODE"
  [ -n "${CTID:-}" ] && err "CT-ID      : $CTID"
  echo -e "\n${YELLOW}--- Letzte 40 Zeilen Setup-Log (falls vorhanden) ---${NC}" >&2
  if [ -n "${SETUP_LOG:-}" ] && [ -f "${SETUP_LOG}" ]; then
    tail -n 40 "${SETUP_LOG}" >&2 || true
  else
    echo "(kein Setup-Log vorhanden)" >&2
  fi
  echo -e "\n${YELLOW}--- Diagnose-Hinweise ---${NC}" >&2
  echo "• Vollständiges Log mit Zeilennummern erneut erzeugen:" >&2
  echo "    bash -x \"\$0\" $* 2>&1 | tee /tmp/mensa-install-debug.log" >&2
  echo "• Container-Status:  pct status ${CTID:-<id>} ; pct config ${CTID:-<id>}" >&2
  echo "• In-Container-Logs: pct exec ${CTID:-<id>} -- journalctl -u ${APP_NAME} -n 80 --no-pager" >&2
  echo "${RED}████████████████████████████████████████████${NC}" >&2
}
trap 'on_error $? $LINENO' ERR

# ---------- Argumente --------------------------------------------------------
# Grube: bash -c "$(wget -qLO - URL)" belegt $0 mit dem ersten Arg → Fallback
if [[ "${0}" == -* ]]; then set -- "${0}" "$@"; fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --update)     MODE="update"; shift ;;
    --uninstall)  MODE="uninstall"; shift ;;
    --status)     MODE="status"; shift ;;
    --id)         CTID="$2"; shift 2 ;;
    --ram)        CT_RAM="$2"; shift 2 ;;
    --disk)       CT_DISK="$2"; shift 2 ;;
    --cores)      CT_CORES="$2"; shift 2 ;;
    --hostname)   CT_HOSTNAME="$2"; shift 2 ;;
    --port)       APP_PORT="$2"; shift 2 ;;
    --name)       MENSA_NAME="$2"; shift 2 ;;
    --city)       MENSA_CITY="$2"; shift 2 ;;
    --bridge)     CT_BRIDGE="$2"; shift 2 ;;
    --storage)    CT_STORAGE="$2"; shift 2 ;;
    --admin-pass) ADMIN_PASS="$2"; RESET_PASS=1; shift 2 ;;   # explizit ⇒ setzen
    --reset-pass) RESET_PASS=1; shift ;;   # Admin-Passwort neu setzen
    --yes|-y)     ASSUME_YES=1; shift ;;
    --)           shift ;;   # Standard-Trenner: "bash -c ... -- --update" belegt $0 mit "--"
    -h|--help)    sed -n '2,38p' "$0"; exit 0 ;;
    *)            die "Unbekannte Option: $1 (siehe --help)" ;;
  esac
done

# ---------- Root-Prüfung -----------------------------------------------------
if [[ $EUID -ne 0 ]]; then
  die "Dieses Script muss als root auf dem Proxmox-Host laufen (sudo -i)."
fi
command -v pct >/dev/null 2>&1 || die "pct nicht gefunden – läuft das hier auf einem Proxmox-Host?"
command -v wget >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq wget ca-certificates; }

# Passwort: leer ⇒ generieren. Wird am Ende IMMER angezeigt (User-Erwartung).
if [ -z "${ADMIN_PASS:-}" ]; then
  ADMIN_PASS="$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 16)"
fi
PASS_SOURCE="neu gesetzt"

SETUP_LOG="/tmp/${APP_NAME}-setup.log"

# ---------- CT-Helfer --------------------------------------------------------
find_free_id() {
  local id
  id="$(pvesh get /cluster/nextid 2>/dev/null | tr -d '[:space:]')"
  if [[ "$id" =~ ^[0-9]+$ ]]; then echo "$id"; return 0; fi
  # Fallback: höchste ID + 1
  local max=100
  while read -r v _; do [[ "$v" =~ ^[0-9]+$ ]] && (( v > max )) && max=$v; done < <(pct list)
  echo $((max + 1))
}

# Grube 13/27: Name ist IMMER das letzte Feld; Fallback über pct config
find_ct_id_by_hostname() {
  local name="$1" id
  if [[ -n "${CTID:-}" ]]; then echo "$CTID"; return 0; fi
  while read -r id _; do
    [[ "$id" =~ ^[0-9]+$ ]] || continue
    if pct config "$id" 2>/dev/null | grep -q "^hostname: ${name}$"; then echo "$id"; return 0; fi
  done < <(pct list)
  return 1
}

# Host-Arch → Template-Arch (Grube 31a: arm64-vor-amd64-Falle)
host_arch() {
  local a; a="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  case "$a" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) echo "$a" ;;
  esac
}

# Arch-bewusste Template-Wahl + Download (Grube 31a/31)
prepare_template() {
  local arch; arch="$(host_arch)"
  info "Host-Architektur: $arch"
  # Vorhandene Templates im lokalen Speicher
  local avail; avail="$(pveam list local 2>/dev/null | awk '{print $1}' | sed 's|.*/||' || true)"
  CT_TEMPLATE="$(echo "$avail" | grep -oE "debian-1[23]-standard[^\ ]*_${arch}\.tar\.(zst|gz)" | sort -rV | head -1 || true)"
  if [ -z "$CT_TEMPLATE" ]; then
    info "Kein passendes Debian-Template lokal – lade debian-12-standard (${arch}) ..."
    pveam update >/dev/null 2>&1 || true
    local avail_list; avail_list="$(pveam available 2>/dev/null | awk '{print $2}' | sed 's|.*/||' || true)"
    CT_TEMPLATE="$(echo "$avail_list" | grep -oE "debian-1[23]-standard[^\ ]*_${arch}\.tar\.(zst|gz)" | sort -rV | head -1 || true)"
    [ -n "$CT_TEMPLATE" ] || die "Kein Debian-Template (${arch}) in pveam available gefunden."
    pveam download local "$CT_TEMPLATE" >/dev/null 2>&1 || die "Template-Download fehlgeschlagen: $CT_TEMPLATE"
  fi
  # Auf Template-Existenz prüfen (pct create akzeptiert fehlende Templates still – Grube 5)
  local avail2; avail2="$(pveam list local 2>/dev/null | awk '{print $1}' | sed 's|.*/||' || true)"
  echo "$avail2" | grep -qF "$CT_TEMPLATE" || die "Template $CT_TEMPLATE nicht im lokalen Speicher."
  ok "Template: $CT_TEMPLATE"
}

wait_ct_network() {
  local id="$1" tries=60 ip
  for ((i=1; i<=tries; i++)); do
    ip="$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$ip" != 127.* ]]; then
      echo "$ip"; return 0
    fi
    sleep 2
  done
  return 1
}

# Grube 11/11a: DNS separat prüfen, 3 konsekutive Erfolge
verify_ct_dns() {
  local id="$1" host="${2:-deb.debian.org}" ok_count=0 i
  for i in 1 2 3 4 5 6; do
    if pct exec "$id" -- getent hosts "$host" >/dev/null 2>&1; then
      ok_count=$((ok_count + 1))
      [ "$ok_count" -ge 3 ] && return 0
    else
      ok_count=0
    fi
    sleep 2
  done
  warn "DNS im CT flaky – schreibe Fallback-Nameserver."
  local ns; ns="$(awk '/^nameserver/{print $2; exit}' /etc/resolv.conf)"
  pct exec "$id" -- bash -c "printf 'nameserver %s\nnameserver 1.1.1.1\nnameserver 8.8.8.8\n' '${ns:-192.168.178.1}' > /etc/resolv.conf" || true
  pct exec "$id" -- getent hosts "$host" >/dev/null 2>&1 || die "DNS im CT bleibt defekt (siehe Diagnose)."
  ok "DNS-Fallback aktiv."
}

verify_ct_started() {
  local id="$1" i
  for i in $(seq 1 15); do
    [ "$(pct status "$id" 2>/dev/null | awk '{print $2}')" = "running" ] && return 0
    sleep 2
  done
  err "CT $id ist nach 30 s nicht 'running' (Status: $(pct status "$id" 2>/dev/null))."
  err "Häufige Ursache: Template-Arch ≠ Host-Arch. Erzwinge Neu-Install:"
  echo "    pct destroy $id --purge && bash -c \"\$(wget -qLO - $ONE_LINER)\"" >&2
  die "verify_ct_started fehlgeschlagen."
}

ensure_ct_running() {
  local id="$1"
  if [ "$(pct status "$id" 2>/dev/null | awk '{print $2}')" != "running" ]; then
    info "CT $id ist gestoppt – starte ihn."
    pct start "$id" || die "pct start $id fehlgeschlagen."
    wait_ct_network "$id" >/dev/null || die "CT $id bekam nach Start keine IP."
  fi
}

get_ct_ip() { wait_ct_network "$1"; }

# ---------- In-Container Setup-Script ----------------------------------------
render_inner_script() {
cat <<'INNEREOF'
#!/bin/bash
# Firmenmensa In-Container Setup (wird via pct exec env ... bash /root/mensa-inner.sh ausgeführt)
set -Eeuo pipefail
log(){ echo "[$(date '+%H:%M:%S')] $*"; }
err(){ echo "[FEHLER] $*" >&2; }
warn_inner(){ echo "[WARNUNG] $*" >&2; }
APT_LOG="/var/log/mensa-apt.log"
: > "$APT_LOG" 2>/dev/null || true
# apt mit hartem Zeitlimit + Logdatei (Live-Grube: apt hing stumm im CT).
apt_install() {
  local tag="$1"; shift
  log "apt: installiere ${tag} ..."
  if ! timeout 900 apt-get install -y -qq --no-install-recommends \
      -o DPkg::Lock::Timeout=120 \
      -o Acquire::http::Timeout=25 -o Acquire::https::Timeout=25 \
      -o Acquire::Retries=2 \
      "$@" >>"$APT_LOG" 2>&1; then
    warn_inner "apt-Install (${tag}) fehlgeschlagen oder Timeout – letzte Logzeilen:"
    # Live-Grube: auf Debian 13 drucken man-db/ca-certificates-Trigger NACH dem
    # echten apt-Fehler → tail allein zeigt nur die Trigger. Gezielt Fehlerzeilen
    # (E:/Err:/Unable/Depends/Has no installation candidate) + danach 4 Trigger.
    grep -nE "^(E:|Err:|W: Failed|.*Depends:|.*has no installation candidate|.*Unable to|.*not going to be installed)" "$APT_LOG" | tail -n 12 >&2 || true
    tail -n 4 "$APT_LOG" >&2 || true
    return 1
  fi
  return 0
}
trap 'echo "[FEHLER] Exit $? in Zeile $LINENO" >&2' ERR

PORT="${PORT:-8770}"
APP_DIR="/opt/mensa-speiseplan"
APP_NAME="${APP_NAME:-mensa-speiseplan}"
APP_REPO="${APP_REPO:-https://github.com/HatchetMan111/MensaSpeiseplan.git}"
APP_BRANCH="${APP_BRANCH:-main}"
MENSA_NAME="${MENSA_NAME:-Firmenmensa}"
MENSA_CITY="${MENSA_CITY:-}"
ADMIN_PASS="${ADMIN_PASS:-}"
RESET_PASS="${RESET_PASS:-0}"

log "=== Basis-Pakete ==="
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8 LC_ALL=C.UTF-8
# PATH nur ERGÄZEN (nie überschreiben): /usr/local/bin nicht immer im pct-exec-PATH.
for _p in /usr/local/sbin /usr/local/bin; do
  case ":${PATH:-}:" in
    *":$_p:"*) ;;
    *) export PATH="${PATH:-}${PATH:+:}$_p" ;;
  esac
done
log "apt: update ..."
timeout 300 apt-get update -qq \
  -o Acquire::http::Timeout=25 -o Acquire::https::Timeout=25 \
  -o Acquire::Retries=2 >>"$APT_LOG" 2>&1 || warn_inner "apt-get update mit Problemen (weiter)"
# Essenzielle Pakete (müssen vorhanden sein) + optionale (einzeln, dürfen scheitern).
apt_install "basis-pakete" \
  python3 python3-venv python3-pip nodejs npm git ca-certificates curl \
  || { err "Basis-Pakete fehlen – Setup nicht möglich."; exit 1; }
# Optionale Pakete einzeln nachziehen – ein fehlendes Paket darf den Lauf nicht
# abbrechen (Live-Grube Debian 13: ein Paket nicht installierbar → alles tot).
for _opt in python3-wheel; do
  apt_install "optional:${_opt}" "$_opt" || warn_inner "optionales Paket ${_opt} übersprungen."
done
# Harte Prüfung der Essenziellen (nicht nur apt-Exit-Code).
for _bin in python3 pip3 node npm git curl; do
  if ! command -v "$_bin" >/dev/null 2>&1; then
    # pip3 heißt ggf. nur im venv; python3 -m pip ist die Wahrheit.
    if [ "$_bin" = "pip3" ] && python3 -m pip --version >/dev/null 2>&1; then continue; fi
    err "Essenzielles Paket fehlt: ${_bin} (apt-Exit war 0, aber Binary nicht da)."
    exit 1
  fi
done
log "Basis-Pakete OK."

log "=== Node.js (einmaliger Asset-Build) ==="
# Vite 5 verlangt Node >= 18; apt-Node auf Debian 12/13 genügt. Das offizielle
# nodejs.org-Binary setzt x86-64-v2 voraus und crasht auf alten CPUs stumm –
# daher apt-first, Binary nur als Fallback (analog NexoPOS).
node_major() {
  command -v node >/dev/null 2>&1 || { echo 0; return 0; }
  node -v 2>/dev/null | sed 's/^v//' | cut -d. -f1 | grep -E '^[0-9]+$' || echo 0
}
NODE_OK=0
[ "$(node_major)" -ge 18 ] && NODE_OK=1
if [ "$NODE_OK" -eq 0 ]; then
  apt_install "nodejs+npm" nodejs npm || true
  [ "$(node_major)" -ge 18 ] && NODE_OK=1
fi
if [ "$NODE_OK" -eq 0 ]; then
  log "apt-Node unbrauchbar – lade offizielles Binary v22.23.1 als Fallback ..."
  ARCH="$(dpkg --print-architecture)"
  case "$ARCH" in amd64) NARCH=x64;; arm64) NARCH=arm64;; *) NARCH=x64;; esac
  mkdir -p /opt/node22
  curl -fsSL --retry 3 --retry-delay 3 \
    --connect-timeout 20 --max-time 600 \
    "https://nodejs.org/dist/v22.23.1/node-v22.23.1-linux-${NARCH}.tar.xz" -o /tmp/node.tar.xz
  tar -xJf /tmp/node.tar.xz -C /opt/node22 --strip-components=1
  for b in node npm npx; do ln -sf "/opt/node22/bin/$b" "/usr/local/bin/$b"; done
  [ "$(node_major)" -ge 18 ] && NODE_OK=1
fi
if [ "$NODE_OK" -eq 0 ]; then
  err "Node.js ist nicht lauffähig (apt und Binary-Fallback scheiterten)."
  err "Diagnose: apt-get install -y nodejs npm ; node -v ; /opt/node22/bin/node -v"
  exit 1
fi
log "node: $(node -v)  npm: $(npm -v 2>/dev/null || echo fehlt)"

log "=== App-Code klonen (${APP_REPO}) ==="
mkdir -p "$(dirname "$APP_DIR")"
if [ -d "$APP_DIR/.git" ]; then
  git -C "$APP_DIR" fetch --depth 1 origin "$APP_BRANCH" >/dev/null 2>&1 || true
  git -C "$APP_DIR" reset --hard "origin/$APP_BRANCH" >/dev/null 2>&1 || true
else
  rm -rf "$APP_DIR"
  git clone --depth 1 -b "$APP_BRANCH" "$APP_REPO" "$APP_DIR" >/dev/null
fi
log "App bei $(git -C "$APP_DIR" rev-parse --short HEAD)"

log "=== Python-venv ==="
cd "$APP_DIR"
python3 -m venv .venv
./.venv/bin/pip install --no-cache-dir --upgrade pip >>"$APT_LOG" 2>&1 || warn_inner "pip-Upgrade übersprungen"
if ! timeout 900 ./.venv/bin/pip install --no-cache-dir -r requirements.txt gunicorn >>"$APT_LOG" 2>&1; then
  err "pip install fehlgeschlagen – letzte Logzeilen:"
  tail -n 15 "$APT_LOG" >&2 || true
  exit 1
fi
log "Python-Abhängigkeiten installiert."

log "=== Datenbank initialisieren ==="
# gunicorn importiert app:app; das Schema muss existieren, sonst antwortet
# /api/meals mit 500. app.py legt es mittlerweile beim Import an – hier
# zusätzlich explizit, damit Fehler VOR dem Service-Start sichtbar sind.
./.venv/bin/python -c "from app import init_db; init_db()" || { err "DB-Init fehlgeschlagen."; exit 1; }
[ -f "$APP_DIR/mensa.db" ] || { err "mensa.db wurde nicht angelegt."; exit 1; }
log "mensa.db angelegt (Schema OK)."

log "=== Frontend bauen (Vite) ==="
if ! timeout 1200 npm ci --no-audit --no-fund >>"$APT_LOG" 2>&1; then
  warn_inner "npm ci im ersten Versuch fehlgeschlagen – wiederhole mit npm install:"
  timeout 1200 npm install --no-audit --no-fund --fetch-timeout=60000 --fetch-retries=3 >>"$APT_LOG" 2>&1 || {
    err "npm install fehlgeschlagen – letzte Logzeilen:"; tail -n 15 "$APT_LOG" >&2 || true; exit 1; }
fi
log "npm run build ..."
if ! timeout 900 npm run build >>"$APT_LOG" 2>&1; then
  err "npm run build fehlgeschlagen – letzte Logzeilen:"; tail -n 20 "$APT_LOG" >&2 || true; exit 1
fi
if [ ! -f "$APP_DIR/dist/index.html" ]; then
  err "dist/index.html fehlt nach dem Build – Flask würde nur einen Hinweis ausliefern."
  exit 1
fi
log "Frontend gebaut (dist/index.html vorhanden)."

log "=== Konfiguration + systemd ==="
# Secrets/Stammdaten in /etc, damit sie ein Update (git reset) überleben.
install -d -m 755 /etc
ENV_FILE="/etc/${APP_NAME}.env"
SECRET="$(openssl rand -hex 32)"
# Bestehendes MENSA_SECRET übernehmen (Session-Cookies bleiben bei Updates gültig).
if [ -f "$ENV_FILE" ]; then
  _old_secret="$(sed -n 's/^MENSA_SECRET=//p' "$ENV_FILE" | head -1 | tr -d '"')"
  [ -n "${_old_secret:-}" ] && SECRET="$_old_secret"
fi
cat > "$ENV_FILE" <<EOF
MENSA_PORT="${PORT}"
MENSA_NAME="${MENSA_NAME}"
MENSA_CITY="${MENSA_CITY}"
MENSA_ADMIN_PASSWORD="${ADMIN_PASS}"
MENSA_SECRET="${SECRET}"
EOF
chmod 600 "$ENV_FILE"
log "Konfiguration geschrieben: $ENV_FILE"

# gunicorn-Bind braucht die Port-Expansion durch systemd (kein ${PORT} im Unit-File).
cat > /etc/systemd/system/${APP_NAME}.service <<UNITEOF
[Unit]
Description=Firmenmensa Wochen-Speiseplan
Documentation=https://github.com/HatchetMan111/MensaSpeiseplan
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${ENV_FILE}
WorkingDirectory=${APP_DIR}
ExecStart=${APP_DIR}/.venv/bin/gunicorn --bind 0.0.0.0:${PORT} --workers 2 --timeout 60 app:app
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNITEOF
systemctl daemon-reload
systemctl enable ${APP_NAME}.service >/dev/null 2>&1 || true
systemctl restart ${APP_NAME}.service

log "=== Health-Poll ==="
for i in $(seq 1 45); do
  code="$(curl -s -o /dev/null -w '%{http_code}' -L "http://127.0.0.1:${PORT}/" || true)"
  if [ "$code" = "200" ]; then log "HTTP / = ${code}"; break; fi
  if [ "$i" = "45" ]; then
    err "App wurde nicht erreichbar (letzter Code: ${code:-000})"
    echo "--- journalctl ---" >&2
    journalctl -u ${APP_NAME} -n 30 --no-pager >&2 2>/dev/null || true
    exit 1
  fi
  sleep 2
done
log "=== Setup abgeschlossen (Port ${PORT}) ==="
INNEREOF
}

run_inner() {
  # Grube 14: pipefail im Inner, damit pct exit-code nicht von tee verschluckt wird.
  render_inner_script > /tmp/mensa-inner.sh
  pct push "$CTID" /tmp/mensa-inner.sh /root/mensa-inner.sh >/dev/null
  if ! pct exec "$CTID" -- env PORT="$APP_PORT" APP_NAME="$APP_NAME" APP_REPO="$APP_REPO" \
    APP_BRANCH="$APP_BRANCH" MENSA_NAME="$MENSA_NAME" MENSA_CITY="$MENSA_CITY" \
    ADMIN_PASS="$ADMIN_PASS" RESET_PASS="$RESET_PASS" \
    bash -c 'set -o pipefail; bash /root/mensa-inner.sh 2>&1 | tee /var/log/mensa-setup.log'; then
    SETUP_LOG=/tmp/${APP_NAME}-ct-setup.log
    pct exec "$CTID" -- cat /var/log/mensa-setup.log > "$SETUP_LOG" 2>/dev/null || true
    err "--- Letzte 30 Zeilen In-Container-Log ---"
    tail -n 30 "$SETUP_LOG" >&2 2>/dev/null || true
    die "In-Container Setup fehlgeschlagen."
  fi
  pct exec "$CTID" -- rm -f /root/mensa-inner.sh >/dev/null 2>&1 || true
}

# Liest das im CT gespeicherte Passwort (Quelle der Wahrheit für die Summary)
read_back_credentials() {
  local p src
  p="$(pct exec "$CTID" -- cat /root/mensa-admin-pass.txt 2>/dev/null | head -1 || true)"
  src="$(pct exec "$CTID" -- cat /root/mensa-admin-pass.source 2>/dev/null | head -1 || true)"
  if [ -n "${p:-}" ]; then
    ADMIN_PASS="$p"
    [ -n "${src:-}" ] && PASS_SOURCE="$src"
  fi
}

# ---------- Modi -------------------------------------------------------------
do_install() {
  header "Firmenmensa – Neu-Installation"
  [ -z "$CTID" ] && CTID="$(find_free_id)"
  info "CT-ID: $CTID  Hostname: $CT_HOSTNAME  RAM: ${CT_RAM}MB  Disk: ${CT_DISK}GB  Cores: $CT_CORES"
  if [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "So fortfahren? [j/N] " ans; [[ "$ans" =~ ^[jJ]$ ]] || die "Abgebrochen."
  fi

  prepare_template

  header "Erstelle Container $CTID"
  # WICHTIG: pct create heißt --rootfs (NICHT --disk) und --ostype debian (nicht l26).
  pct create "$CTID" "local:vztmpl/${CT_TEMPLATE}" \
    --hostname "$CT_HOSTNAME" --cores "$CT_CORES" --memory "$CT_RAM" \
    --rootfs "${CT_STORAGE}:${CT_DISK}" --net0 "name=eth0,bridge=${CT_BRIDGE},ip=dhcp" \
    --nameserver "1.1.1.1 9.9.9.9" \
    --unprivileged "$CT_UNPRIVILEGED" --features nesting=1 --onboot "$CT_ONBOOT" \
    --ostype debian --description "Firmenmensa Wochen-Speiseplan (React/Vite + Flask)" --start 0
  pct start "$CTID" || die "pct start fehlgeschlagen (siehe pct config $CTID)."
  # Grube 31a: create/start kann Exit 0 trotz fehlgeschlagenem Spawn liefern → Status-Poll
  if ! verify_ct_started "$CTID"; then
    err "pct start meldete Erfolg, aber der Container läuft nicht (häufig: Template-Arch ≠ Host-Arch)."
    echo "    pct destroy $CTID --purge && bash -c \"\$(wget -qLO - $ONE_LINER)\"" >&2
    exit 1
  fi
  pct set "$CTID" --onboot "$CT_ONBOOT" >/dev/null 2>&1 || true
  ok "Container läuft."

  local ip; ip="$(wait_ct_network "$CTID")" || die "CT bekam keine IP (DHCP? Bridge $CT_BRIDGE?)."
  ok "CT-IP: $ip"
  if ! verify_ct_dns "$CTID"; then die "DNS im CT defekt (siehe Diagnose)."; fi

  header "In-Container Setup (dauert einige Minuten)"
  run_inner
  # Passwort im CT persistieren, damit Updates/Anzeige den echten Login zeigen.
  pct exec "$CTID" -- bash -c "printf '%s\n' '${ADMIN_PASS}' > /root/mensa-admin-pass.txt; chmod 600 /root/mensa-admin-pass.txt; printf '%s\n' '${PASS_SOURCE}' > /root/mensa-admin-pass.source" >/dev/null 2>&1 || true
  read_back_credentials

  header "Verifikation"
  local svc http
  svc="$(pct exec "$CTID" -- systemctl is-active "$APP_NAME" 2>/dev/null || true)"
  [ "$svc" = "active" ] && ok "systemctl is-active $APP_NAME: active" || die "Service nicht active (Status: ${svc:-unbekannt})."
  http="$(pct exec "$CTID" -- curl -s -o /dev/null -w '%{http_code}' -L "http://127.0.0.1:${APP_PORT}/" || true)"
  { [ "$http" = "200" ] || [ "$http" = "302" ]; } && ok "HTTP / = $http" || die "Web-UI antwortet nicht (HTTP ${http:-000})."

  summary "$ip"
}

do_update() {
  header "Firmenmensa – Update"
  local id; id="$(find_ct_id_by_hostname "$CT_HOSTNAME")" || die "Kein laufender CT '$CT_HOSTNAME' gefunden. Nutze --id <N>."
  CTID="$id"
  ensure_ct_running "$CTID"
  local ip; ip="$(get_ct_ip "$CTID")" || die "Keine IP für CT $CTID."
  verify_ct_dns "$CTID" || true
  info "Update auf CT $CTID ($ip) ..."
  # Bestehendes Passwort aus dem CT übernehmen, damit die Anzeige = Login bleibt.
  read_back_credentials
  run_inner
  read_back_credentials
  local svc; svc="$(pct exec "$CTID" -- systemctl is-active "$APP_NAME" 2>/dev/null || true)"
  [ "$svc" = "active" ] && ok "Service active" || die "Service nach Update nicht active."
  summary "$ip"
}

do_uninstall() {
  header "Firmenmensa – Deinstallieren"
  local id; id="$(find_ct_id_by_hostname "$CT_HOSTNAME" || true)"
  [ -z "$id" ] && [ -n "${CTID:-}" ] && id="$CTID"
  [ -z "$id" ] && { warn "Kein CT '$CT_HOSTNAME' gefunden – nichts zu tun."; return 0; }
  warn "Container $id wird ZERSTÖRT (alle Daten gehen verloren)."
  if [ "$ASSUME_YES" -eq 0 ]; then read -r -p "Wirklich löschen? [j/N] " a; [[ "$a" =~ ^[jJ]$ ]] || die "Abgebrochen."; fi
  pct stop "$id" >/dev/null 2>&1 || true
  pct destroy "$id" || die "pct destroy fehlgeschlagen."
  ok "Container $id entfernt."
}

do_status() {
  local id; id="$(find_ct_id_by_hostname "$CT_HOSTNAME" || true)"
  [ -z "$id" ] && [ -n "${CTID:-}" ] && id="$CTID"
  [ -z "$id" ] && die "Kein CT gefunden. Nutze --id <N>."
  local st ip svc http
  st="$(pct status "$id" 2>/dev/null | awk '{print $2}')"
  ip="$(get_ct_ip "$id" || true)"
  echo "CT $id ($CT_HOSTNAME): ${st:-unbekannt}  IP: ${ip:-–}"
  if [ "$st" = "running" ]; then
    svc="$(pct exec "$id" -- systemctl is-active "$APP_NAME" 2>/dev/null || true)"
    http="$(pct exec "$id" -- curl -s -o /dev/null -w '%{http_code}' -L "http://127.0.0.1:${APP_PORT}/" 2>/dev/null || true)"
    echo "  $APP_NAME=${svc:-?}  http=${http:-?}"
    [ "${http:-000}" = "200" ] && echo "  URL: http://${ip}:${APP_PORT}"
  fi
}

summary() {
  local ip="$1"
  echo -e "\n${GREEN}${BOLD}╔══════════════════════════════════════════════════════════╗${NC}"
  echo -e "${GREEN}${BOLD}║  ${APP_TITLE} ist installiert und läuft!                  ║${NC}"
  echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════════════════╝${NC}"
  echo -e "  🆔 CT-ID     : ${CTID}"
  echo -e "  🌐 URL       : ${BLUE}http://${ip}:${APP_PORT}${NC}"
  echo -e "  🍽️  Kantine   : ${MENSA_NAME}${MENSA_CITY:+ · $MENSA_CITY}"
  echo -e "  🔑 Passwort  : ${ADMIN_PASS}  (${PASS_SOURCE:-gespeichert})"
  echo -e "     📄 Passwort-Datei im CT: /root/mensa-admin-pass.txt"
  echo -e "     ↳ aendern: ... -- --update --admin-pass NEUES_PASSWORT"
  echo -e "  📋 Feed      : ${BLUE}http://${ip}:${APP_PORT}/feed.xml${NC}"
  echo -e "  📜 Logs      : pct exec ${CTID} -- journalctl -u ${APP_NAME} -n 50 --no-pager"
  echo -e "  ♻️  Update    : bash -c \"\$(wget -qLO - $ONE_LINER)\" -- --update"
  echo -e "  🗑️  Deinstall: ... -- --uninstall"
  echo -e "  🔄 Reboot-Test: pct reboot ${CTID}  (danach ist die App via systemd wieder da)"
  echo ""
}

case "$MODE" in
  install)   do_install ;;
  update)    do_update ;;
  uninstall) do_uninstall ;;
  status)    do_status ;;
  *)         die "Unbekannter Modus: $MODE" ;;
esac