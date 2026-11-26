#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Firmenmensa - Wochen-Speiseplan (React/Vite + Flask) fuer Proxmox VE
# Community-Scripts-konformer Einzeiler-Installer.
#
#   bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/MensaSpeiseplan/main/install/mensa-speiseplan.sh)"
#
# Variablen (optional per Umgebungsvariable ueberschreiben):
#   CTID=110        Container-ID (Standard: naechste freie)
#   MENSA_PORT=8770 Web-UI-Port im Container
#   MENSA_NAME      Name der Kantine
#   MENSA_ADMIN_PASSWORD  Admin-Passwort (Standard: admin - BITTE AENDERN)
#   FORCE=1         Vorhandenen Container gleichen Namens zerstoeren + neu
# ---------------------------------------------------------------------------
set -euo pipefail

APP_NAME="mensa-speiseplan"
APP_DIR="/opt/mensa-speiseplan"
REPO_URL="https://github.com/HatchetMan111/MensaSpeiseplan.git"
REPO_BRANCH="main"
MENSA_PORT="${MENSA_PORT:-8770}"
MENSA_NAME="${MENSA_NAME:-Firmenmensa}"
MENSA_CITY="${MENSA_CITY:-}"
MENSA_ADMIN_PASSWORD="${MENSA_ADMIN_PASSWORD:-admin}"
# Ressourcen (Default: 2 vCPU / 2 GB RAM / 8 GB Disk)
CT_CORES="${CT_CORES:-2}"
CT_MEMORY="${CT_MEMORY:-2048}"
CT_DISK="${CT_DISK:-8}"
CTID="${CTID:-}"
FORCE="${FORCE:-0}"
TEMPLATE="debian-12-standard"

# --- Farben / Logging ------------------------------------------------------
C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_BOLD=$'\033[1m'
msg_info()  { printf '%s==>%s %s\n' "$C_BLUE"   "$C_RESET" "$*"; }
msg_ok()    { printf '%s OK %s %s\n' "$C_GREEN"  "$C_RESET" "$*"; }
msg_warn()  { printf '%sWARN%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
msg_error() { printf '%sERR %s %s\n' "$C_RED"    "$C_RESET" "$*" >&2; }

# --- Fehlerbehandlung: komplette Kette ausgeben ----------------------------
on_error() {
  local rc=$?
  msg_error "Installation fehlgeschlagen (Exit-Code $rc)."
  printf '%s--- Kontext ---%s\n' "$C_BOLD" "$C_RESET" >&2
  printf 'CTID=%s APP_DIR=%s PORT=%s\n' "${CTID:-<leer>}" "$APP_DIR" "$MENSA_PORT" >&2
  if [[ -n "${CTID:-}" ]] && pct status "$CTID" >/dev/null 2>&1; then
    printf '%s--- journalctl (letzte 40 Zeilen) ---%s\n' "$C_BOLD" "$C_RESET" >&2
    pct exec "$CTID" -- journalctl -u "$APP_NAME" -n 40 --no-pager >&2 || true
  fi
  printf '%s--- Tipp ---%s\n' "$C_BOLD" "$C_RESET" >&2
  printf 'Fuer ein vollstaendiges bash-x-Log erneut starten:\n' >&2
  printf '  CTID=%s bash -x -c "$(wget -qLO - %s/install/%s.sh)"\n' \
    "${CTID:-<id>}" "https://raw.githubusercontent.com/HatchetMan111/MensaSpeiseplan/main" "$APP_NAME" >&2
  exit "$rc"
}
trap on_error ERR

# --- Hilfsfunktionen -------------------------------------------------------
need_cmd() { command -v "$1" >/dev/null 2>&1 || { msg_error "Befehl '$1' fehlt."; exit 1; }; }

next_free_ctid() {
  local id
  for id in $(seq 100 999); do
    if ! pct status "$id" >/dev/null 2>&1; then
      echo "$id"; return 0
    fi
  done
  msg_error "Keine freie CT-ID im Bereich 100-999 gefunden."; exit 1
}

existing_ctid_by_hostname() {
  local host="$1" id
  while read -r id _; do
    [[ -z "$id" ]] && continue
    if pct config "$id" 2>/dev/null | grep -q "^hostname: ${host}$"; then
      echo "$id"; return 0
    fi
  done < <(pct list 2>/dev/null | tail -n +2 | awk '{print $1}')
  return 1
}

# base64-uebertragung in den Container (kein stdin, keine Quoting-Probleme)
ct_push()  { local b64; b64=$(printf '%s' "$1" | base64 -w0); pct exec "$CTID" -- bash -c "echo '$b64' | base64 -d > '$2'"; }
ct_runb64(){ local b64; b64=$(printf '%s' "$1" | base64 -w0); pct exec "$CTID" -- bash -c "echo '$b64' | base64 -d | bash"; }

# ===========================================================================
# 1) Voraussetzungen
# ===========================================================================
[[ $EUID -eq 0 || "${MOCK_ROOT:-0}" == "1" ]] || { msg_error "Bitte als root ausfuehren (sudo -i)."; exit 1; }
for c in pct pveam; do need_cmd "$c"; done

msg_info "Starte Installation von '$APP_NAME' (Port $MENSA_PORT)"

# ===========================================================================
# 2) CT-ID bestimmen / Idempotenz
# ===========================================================================
EXISTING="$(existing_ctid_by_hostname "$APP_NAME" || true)"
if [[ -n "$EXISTING" ]]; then
  if [[ "$FORCE" != "1" ]]; then
    msg_warn "Container '$APP_NAME' existiert bereits (CT $EXISTING). Nichts zu tun."
    msg_info "Erzwingen mit: FORCE=1 CTID=$EXISTING <einzeiler>"
    CTID="$EXISTING"
    IP="$(pct exec "$CTID" -- hostname -I 2>/dev/null | awk '{print $1}')"
    msg_ok "Web-UI: http://${IP}:${MENSA_PORT}"
    exit 0
  fi
  msg_warn "FORCE=1 -> zerstoere bestehenden Container $EXISTING."
  pct destroy "$EXISTING" --purge
fi

if [[ -z "$CTID" ]]; then
  CTID="$(next_free_ctid)"
  msg_info "Verwende naechste freie CT-ID: $CTID"
fi
pct status "$CTID" >/dev/null 2>&1 && { msg_error "CT $CTID ist bereits belegt."; exit 1; }

# ===========================================================================
# 3) Template sicherstellen + Container erstellen
# ===========================================================================
if ! pveam list local 2>/dev/null | grep -q "$TEMPLATE"; then
  msg_info "Lade LXC-Template '$TEMPLATE' herunter ..."
  pveam download local "$TEMPLATE"
fi

msg_info "Erstelle LXC-Container $CTID ($CT_CORES vCPU / $CT_MEMORY MB / ${CT_DISK} GB) ..."
pct create "$CTID" "local:vztmpl/${TEMPLATE}" \
  --hostname "$APP_NAME" \
  --cores "$CT_CORES" \
  --memory "$CT_MEMORY" \
  --disk "local-lvm:${CT_DISK}" \
  --net0 "name=eth0,bridge=vmbr0,ip=dhcp" \
  --nameserver "1.1.1.1 9.9.9.9" \
  --features "nesting=1" \
  --onboot 1 \
  --unprivileged 1 \
  --ostype l26 \
  --description "Firmenmensa Wochen-Speiseplan (React/Vite + Flask)"

msg_info "Starte Container ..."
pct start "$CTID"
# Auf Netzwerk warten
for _ in $(seq 1 30); do
  pct exec "$CTID" -- test -e /etc/resolv.conf && break || sleep 1
done

# ===========================================================================
# 4) Konfiguration + App im Container installieren
# ===========================================================================
SECRET="$(tr -dc 'a-f0-9' </dev/urandom | head -c 32 || true)"
ENV_FILE="MENSA_PORT=\"${MENSA_PORT}\"
MENSA_NAME=\"${MENSA_NAME}\"
MENSA_CITY=\"${MENSA_CITY}\"
MENSA_ADMIN_PASSWORD=\"${MENSA_ADMIN_PASSWORD}\"
MENSA_SECRET=\"${SECRET}\"
"
msg_info "Schreibe Konfiguration nach /etc/mensa-speiseplan.env ..."
ct_push "$ENV_FILE" "/etc/mensa-speiseplan.env"
pct exec "$CTID" -- chmod 600 /etc/mensa-speiseplan.env

msg_info "Installiere Abhaengigkeiten + App (dies dauert einige Minuten) ..."
ct_runb64 "$(cat <<INNER
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends python3 python3-venv python3-pip nodejs npm git ca-certificates
rm -rf /opt/mensa-speiseplan
git clone --depth 1 --branch ${REPO_BRANCH} ${REPO_URL} /opt/mensa-speiseplan
cd /opt/mensa-speiseplan
python3 -m venv .venv
./.venv/bin/pip install --no-cache-dir --upgrade pip
./.venv/bin/pip install --no-cache-dir -r requirements.txt gunicorn
npm ci --no-audit --no-fund
npm run build
install -m 644 mensa-speiseplan.service /etc/systemd/system/mensa-speiseplan.service
systemctl daemon-reload
systemctl enable mensa-speiseplan.service
systemctl restart mensa-speiseplan.service
INNER
)"

