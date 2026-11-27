import { useEffect, useRef, useState } from "react";
import { api, Config, Meal, WeekData } from "./api";

const WEEKDAYS = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"];

const TEXT_FORMAT_HINT = "Tag | Gericht | Preis | Kategorie | Hinweis – Tag: Mo/Di/…, 25.11. oder 25.11.2026. Zeilen mit # sind Kommentare.";

// Woche als einfache Textzeilen darstellen (fuer den Schnell-Editor)
function weekToText(w: WeekData): string {
  const lines: string[] = [
    `# Woche vom ${w.monday.split("-").reverse().join(".")}`,
    `# ${TEXT_FORMAT_HINT}`,
  ];
  w.days.forEach((iso, i) => {
    const meals = w.meals[iso] || [];
    if (meals.length === 0) {
      lines.push(`# ${WEEKDAYS[i]}: keine Einträge`);
      return;
    }
    for (const m of meals) {
      const cols = [
        WEEKDAYS[i],
        m.name,
        m.price === null || m.price === undefined ? "" : m.price.toFixed(2).replace(".", ","),
        m.category,
        m.note,
      ];
      while (cols.length > 2 && cols[cols.length - 1] === "") cols.pop(); // leere Endspalten kuerzen
      lines.push(cols.join(" | "));
    }
  });
  return lines.join("\n");
}

function addDays(iso: string, delta: number): string {
  const d = new Date(iso + "T00:00:00");
  d.setDate(d.getDate() + delta);
  return d.toISOString().slice(0, 10);
}

function fmtPrice(v: number | null): string {
  if (v === null || v === undefined) return "";
  return v.toFixed(2).replace(".", ",") + " €";
}

type MealForm = { date: string; category: string; name: string; price: string; role: string; note: string };
const EMPTY_FORM: MealForm = { date: "", category: "", name: "", price: "", role: "employee", note: "" };

