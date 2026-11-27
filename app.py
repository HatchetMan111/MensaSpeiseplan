"""Firmenmensa - schlanker Wochen-Speiseplan (JSON-API + React-Frontend).

Backend: Flask + SQLite. Liefert das gebaute Vite-Frontend (dist/) aus und
eine kleine JSON-API. Dazu ein OpenMensa-kompatibler XML-Feed (Feed v2).
"""
import os
import re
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


def _parse_meal_payload(data):
    """Gemeinsame Validierung fuer Anlegen/Bearbeiten. Liefert (werte, fehler)."""
    d = parse_date(data.get("date"))
    name = (data.get("name") or "").strip()
    if not d or not name:
        return None, "Datum und Gericht sind Pflicht."
    price = data.get("price")
    try:
        price = float(str(price).replace(",", ".")) if price not in (None, "") else None
    except (TypeError, ValueError):
        price = None
    return (
        d.isoformat(),
        (data.get("category") or "").strip(),
        name,
        (data.get("note") or "").strip(),
        price,
        (data.get("role") or "employee").strip() or "employee",
    ), None


@app.post("/api/meal")
@login_required
def api_add_meal():
    check_csrf()
    values, err = _parse_meal_payload(request.get_json(silent=True) or {})
    if err:
        return jsonify(error=err), 400
    db = get_db()
    cur = db.execute(
        "INSERT INTO meals (date, category, name, note, price, role) "
        "VALUES (?, ?, ?, ?, ?, ?)",
        values,
    )
    db.commit()
    return jsonify(ok=True, id=cur.lastrowid), 201


@app.post("/api/meal/<int:meal_id>/edit")
@login_required
def api_edit_meal(meal_id):
    """Bestehendes Gericht aendern (inkl. Verschieben auf anderen Tag)."""
    check_csrf()
    values, err = _parse_meal_payload(request.get_json(silent=True) or {})
    if err:
        return jsonify(error=err), 400
    db = get_db()
    cur = db.execute(
        "UPDATE meals SET date = ?, category = ?, name = ?, note = ?, price = ?, role = ? "
        "WHERE id = ?",
        values + (meal_id,),
    )
    db.commit()
    if cur.rowcount == 0:
        return jsonify(error="Gericht nicht gefunden."), 404
    return jsonify(ok=True)


@app.post("/api/week/copy")
@login_required
def api_copy_week():
    """Gerichte einer Woche in eine andere kopieren (Tage + Versatz)."""
    check_csrf()
    data = request.get_json(silent=True) or {}
    src = parse_date(data.get("from"))
    dst = parse_date(data.get("to"))
    if not src or not dst:
        return jsonify(error="Quelle ('from') und Ziel ('to') als ISO-Datum sind Pflicht."), 400
    delta = (dst - src).days
    db = get_db()
    rows = db.execute(
        "SELECT date, category, name, note, price, role FROM meals "
        "WHERE date >= ? AND date <= ? ORDER BY date, id",
        (src.isoformat(), (src + timedelta(days=6)).isoformat()),
    ).fetchall()
    for r in rows:
        new_date = date.fromisoformat(r["date"]) + timedelta(days=delta)
        db.execute(
            "INSERT INTO meals (date, category, name, note, price, role) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (new_date.isoformat(), r["category"], r["name"], r["note"], r["price"], r["role"]),
        )
    db.commit()
    return jsonify(ok=True, copied=len(rows))


@app.post("/api/feed/import")
@login_required
def api_feed_import():
    """OpenMensa-XML (Feed v2) importieren und als Gerichte speichern.

    replace=1: fuer jeden importierten Tag werden bestehende Eintraege
    dieses Tages vorher geloescht (Tage, die nicht im XML stehen, bleiben).
    """
    check_csrf()
    xml_text = request.get_data(as_text=True)
    if not xml_text or len(xml_text) > 1_000_000:
        return jsonify(error="XML fehlt oder ist zu gross (max. 1 MB)."), 400
    try:
        import xml.etree.ElementTree as ET

        root = ET.fromstring(xml_text)
    except ET.ParseError as e:
        return jsonify(error=f"Ungueltiges XML: {e}"), 400

    def local(tag: str) -> str:
        # Namespace-tolerant: matcht sowohl <day> als auch <openmensa:day>.
        return tag.rsplit("}", 1)[-1]

    meals_in = []
    for day in (el for el in root.iter() if local(el.tag) == "day"):
        d = parse_date(day.get("date") or "")
        if not d:
            continue
        for cat in (el for el in day.iter() if local(el.tag) == "category"):
            category = (cat.get("name") or "Allgemein").strip() or "Allgemein"
            for meal in (el for el in cat.iter() if local(el.tag) == "meal"):
                name = ""
                note = ""
                price = None
                role = "employee"
                for el in meal.iter():
                    t = local(el.tag)
                    if t == "name" and el.text and el.text.strip():
                        if not name:
                            name = el.text.strip()
                    elif t == "note" and el.text and el.text.strip():
                        note = el.text.strip() if not note else f"{note}; {el.text.strip()}"
                    elif t == "price" and el.text:
                        try:
                            price = float(el.text.strip().replace(",", "."))
                            role = (el.get("role") or "employee").strip() or "employee"
                        except ValueError:
                            pass
                if name:
                    meals_in.append((d, category, name, note, price, role))

    if not meals_in:
        return jsonify(error="Keine Gerichte im XML gefunden (<day date=...><category><meal><name>)."), 400

    db = get_db()
    replace = (request.args.get("replace") or "0") == "1"
    if replace:
        days = sorted({d.isoformat() for d, *_ in meals_in})
        db.executemany("DELETE FROM meals WHERE date = ?", [(day,) for day in days])
    inserted = 0
    for d, category, name, note, price, role in meals_in:
        db.execute(
            "INSERT INTO meals (date, category, name, note, price, role) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (d.isoformat(), category, name, note, price, role),
        )
        inserted += 1
    db.commit()
    n_days = len({d.isoformat() for d, *_ in meals_in})
    return jsonify(ok=True, days=n_days, meals=inserted, replace=replace)


