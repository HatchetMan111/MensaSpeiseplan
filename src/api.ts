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

async function req<T>(url: string, opts: RequestInit = {}): Promise<T> {
  const res = await fetch(url, {
    credentials: "same-origin",
    headers: { "Content-Type": "application/json", ...(opts.headers || {}) },
    ...opts,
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
  addMeal: (csrf: string, meal: Partial<Meal>) =>
    req<{ ok: boolean; id: number }>("/api/meal", {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
      body: JSON.stringify(meal),
    }),
  deleteMeal: (csrf: string, id: number) =>
    req<{ ok: boolean }>(`/api/meal/${id}/delete`, {
      method: "POST",
      headers: { "X-CSRF-Token": csrf },
    }),
};