export default function App() {
  const [cfg, setCfg] = useState<Config | null>(null);
  const [week, setWeek] = useState<WeekData | null>(null);
  const [error, setError] = useState<string>("");
  const [notice, setNotice] = useState<string>("");
  const [mode, setMode] = useState<"public" | "admin">("public");
  const [pw, setPw] = useState("");
  const [form, setForm] = useState<MealForm>(EMPTY_FORM);
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState<Meal | null>(null);   // Gericht wird bearbeitet
  const [xmlReplace, setXmlReplace] = useState(false);          // XML-Import: Tage ersetzen
  const [editorText, setEditorText] = useState("");             // Schnell-Editor-Inhalt
  const formRef = useRef<HTMLDivElement>(null);
  const fileRef = useRef<HTMLInputElement>(null);
  const textDirty = useRef(false);   // true = Editor-Inhalt manuell geändert, nicht auto-überschreiben

  async function loadWeek(monday?: string) {
    try {
      const w = await api.week(monday);
      setWeek(w);
      if (!textDirty.current) setEditorText(weekToText(w)); // Editor frisch befüllen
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

  // "Neu anlegen" an einem bestimmten Tag vorbereiten und zum Formular springen
  function startAddFor(iso: string) {
    setEditing(null);
    setForm({ ...EMPTY_FORM, date: iso });
    setError("");
    setNotice("");
    formRef.current?.scrollIntoView({ behavior: "smooth", block: "start" });
    formRef.current?.querySelector("input")?.focus();
  }

  // Bestehendes Gericht ins Formular laden und zum Formular springen
  function startEdit(m: Meal) {
    setEditing(m);
    setForm({
      date: m.date,
      category: m.category,
      name: m.name,
      price: m.price === null || m.price === undefined ? "" : String(m.price).replace(".", ","),
      role: m.role,
      note: m.note,
    });
    setError("");
    setNotice("");
    formRef.current?.scrollIntoView({ behavior: "smooth", block: "start" });
  }

  function cancelEdit() {
    setEditing(null);
    setForm(EMPTY_FORM);
  }

  async function saveMeal() {
    if (!cfg || !week) return;
    setBusy(true);
    try {
      const payload = { ...form, date: form.date || week.days[0] };
      if (editing) {
        await api.editMeal(cfg.csrf, editing.id, payload);
        setNotice("Gericht aktualisiert.");
        setEditing(null);
        setForm(EMPTY_FORM);
      } else {
        await api.addMeal(cfg.csrf, payload);
        setNotice("Gericht hinzugefügt.");
        // Formular behalten (Datum), damit schnell hintereinander eingetragen werden kann
        setForm({ ...form, name: "", note: "", price: "" });
      }
      await loadWeek(week.monday);
      setError("");
    } catch (e) {
      setError(String((e as Error).message));
    } finally {
      setBusy(false);
    }
  }

  async function copyPrevWeek() {
    if (!cfg || !week) return;
    if (!confirm("Gerichte der Vorwoche in diese Woche kopieren?")) return;
    setBusy(true);
    try {
      const r = await api.copyWeek(cfg.csrf, addDays(week.monday, -7), week.monday);
      await loadWeek(week.monday);
      setNotice(r.copied > 0 ? `${r.copied} Gerichte aus der Vorwoche übernommen.` : "Die Vorwoche hat keine Gerichte zum Kopieren.");
      setError("");
    } catch (e) {
      setError(String((e as Error).message));
    } finally {
      setBusy(false);
    }
  }

  async function importXml(ev: React.ChangeEvent<HTMLInputElement>) {
    if (!cfg || !week) return;
    const file = ev.target.files?.[0];
    ev.target.value = ""; // Wiederauswahl derselben Datei erlauben
    if (!file) return;
    setBusy(true);
    try {
      const xml = await file.text();
      const r = await api.importFeed(cfg.csrf, xml, xmlReplace);
      await loadWeek(week.monday);
      setNotice(`XML importiert: ${r.days} Tage, ${r.meals} Gerichte${r.replace ? " (bestehende Tage ersetzt)" : ""}.`);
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
    if (editing && editing.id === id) cancelEdit();
    await api.deleteMeal(cfg.csrf, id);
    await loadWeek(week.monday);
  }

  // Schnell-Editor: Woche aus dem Textzeilen-Feld speichern (ersetzt die Woche)
  async function saveEditorText() {
    if (!cfg || !week) return;
    if (!confirm("Die angezeigte Woche mit dem Inhalt des Text-Editors ersetzen?")) return;
    setBusy(true);
    try {
      const r = await api.saveWeekText(cfg.csrf, week.monday, editorText);
      textDirty.current = false;
      await loadWeek(week.monday);
      const w = r.warnings.length ? ` Warnungen: ${r.warnings.join(" ")}` : "";
      setNotice(`Text-Editor gespeichert: ${r.meals} Gerichte an ${r.days} Tagen.${w}`);
      setError("");
    } catch (e) {
      setError(String((e as Error).message));
    } finally {
      setBusy(false);
    }
  }

  function fillEditorFromWeek() {
    if (!week) return;
    textDirty.current = false;
    setEditorText(weekToText(week));
    setNotice("");
    setError("");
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
        {notice && <p className="notice">{notice}</p>}

        <div className="weeknav">
          <h1>Woche vom {week.monday.split("-").reverse().join(".")}</h1>
          <a className="btn" href="#" onClick={(e) => { e.preventDefault(); loadWeek(addDays(week.monday, -7)); }}>‹ Woche</a>
          <a className="btn" href="#" onClick={(e) => { e.preventDefault(); loadWeek(thisMonday); }}>Heute</a>
          <a className="btn" href="#" onClick={(e) => { e.preventDefault(); loadWeek(addDays(week.monday, 7)); }}>Woche ›</a>
          <a className="btn" href={`/feed.xml?week=${week.monday}`} target="_blank" rel="noreferrer">XML-Feed</a>
          {isAdmin && (
            <>
              <a className="btn" href={`/feed.xml?week=${week.monday}`} download="speiseplan.xml">XML herunterladen</a>
              <button className="btn" disabled={busy} onClick={copyPrevWeek}>Vorwoche kopieren</button>
            </>
          )}
        </div>

        {isAdmin && (
          <>
            <div className="card" ref={formRef}>
              <h2 style={{ marginTop: 0 }}>{editing ? "Gericht bearbeiten" : "Gericht hinzufügen"}</h2>
              {editing && (
                <p className="edit-hint">Änderungen speichern oder <button className="linklike" onClick={cancelEdit}>abbrechen</button>.</p>
              )}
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
                    onChange={(e) => setForm({ ...form, name: e.target.value })}
                    onKeyDown={(e) => { if (e.key === "Enter") saveMeal(); }} />
                </div>
                <div style={{ gridColumn: "1 / -1" }}>
                  <label>Hinweis (optional)</label>
                  <input placeholder="vegetarisch, mit Fisch …" value={form.note}
                    onChange={(e) => setForm({ ...form, note: e.target.value })} />
                </div>
              </div>
              <div className="row-actions">
                {editing ? (
                  <>
                    <button className="btn primary" disabled={busy || !form.name.trim()} onClick={saveMeal}>
                      Änderungen speichern
                    </button>
                    <button className="btn" disabled={busy} onClick={cancelEdit}>Abbrechen</button>
                  </>
                ) : (
                  <button className="btn primary" disabled={busy || !form.name.trim()} onClick={saveMeal}>
                    Hinzufügen
                  </button>
                )}
              </div>
            </div>

            <div className="card xmlcard">
              <h2 style={{ marginTop: 0 }}>XML-Feed</h2>
              <p className="xml-hint">
                Diese Woche als OpenMensa-XML herunterladen, extern bearbeiten (Excel, Texteditor,
                andere Tools) und wieder hochladen. Der Feed <code>/feed.xml</code> entsteht immer
                automatisch aus den eingetragenen Gerichten.
              </p>
              <div className="row-actions">
                <button className="btn" disabled={busy} onClick={() => fileRef.current?.click()}>
                  XML importieren …
                </button>
                <input ref={fileRef} type="file" accept=".xml,text/xml,application/xml" style={{ display: "none" }}
                  onChange={importXml} />
                <label className="check">
                  <input type="checkbox" checked={xmlReplace}
                    onChange={(e) => setXmlReplace(e.target.checked)} />
                  importierte Tage vorher leeren (ersetzt bestehende Einträge dieser Tage)
                </label>
              </div>
            </div>

            <div className="card xmlcard">
              <h2 style={{ marginTop: 0 }}>Schnell-Editor (Woche als Text)</h2>
              <p className="xml-hint">
                Ganze Woche direkt hier bearbeiten – ohne XML-Datei. Eine Zeile pro Gericht:
                {" "}<code>{TEXT_FORMAT_HINT}</code>{" "}
                Beim Speichern wird die angezeigte Woche komplett ersetzt (Zeile löschen = Gericht weg).
              </p>
              <textarea
                className="editor"
                rows={14}
                spellCheck={false}
                value={editorText}
                onChange={(e) => { textDirty.current = true; setEditorText(e.target.value); }}
              />
              <div className="row-actions">
                <button className="btn primary" disabled={busy} onClick={saveEditorText}>
                  Woche speichern
                </button>
                <button className="btn" disabled={busy} onClick={fillEditorFromWeek}>
                  Aus Woche neu füllen
                </button>
              </div>
            </div>
          </>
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
                <span className="day-head">
                  {iso === week.today && <span className="badge">heute</span>}
                  {isAdmin && (
                    <button className="btn small" onClick={() => startAddFor(iso)}>+ Gericht</button>
                  )}
                </span>
              </h2>
              {meals.length === 0 && <div className="empty">Kein Essen eingetragen.</div>}
              {meals.map((m: Meal) => (
                <div className="meal" key={m.id}>
                  <div>
                    {m.category && <div className="cat">{m.category}</div>}
                    <div className="m-name">{m.name}</div>
                    {m.note && <div className="m-note">{m.note}</div>}
                  </div>
                  <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                    <span className="m-price">{fmtPrice(m.price)}</span>
                    {isAdmin && (
                      <>
                        <button className="btn small" onClick={() => startEdit(m)}>Bearbeiten</button>
                        <button className="btn danger" onClick={() => delMeal(m.id)}>Löschen</button>
                      </>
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