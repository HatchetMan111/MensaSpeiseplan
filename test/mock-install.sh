#!/usr/bin/env bash
# =============================================================================
# Mock-Harness fuer den Proxmox-Installer (ohne echtes Proxmox).
# Ersetzt pct/pveam/pvesh durch Attrappen, fuehrt den Installer in mehreren
# Modi aus und prueft die kritischen Punkte:
#   - pct create nutzt --rootfs (NICHT --disk) und --ostype debian (NICHT l26)
#   - arch-bewusste Template-Wahl (amd64 auf x86-Host)
#   - Modi: install / --update / --status / --uninstall
#   - Inner-Skript-Syntax (wird per base64/gepusht -> bash -n)
#   - Summary zeigt URL + Passwort
#
# Aufruf:  bash test/mock-install.sh
# =============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
INSTALLER="$HERE/../install/mensa-speiseplan.sh"
WORK="$(mktemp -d)"
MOCKBIN="$WORK/bin"; mkdir -p "$MOCKBIN"
LOG="$WORK/mock.log"; : > "$LOG"
INNER_OK="$WORK/inner.ok"; : > "$INNER_OK"
export MOCK_LOG="$LOG" MOCK_INNER_OK="$INNER_OK" WORK

PASS=0; FAIL=0
check() { # check <name> <condition-exit>
  if [ "$2" -eq 0 ]; then echo "  ok   $1"; PASS=$((PASS+1));
  else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi
}
ck0() { [ "$1" -eq 0 ] && echo 0 || echo 1; }   # Exit-Code -> 0/1 (SC2046-frei)

# --- Attrappe: pct ---------------------------------------------------------
cat > "$MOCKBIN/pct" <<'MOCK'
#!/usr/bin/env bash
echo "pct $*" >> "$MOCK_LOG"
cmd="${1:-}"; shift || true
case "$cmd" in
  status)
    # Nach "create" existiert der CT (Marker) -> running; CT_EXISTS=1 erzwingt es
    if [ -f "$WORK/created" ] || { [ "${CT_EXISTS:-0}" = "1" ] && [ "${1:-}" = "100" ]; }; then
      echo "status: running"; exit 0
    fi
    exit 1 ;;
  list)
    if [ -f "$WORK/created" ] || [ "${CT_EXISTS:-0}" = "1" ]; then
      echo "VMID Status Lock Name"; echo "100 running mensa-speiseplan"
    else
      echo "VMID Status Lock Name"
    fi
    exit 0 ;;
  config)  echo "hostname: mensa-speiseplan"; exit 0 ;;
  create|start|set|stop) : > "$WORK/created"; exit 0 ;;
  destroy)  rm -f "$WORK/created"; exit 0 ;;
  push)
    # pct push <id> <SRC> <DST>  -> SRC (vom Installer gerendert) fuer spaeter merken
    cp "${3:-/dev/null}" "$WORK/inner.sh" 2>/dev/null || true
    exit 0 ;;
  exec)
    S="$*"
    if [[ "$S" == *"bash /root/mensa-inner.sh"* ]]; then
      # Inner-Skript-Syntax pruefen (vom push-Mock kopiert)
      if [ -f "$WORK/inner.sh" ]; then
        if bash -n "$WORK/inner.sh"; then echo INNER_OK >> "$MOCK_INNER_OK"; else echo INNER_FAIL >> "$MOCK_INNER_OK"; fi
      fi
    elif [[ "$S" == *"mensa-admin-pass.txt"* ]]; then
      echo "MockPass123"
    elif [[ "$S" == *"mensa-admin-pass.source"* ]]; then
      echo "gespeichert"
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
  list)
    # passendes amd64-Template lokal vorhanden -> kein Download nötig
    echo "debian-12-standard_12.11-1_amd64.tar.zst"
    exit 0 ;;
  available)
    echo "debian-12-standard_12.11-1_amd64.tar.zst"
    exit 0 ;;
  download) exit 0 ;;
  *) exit 0 ;;
esac
MOCK

# --- Attrappe: pvesh -------------------------------------------------------
cat > "$MOCKBIN/pvesh" <<'MOCK'
#!/usr/bin/env bash
echo "pvesh $*" >> "$MOCK_LOG"
echo 100
exit 0
MOCK

chmod +x "$MOCKBIN/pct" "$MOCKBIN/pveam" "$MOCKBIN/pvesh"

# dpkg-Attrappe: Host-Arch = amd64 (sonst nimmt der Harness die echte Host-Arch)
cat > "$MOCKBIN/dpkg" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "--print-architecture" ]; then echo amd64; exit 0; fi
exec /usr/bin/dpkg "$@"
MOCK
chmod +x "$MOCKBIN/dpkg"

