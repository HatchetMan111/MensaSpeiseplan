#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

# Konfiguration (optional per Umgebungsvariable überschreiben)
export MENSA_NAME="${MENSA_NAME:-Firmenmensa}"
export MENSA_CITY="${MENSA_CITY:-}"
export MENSA_PORT="${MENSA_PORT:-8770}"
# WICHTIG: im Produktivbetrieb ein sicheres Passwort setzen!
export MENSA_ADMIN_PASSWORD="${MENSA_ADMIN_PASSWORD:-admin}"

if [ ! -d ".venv" ]; then
  python3 -m venv .venv
  ./.venv/bin/pip install -q -r requirements.txt
fi

exec ./.venv/bin/python app.py