@app.post("/api/meal/<int:meal_id>/delete")
@login_required
def api_delete_meal(meal_id):
    check_csrf()
    db = get_db()
    db.execute("DELETE FROM meals WHERE id = ?", (meal_id,))
    db.commit()
    return jsonify(ok=True)


# --------------------------------------------------------------------------- #
# Schnell-Editor: Woche als einfache Textzeilen (UI-Alternative zum XML)
# --------------------------------------------------------------------------- #
_WEEKDAYS_DE = {
    "montag": 0, "mo": 0, "dienstag": 1, "di": 1, "mittwoch": 2, "mi": 2,
    "donnerstag": 3, "do": 3, "freitag": 4, "fr": 4, "samstag": 5, "sa": 5,
    "sonntag": 6, "so": 6,
}
_PRICE_RE = re.compile(r"^\d+([.,]\d{1,2})?$")
_DATE_RE = re.compile(r"^(\d{1,2})\.(\d{1,2})\.?(\d{2,4})?$")


def _parse_week_text(text: str, week_monday: date):
    """Zeilen 'Tag | Gericht | Preis | Kategorie | Hinweis' -> Meals + Warnungen.

    Tag: Wochentag (Mo/Montag …, resolve auf die angezeigte Woche) oder Datum
    (25.11., 25.11.2026, 2026-11-25). Preis mit Punkt oder Komma, '€' erlaubt.
    Zeilen mit '#' sind Kommentare. Das 2. Feld nach dem Gericht wird als
    Kategorie gelesen, wenn es keine Zahl ist (klassisch 'Mo | Wurst | Dessert').
    """
    meals = []
    warnings = []
    for ln, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [p.strip() for p in re.split(r"[|;]", line)]
        if all(not p for p in parts):
            continue

        first = parts[0]
        d = parse_date(first)
        if not d:
            m = _DATE_RE.match(first)
            if m:
                dd, mm = int(m.group(1)), int(m.group(2))
                year = week_monday.year
                if m.group(3):
                    yy = int(m.group(3))
                    year = yy + 2000 if yy < 100 else yy
                try:
                    d = date(year, mm, dd)
                except ValueError:
                    pass
        if not d:
            wd = _WEEKDAYS_DE.get(first.lower().rstrip("."))
            if wd is not None:
                d = week_monday + timedelta(days=wd)
        if not d:
            warnings.append(f"Zeile {ln}: Datum/Tag '{first}' nicht erkannt – übersprungen.")
            continue

        rest = parts[1:]
        name = ""
        ni = -1
        for j, p in enumerate(rest):
            if p:
                name, ni = p, j
                break
        if not name:
            warnings.append(f"Zeile {ln}: kein Gericht angegeben – übersprungen.")
            continue

        after = rest[ni + 1:]
        price = None
        category = ""
        note = ""
        j = 0
        if after:
            p0 = after[0].replace("€", "").strip()
            if p0 == "":
                j = 1  # explizit leere Preisspalte: Mo | Wurst | | Dessert
            elif _PRICE_RE.fullmatch(p0.replace(",", ".")):
                price = float(p0.replace(",", "."))
                j = 1
        if len(after) > j:
            category = after[j]
        if len(after) > j + 1:
            note = after[j + 1]
        if len(after) > j + 2:
            warnings.append(f"Zeile {ln}: mehr als 5 Spalten – Rest ignoriert.")

        meals.append((d, category, name, note, price, "employee"))

    return meals, warnings


@app.post("/api/week/text")
@login_required
def api_week_text():
    """Woche aus Textzeilen speichern (ersetzt die angezeigte Woche komplett)."""
    check_csrf()
    data = request.get_json(silent=True) or {}
    monday = parse_date(data.get("week"))
    text = data.get("text") or ""
    if not monday:
        return jsonify(error="Wochenstart ('week') fehlt oder ist ungültig."), 400
    if len(text) > 200_000:
        return jsonify(error="Text zu groß (max. 200 KB)."), 400

    meals, warnings = _parse_week_text(text, monday)
    if not meals:
        return jsonify(error="Keine gültigen Zeilen gefunden.", warnings=warnings), 400

    db = get_db()
    end = monday + timedelta(days=6)
    db.execute(
        "DELETE FROM meals WHERE date >= ? AND date <= ?",
        (monday.isoformat(), end.isoformat()),
    )
    for d, category, name, note, price, role in meals:
        db.execute(
            "INSERT INTO meals (date, category, name, note, price, role) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (d.isoformat(), category, name, note, price, role),
        )
    db.commit()
    n_days = len({d.isoformat() for d, *_ in meals})
    return jsonify(ok=True, meals=len(meals), days=n_days, warnings=warnings)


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