# ===========================================================================
# 5) Verifikation
# ===========================================================================
msg_info "Verifiziere Service + Web-UI ..."
ACTIVE="$(pct exec "$CTID" -- systemctl is-active "$APP_NAME" 2>/dev/null || true)"
if [[ "$ACTIVE" != "active" ]]; then
  msg_error "Service ist nicht aktiv (Status: ${ACTIVE:-unbekannt})."
  pct exec "$CTID" -- journalctl -u "$APP_NAME" -n 60 --no-pager || true
  exit 1
fi
msg_ok "systemd-Service '$APP_NAME' ist aktiv."

HTTP="$(pct exec "$CTID" -- curl -fsS -o /dev/null -w '%{http_code}' "http://localhost:${MENSA_PORT}/" 2>/dev/null || true)"
if [[ "$HTTP" == "200" ]]; then
  msg_ok "Web-UI antwortet (HTTP $HTTP auf localhost:${MENSA_PORT})."
else
  msg_error "Web-UI antwortet nicht (HTTP ${HTTP:-keine}) - bitte Logs pruefen."
  pct exec "$CTID" -- journalctl -u "$APP_NAME" -n 60 --no-pager || true
  exit 1
fi

IP="$(pct exec "$CTID" -- hostname -I 2>/dev/null | awk '{print $1}')"
printf '\n%s============================================================%s\n' "$C_BOLD" "$C_RESET"
printf '  %sFirmenmensa ist installiert.%s\n' "$C_GREEN" "$C_RESET"
printf '  Web-UI : %shttp://%s:%s%s\n' "$C_BOLD" "${IP:-<CT-IP>}" "$MENSA_PORT" "$C_RESET"
printf '  CT-ID  : %s\n' "$CTID"
printf '  Admin  : Passwort "%s" (bitte aendern via /etc/mensa-speiseplan.env)\n' "$MENSA_ADMIN_PASSWORD"
printf '============================================================\n'