run_install() { # run_install [args...]
  : > "$LOG"; : > "$INNER_OK"
  # Inner-Skript fuer den pct-exec-Mock bereitstellen (push-Mock kopiert es selbst)
  sed -n "/^cat <<'INNEREOF'$/,/^INNEREOF$/p" "$INSTALLER" | sed '1d;$d' > "$WORK/inner.sh"
  local exists=0
  rm -f "$WORK/created"
  case " $* " in *" --update "*|*" --status "*|*" --uninstall "*) exists=1 ;; esac
  PATH="$MOCKBIN:$PATH" MOCK_ROOT=1 CTID="" CT_EXISTS=$exists bash "$INSTALLER" --yes "$@" 2>&1
}

echo "=================================================================="
echo " Test 1: Neu-Installation (Default)"
echo "=================================================================="
OUT="$(run_install)"; RC=$?
echo "$OUT" | sed 's/^/    /'
check "Exit-Code 0" "$(ck0 $RC)"
grep -q "pct create" "$LOG";                                     check "pct create aufgerufen" $?
grep -q -- "--rootfs local-lvm:8" "$LOG";                        check "pct create nutzt --rootfs (nicht --disk)" $?
grep -q -- "--ostype debian" "$LOG";                             check "pct create nutzt --ostype debian" $?
! grep -q -- "--disk" "$LOG";                                     check "kein ungültiges --disk" $?
! grep -q -- "ostype l26" "$LOG";                                 check "kein ungültiges ostype l26" $?
grep -q -- "--onboot 1" "$LOG";                                  check "onboot=1 gesetzt" $?
grep -q -- "_amd64.tar" "$LOG";                                  check "amd64-Template gewählt (arch-bewusst)" $?
grep -q INNER_OK "$INNER_OK";                                    check "Inner-Skript Syntax ok" $?
grep -q "systemctl enable" "$WORK/inner.sh";                     check "systemd enable im Inner" $?
grep -q "npm run build" "$WORK/inner.sh";                        check "npm run build im Inner" $?
grep -q "gunicorn" "$WORK/inner.sh";                             check "gunicorn im Inner" $?
grep -q "init_db" "$WORK/inner.sh";                              check "DB-Init im Inner" $?
grep -q "mensa-admin-pass.txt" "$WORK/inner.sh" || grep -q "mensa-admin-pass.txt" "$LOG"; check "Passwort-Persistenz im Setup" $?
echo "$OUT" | grep -q "http://192.168.1.50:8770";                check "Summary zeigt Web-UI-URL" $?
echo "$OUT" | grep -q "Passwort";                                check "Summary zeigt Passwort" $?

echo
echo "=================================================================="
echo " Test 2: --status"
echo "=================================================================="
OUT="$(run_install --status)"; RC=$?
echo "$OUT" | sed 's/^/    /'
check "Exit-Code 0" "$(ck0 $RC)"
echo "$OUT" | grep -qi "mensa-speiseplan";                       check "Status nennt CT" $?

echo
echo "=================================================================="
echo " Test 3: --uninstall"
echo "=================================================================="
OUT="$(run_install --uninstall)"; RC=$?
check "Exit-Code 0" "$(ck0 $RC)"
grep -q "pct destroy" "$LOG";                                    check "pct destroy aufgerufen" $?

echo
echo "=================================================================="
echo " Test 4: --update"
echo "=================================================================="
OUT="$(run_install --update)"; RC=$?
echo "$OUT" | sed 's/^/    /'
check "Exit-Code 0" "$(ck0 $RC)"
grep -q "systemctl is-active" "$LOG";                            check "Update verifiziert Service" $?
grep -q INNER_OK "$INNER_OK";                                    check "Update: Inner-Skript Syntax ok" $?

echo
echo "=================================================================="
echo " Test 5: Einzeiler-Form (bash -c ... -- --status, \$0-Fallback)"
echo "=================================================================="
: > "$LOG"; : > "$INNER_OK"
sed -n "/^cat <<'INNEREOF'$/,/^INNEREOF$/p" "$INSTALLER" | sed '1d;$d' > "$WORK/inner.sh"
OUT="$(PATH="$MOCKBIN:$PATH" MOCK_ROOT=1 CTID="" CT_EXISTS=1 bash -c "$(printf 'bash %q --status' "$INSTALLER")" 2>&1)"; RC=$?
check "Einzeiler --status Exit 0" "$(ck0 $RC)"
! echo "$OUT" | grep -qi "Unbekannte Option";                    check "kein 'Unbekannte Option: --'" $?

echo
echo "=================================================================="
printf ' Ergebnis: %d ok, %d FAIL\n' "$PASS" "$FAIL"
echo "=================================================================="
rm -rf "$WORK"
[ "$FAIL" -eq 0 ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }