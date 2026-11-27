"""Firmenmensa - schlanker Wochen-Speiseplan (JSON-API + React-Frontend).

Backend: Flask + SQLite. Liefert das gebaute Vite-Frontend (dist/) aus und
eine kleine JSON-API. Dazu ein OpenMensa-kompatibler XML-Feed (Feed v2).
"""
import os
import secrets
import sqlite3
from datetime import date, datetime, timedelta
from functools import wraps

from flask import (
    Flask, g, jsonify, request, session, abort, Response, send_from_directory,
)

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
DIST_DIR = os.path.join(BASE_DIR, "dist")
DB_PATH = os.environ.get("MENSA_DB", os.path.join(BASE_DIR, "mensa.db"))
ADMIN_PASSWORD = os.environ.get("MENSA_ADMIN_PASSWORD", "admin")
CANTEEN_NAME = os.environ.get("MENSA_NAME", "Firmenmensa")
CANTEEN_CITY = os.environ.get("MENSA_CITY", "")

app = Flask(__name__)
app.secret_key = os.environ.get("MENSA_SECRET", secrets.token_hex(32))

SCHEMA = """
CREATE TABLE IF NOT EXISTS meals (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    date       TEXT NOT NULL,
    category   TEXT NOT NULL DEFAULT '',
    name       TEXT NOT NULL,
    note       TEXT NOT NULL DEFAULT '',
    price      REAL,
    role       TEXT NOT NULL DEFAULT 'employee',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_meals_date ON meals(date);
"""


# --------------------------------------------------------------------------- #
# Datenbank
# --------------------------------------------------------------------------- #
def get_db():
    if "db" not in g:
        g.db = sqlite3.connect(DB_PATH)
        g.db.row_factory = sqlite3.Row
    return g.db


@app.teardown_appcontext
def close_db(_exc):
    db = g.pop("db", None)
    if db is not None:
        db.close()


def init_db():
    con = sqlite3.connect(DB_PATH)
    con.executescript(SCHEMA)
    con.commit()
    con.close()


# --------------------------------------------------------------------------- #
# Helfer
# --------------------------------------------------------------------------- #
def monday_of(d: date) -> date:
    return d - timedelta(days=d.weekday())


def parse_date(value):
    try:
        return datetime.strptime(value, "%Y-%m-%d").date()
    except (TypeError, ValueError):
        return None


def week_days(monday: date):
    return [monday + timedelta(days=i) for i in range(7)]


def meals_for_range(start: date, end: date):
    db = get_db()
    rows = db.execute(
        "SELECT * FROM meals WHERE date >= ? AND date <= ? ORDER BY date, id",
        (start.isoformat(), end.isoformat()),
    ).fetchall()
    grouped = {}
    for r in rows:
        grouped.setdefault(r["date"], []).append(dict(r))
    return grouped


@app.before_request
def ensure_csrf():
    if "csrf" not in session:
        session["csrf"] = secrets.token_hex(16)


def check_csrf():
    token = request.headers.get("X-CSRF-Token") or request.form.get("csrf", "")
    if not token or not secrets.compare_digest(token, session.get("csrf", "")):
        abort(403, description="CSRF-Token fehlt oder ungültig.")


def login_required(view):
    @wraps(view)
    def wrapped(*args, **kwargs):
        if not session.get("logged_in"):
            return jsonify(error="Nicht angemeldet."), 401
        return view(*args, **kwargs)
    return wrapped


def week_payload(monday: date):
    days = week_days(monday)
    grouped = meals_for_range(days[0], days[-1])
    return {
        "monday": monday.isoformat(),
        "days": [d.isoformat() for d in days],
        "meals": grouped,
        "today": date.today().isoformat(),
    }


# --------------------------------------------------------------------------- #
# JSON-API
# --------------------------------------------------------------------------- #
@app.get("/api/config")
def api_config():
    return jsonify(
        canteen_name=CANTEEN_NAME,
        canteen_city=CANTEEN_CITY,
        logged_in=bool(session.get("logged_in")),
        csrf=session["csrf"],
    )


@app.post("/api/login")
def api_login():
    check_csrf()
    pw = (request.get_json(silent=True) or {}).get("password", "")
    if secrets.compare_digest(pw, ADMIN_PASSWORD):
        session["logged_in"] = True
        session.permanent = True
        return jsonify(ok=True)
    return jsonify(error="Falsches Passwort."), 401


@app.post("/api/logout")
def api_logout():
    check_csrf()
    session.clear()
    return jsonify(ok=True)


@app.get("/api/meals")
def api_meals():
    monday = parse_date(request.args.get("week")) or monday_of(date.today())
    return jsonify(week_payload(monday))


@app.post("/api/meal")
@login_required
def api_add_meal():
    check_csrf()
    data = request.get_json(silent=True) or {}
    d = parse_date(data.get("date"))
    name = (data.get("name") or "").strip()
    if not d or not name:
        return jsonify(error="Datum und Gericht sind Pflicht."), 400
    price = data.get("price")
    try:
        price = float(str(price).replace(",", ".")) if price not in (None, "") else None
    except (TypeError, ValueError):
        price = None
    db = get_db()
    cur = db.execute(
        "INSERT INTO meals (date, category, name, note, price, role) "
        "VALUES (?, ?, ?, ?, ?, ?)",
        (
            d.isoformat(),
            (data.get("category") or "").strip(),
            name,
            (data.get("note") or "").strip(),
            price,
            (data.get("role") or "employee").strip() or "employee",
        ),
    )
    db.commit()
    return jsonify(ok=True, id=cur.lastrowid), 201


@app.post("/api/meal/<int:meal_id>/delete")
@login_required
def api_delete_meal(meal_id):
    check_csrf()
    db = get_db()
    db.execute("DELETE FROM meals WHERE id = ?", (meal_id,))
    db.commit()
    return jsonify(ok=True)


# --------------------------------------------------------------------------- #
# OpenMensa-Feed (Feed v2) + Frontend-Auslieferung
# --------------------------------------------------------------------------- #
@app.get("/feed.xml")
def feed():
    from xml.sax.saxutils import escape

    monday = parse_date(request.args.get("week")) or monday_of(date.today())
    grouped = meals_for_range(*[week_days(monday)[0], week_days(monday)[-1]])
    parts = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<openmensa version="2.1" xmlns="http://openmensa.org/open-mensa-v2">',
        "  <version>1.0</version>",
        "  <canteen>",
        f"    <name>{escape(CANTEEN_NAME)}</name>",
    ]
    for d in week_days(monday):
        iso = d.isoformat()
        if not grouped.get(iso):
            continue
        parts.append(f'    <day date="{iso}">')
        cats = {}
        for m in grouped[iso]:
            cats.setdefault(m["category"] or "Allgemein", []).append(m)
        for cat, items in cats.items():
            parts.append(f'      <category name="{escape(cat)}">')
            for m in items:
                parts.append("        <meal>")
                parts.append(f"          <name>{escape(m['name'])}</name>")
                if m["note"]:
                    parts.append(f"          <note>{escape(m['note'])}</note>")
                if m["price"] is not None:
                    parts.append(
                        f'          <price role="{escape(m["role"])}">'
                        f"{m['price']:.2f}</price>"
                    )
                parts.append("        </meal>")
            parts.append("      </category>")
        parts.append("    </day>")
    parts += ["  </canteen>", "</openmensa>"]
    return Response("\n".join(parts), mimetype="application/xml")


@app.get("/assets/<path:filename>")
def assets(filename):
    return send_from_directory(os.path.join(DIST_DIR, "assets"), filename)


@app.get("/")
@app.get("/<path:path>")
def spa(path=""):
    if path.startswith("api/") or path == "feed.xml":
        abort(404)
    index = os.path.join(DIST_DIR, "index.html")
    if not os.path.exists(index):
        return Response(
            "Frontend nicht gebaut. Bitte 'npm ci && npm run build' ausführen.",
            status=503, mimetype="text/plain",
        )
    return send_from_directory(DIST_DIR, "index.html")


# Schema beim Import anlegen: der systemd-Service startet gunicorn (app:app),
# __main__ läuft dort nie – ohne init_db() fehlt die Tabelle "meals" und
# /api/meals antwortet mit HTTP 500. CREATE TABLE IF NOT EXISTS ist idempotent,
# gefahrlos bei jedem Worker-Start.
init_db()

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("MENSA_PORT", "8770")))