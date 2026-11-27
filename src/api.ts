// Schlanker API-Client für das Flask-Backend.
export type Meal = {
  id: number;
  date: string;
  category: string;
  name: string;
  note: string;
  price: number | null;
  role: string;
};

export type WeekData = {
  monday: string;
  days: string[];
  meals: Record<string, Meal[]>;
  today: string;
};

export type Config = {
  canteen_name: string;
  canteen_city: string;
  logged_in: boolean;
  csrf: string;
};

// Wire-Format zum Backend: Preis als String ("2,50") erlaubt – die API
// akzeptiert Komma-Dezimalzahlen und rechnet selbst in Float um.
export type MealInput = {
  date?: string;
  category?: string;
  name?: string;
  note?: string;
  price?: string | number | null;
  role?: string;
};

async function req<T>(url: string, opts: RequestInit = {}): Promise<T> {
  // Achtung Reihenfolge: ...opts VOR headers – sonst ueberschreibt opts.headers
  // das zusammengeführte Objekt und der JSON-Content-Type geht verloren
  // (Flask liest den Body dann nicht -> "Falsches Passwort" bei jedem Login).
  const res = await fetch(url, {
    credentials: "same-origin",
    ...opts,
    headers: { "Content-Type": "application/json", ...(opts.headers || {}) },
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
  return data as T;
}

export const api = {
  config: () => req<Config>("/api/config"),
  week: (week?: string) =>
    req<WeekData>(`/api/meals${week ? `?week=${week}` : ""}`),
  login: (csrf: string, password: string) =>
    req<{ ok: boolean }>("/api/login", {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
      body: JSON.stringify({ password }),
    }),
  logout: (csrf: string) =>
    req<{ ok: boolean }>("/api/logout", {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
    }),
  addMeal: (csrf: string, meal: MealInput) =>
    req<{ ok: boolean; id: number }>("/api/meal", {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
      body: JSON.stringify(meal),
    }),
  editMeal: (csrf: string, id: number, meal: MealInput) =>
    req<{ ok: boolean }>(`/api/meal/${id}/edit`, {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
      body: JSON.stringify(meal),
    }),
  copyWeek: (csrf: string, from: string, to: string) =>
    req<{ ok: boolean; copied: number }>("/api/week/copy", {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
      body: JSON.stringify({ from, to }),
    }),
  saveWeekText: (csrf: string, week: string, text: string) =>
    req<{ ok: boolean; meals: number; days: number; warnings: string[] }>("/api/week/text", {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
      body: JSON.stringify({ week, text }),
    }),
  importFeed: (csrf: string, xml: string, replace: boolean) =>
    req<{ ok: boolean; days: number; meals: number; replace: boolean }>(
      `/api/feed/import?replace=${replace ? 1 : 0}`,
      {
        method: "POST",
        headers: { "X-CSRF-Token": csrf, "Content-Type": "application/xml" },
        body: xml,
      },
    ),
  deleteMeal: (csrf: string, id: number) =>
    req<{ ok: boolean }>(`/api/meal/${id}/delete`, {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
    }),
};