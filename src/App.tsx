import { useEffect, useState } from "react";
import { api, Config, Meal, WeekData } from "./api";

const WEEKDAYS = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"];

function addDays(iso: string, delta: number): string {
  const d = new Date(iso + "T00:00:00");
  d.setDate(d.getDate() + delta);
  return d.toISOString().slice(0, 10);
}

function fmtPrice(v: number | null): string {
  if (v === null || v === undefined) return "";
  return v.toFixed(2).replace(".", ",") + " €";
}

function fmtDay(iso: string): string {
  const d = new Date(iso + "T00:00:00");
  return d.toLocaleDateString("de-DE", { weekday: "long", day: "2-digit", month: "2-digit" });
}

type MealForm = { date: string; category: string; name: string; price: string; role: string; note: string };
const EMPTY_FORM: MealForm = { date: "", category: "", name: "", price: "", role: "employee", note: "" };

export default function App() {
  const [cfg, setCfg] = useState<Config | null>(null);
  const [week, setWeek] = useState<WeekData | null>(null);
  const [error, setError] = useState<string>("");
  const [mode, setMode] = useState<"public" | "admin">("public");
  const [pw, setPw] = useState("");
  const [form, setForm] = useState<MealForm>(EMPTY_FORM);
  const [busy, setBusy] = useState(false);

  async function loadWeek(monday?: string) {
    try {
      setWeek(await api.week(monday));
      setError("");
    } catch (e) {
      setError(String((e as Error).message));
    }
  }

  useEffect(() => {
    (async () => {
      try {
        const c = await api.config();
        setCfg(c);
        if (c.logged_in) setMode("admin");
      } catch (e) {
        setError(String((e as Error).message));
      }
      await loadWeek();
    })();
  }, []);

  async function doLogin() {
    if (!cfg) return;
    setBusy(true);
    try {
      await api.login(cfg.csrf, pw);
      const c = await api.config();
      setCfg(c);
      setMode("admin");
      setPw("");
      setError("");
    } catch (e) {
      setError(String((e as Error).message));
    } finally {
      setBusy(false);
    }
  }

  async function doLogout() {
    if (!cfg) return;
    await api.logout(cfg.csrf);
    const c = await api.config();
    setCfg(c);
    setMode("public");
  }

  async function addMeal() {
    if (!cfg || !week) return;
    setBusy(true);
    try {
      await api.addMeal(cfg.csrf, { ...form, date: form.date || week.days[0] });
      setForm(EMPTY_FORM);
      await loadWeek(week.monday);
      setError("");
    } catch (e) {
      setError(String((e as Error).message));
    } finally {
      setBusy(false);
    }
  }

  async function delMeal(id: number) {
    if (!cfg || !week) return;
    if (!confirm("Gericht löschen?")) return;
    await api.deleteMeal(cfg.csrf, id);
    await loadWeek(week.monday);
  }

  if (!cfg || !week) {
    return (
      <div className="center">
        <div className="card">Lade Speiseplan … {error && <p className="err">{error}</p>}</div>
      </div>
    );
  }

  const isAdmin = mode === "admin" && cfg.logged_in;
  const thisMonday = addDays(week.today, -((new Date(week.today + "T00:00:00").getDay() + 6) % 7));

  return (
    <>
      <header className="topbar">
        <a className="brand" href="/">🍽️ {cfg.canteen_name}</a>
        <nav>
          <a href="#" onClick={(e) => { e.preventDefault(); setMode("public"); }}>Speiseplan</a>
          {cfg.logged_in ? (
            <>
              <a href="#" onClick={(e) => { e.preventDefault(); setMode("admin"); }}>Pflegen</a>
              <a href="#" onClick={(e) => { e.preventDefault(); doLogout(); }}>Abmelden</a>
            </>
          ) : (
            <a href="#" onClick={(e) => { e.preventDefault(); setMode("admin"); }}>Anmelden</a>
          )}
        </nav>
      </header>

      <main className="container">
        {error && <p className="err">{error}</p>}

        <div className="weeknav">
          <h1>Woche vom {week.monday.split("-").reverse().join(".")}</h1>
          <a className="btn" href="#" onClick={(e) => { e.preventDefault(); loadWeek(addDays(week.monday, -7)); }}>‹ Woche</a>
          <a className="btn" href="#" onClick={(e) => { e.preventDefault(); loadWeek(thisMonday); }}>Heute</a>
          <a className="btn" href="#" onClick={(e) => { e.preventDefault(); loadWeek(addDays(week.monday, 7)); }}>Woche ›</a>
          <a className="btn" href={`/feed.xml?week=${week.monday}`} target="_blank" rel="noreferrer">XML-Feed</a>
        </div>

        {isAdmin && (
          <div className="card">
            <h2 style={{ marginTop: 0 }}>Gericht hinzufügen</h2>
            <div className="grid">
              <div>
                <label>Datum</label>
                <input type="date" value={form.date || week.days[0]}
                  onChange={(e) => setForm({ ...form, date: e.target.value })} />
              </div>
              <div>
                <label>Kategorie</label>
                <input placeholder="z. B. Hauptgericht" value={form.category}
                  onChange={(e) => setForm({ ...form, category: e.target.value })} />
              </div>
              <div>
                <label>Preis-Rolle</label>
                <select value={form.role} onChange={(e) => setForm({ ...form, role: e.target.value })}>
                  <option value="employee">Mitarbeiter</option>
                  <option value="student">Azubi/Student</option>
                  <option value="other">Gast</option>
                </select>
              </div>
              <div>
                <label>Preis (€)</label>
                <input inputMode="decimal" placeholder="2,50" value={form.price}
                  onChange={(e) => setForm({ ...form, price: e.target.value })} />
              </div>
              <div style={{ gridColumn: "1 / -1" }}>
                <label>Gericht</label>
                <input placeholder="Rührei mit Rahmspinat" value={form.name}
                  onChange={(e) => setForm({ ...form, name: e.target.value })} />
              </div>
              <div style={{ gridColumn: "1 / -1" }}>
                <label>Hinweis (optional)</label>
                <input placeholder="vegetarisch, mit Fisch …" value={form.note}
                  onChange={(e) => setForm({ ...form, note: e.target.value })} />
              </div>
            </div>
            <div className="row-actions">
              <button className="btn primary" disabled={busy || !form.name.trim()} onClick={addMeal}>
                Hinzufügen
              </button>
            </div>
          </div>
        )}

        {mode === "admin" && !cfg.logged_in && (
          <div className="card login">
            <h2 style={{ marginTop: 0 }}>Anmelden</h2>
            <label>Passwort</label>
            <input type="password" value={pw} onChange={(e) => setPw(e.target.value)}
              onKeyDown={(e) => { if (e.key === "Enter") doLogin(); }} />
            <div className="row-actions">
              <button className="btn primary" disabled={busy} onClick={doLogin}>Anmelden</button>
            </div>
          </div>
        )}

        {week.days.map((iso, i) => {
          const meals = week.meals[iso] || [];
          return (
            <section key={iso} className={"day" + (iso === week.today ? " today" : "")}>
              <h2>
                <span>{WEEKDAYS[i]}, {iso.split("-").reverse().join(".")}</span>
                {iso === week.today && <span className="badge">heute</span>}
              </h2>
              {meals.length === 0 && <div className="empty">Kein Essen eingetragen.</div>}
              {meals.map((m: Meal) => (
                <div className="meal" key={m.id}>
                  <div>
                    {m.category && <div className="cat">{m.category}</div>}
                    <div className="m-name">{m.name}</div>
                    {m.note && <div className="m-note">{m.note}</div>}
                  </div>
                  <div style={{ display: "flex", alignItems: "center", gap: 14 }}>
                    <span className="m-price">{fmtPrice(m.price)}</span>
                    {isAdmin && (
                      <button className="btn danger" onClick={() => delMeal(m.id)}>Löschen</button>
                    )}
                  </div>
                </div>
              ))}
            </section>
          );
        })}
      </main>

      <footer className="foot">
        {cfg.canteen_name}{cfg.canteen_city ? ` · ${cfg.canteen_city}` : ""}
      </footer>
    </>
  );
}