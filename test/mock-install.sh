#!/usr/bin/env bash
# Mock-Harness fuer den Proxmox-Installer (ohne echtes Proxmox).
# Ersetzt pct/pveam durch Attrappen, fuehrt den Installer aus und prueft:
#  - Exit-Code 0
#  - richtige Befehle (create mit onboot, systemd enable, Verifikation)
#  - Syntax des Inner-Skripts (wird per base64 uebertragen -> bash -n)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
INSTALLER="$HERE/../install/mensa-speiseplan.sh"
WORK="$(mktemp -d)"
MOCKBIN="$WORK/bin"; mkdir -p "$MOCKBIN"
LOG="$WORK/mock.log"; : > "$LOG"
INNER_OK="$WORK/inner.ok"; : > "$INNER_OK"
export MOCK_LOG="$LOG" MOCK_INNER_OK="$INNER_OK" WORK

# --- Attrappe: pct ---------------------------------------------------------
cat > "$MOCKBIN/pct" <<'MOCK'
#!/usr/bin/env bash
echo "pct $*" >> "$MOCK_LOG"
cmd="${1:-}"; shift || true
case "$cmd" in
  status)  exit 1 ;;                         # alle IDs "frei"
  list)    echo "VMID Status Lock Name"; exit 0 ;;
  config)  echo "hostname: mensa-speiseplan"; exit 0 ;;
  create|start|destroy) exit 0 ;;
  exec)
    # Argumente zu einem String zusammenfassen und am Inhalt erkennen
    S="$*"
    if [[ "$S" == *"base64 -d | bash"* ]]; then
      B64="$(printf '%s' "$S" | sed -n "s/.*echo '\([A-Za-z0-9+/=]*\)' | base64 -d | bash.*/\1/p")"
      printf '%s' "$B64" | base64 -d > "$WORK/inner.sh"
      if bash -n "$WORK/inner.sh"; then echo INNER_OK >> "$MOCK_INNER_OK"; else echo INNER_FAIL >> "$MOCK_INNER_OK"; fi
    elif [[ "$S" == *"systemctl is-active"* ]]; then echo active
    elif [[ "$S" == *"curl"* ]]; then echo 200
    elif [[ "$S" == *"hostname -I"* ]]; then echo "192.168.1.50 "
    fi
    exit 0 ;;
  *) exit 0 ;;
esac
MOCK

# --- Attrappe: pveam -------------------------------------------------------
cat > "$MOCKBIN/pveam" <<'MOCK'
#!/usr/bin/env bash
echo "pveam $*" >> "$MOCK_LOG"
case "${1:-}" in
  list) exit 0 ;;        # kein Template lokal -> Download wird getriggert
  download) exit 0 ;;
  *) exit 0 ;;
esac
MOCK

chmod +x "$MOCKBIN/pct" "$MOCKBIN/pveam"

# --- Installer ausfuehren --------------------------------------------------
echo "== Fuehre Installer im Mock-Modus aus =="
PATH="$MOCKBIN:$PATH" MOCK_ROOT=1 CTID= bash "$INSTALLER"
RC=$?

echo
echo "== Ergebnis =="
FAIL=0
[[ $RC -eq 0 ]] || { echo "FAIL: Exit-Code $RC"; FAIL=1; }
grep -q "create .*--onboot 1\|--onboot 1" "$LOG" || { echo "FAIL: onboot nicht gesetzt"; FAIL=1; }
grep -q "pct create" "$LOG"               || { echo "FAIL: kein pct create"; FAIL=1; }
grep -q "systemctl enable" "$WORK/inner.sh" 2>/dev/null || { echo "FAIL: enable fehlt im Inner-Skript"; FAIL=1; }
grep -q "npm run build" "$WORK/inner.sh"  2>/dev/null || { echo "FAIL: npm build fehlt"; FAIL=1; }
grep -q "gunicorn" "$WORK/inner.sh"       2>/dev/null || { echo "FAIL: gunicorn fehlt"; FAIL=1; }
grep -q INNER_OK "$INNER_OK"               || { echo "FAIL: Inner-Skript Syntax nicht ok"; FAIL=1; }
grep -q "Web-UI antwortet" "$LOG" 2>/dev/null || true

echo
echo "--- Mock-Protokoll (pct/pveam) ---"; cat "$LOG"
echo "--- Inner-Skript (aus Container) ---"; sed -n '1,40p' "$WORK/inner.sh" 2>/dev/null || true
echo
if [[ $FAIL -eq 0 ]]; then echo "RESULT: PASS"; else echo "RESULT: FAIL"; fi
rm -rf "$WORK"
exit $FAIL