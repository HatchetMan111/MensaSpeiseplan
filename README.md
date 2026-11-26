# Firmenmensa – Wochen-Speiseplan (Proxmox)

Schlanke, **lokal** gehostete Web-App für die Speiseplanung einer einzelnen
Kantine/Firmenmensa. React-/Vite-Frontend + Flask-JSON-API + SQLite, läuft als
**systemd-Service in einem Proxmox-LXC-Container**. Keine Cloud, keine externen
Dienste.

## Funktionen

- **Öffentliche Wochenansicht** (Mo–So) mit Wochen-Navigation und „heute"-Marker.
- **Admin-Bereich** (Passwort): Gerichte anlegen (Datum, Kategorie, Name, Preis,
  Rolle, Hinweis) und löschen.
- **OpenMensa-Feed** unter `/feed.xml` (Feed v2) – optional an openmensa.org oder
  eine App anbindbar.

## Einzeiler-Installation (Proxmox-Host, als root)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/MensaSpeiseplan/main/install/mensa-speiseplan.sh)"
```

Das Script erstellt automatisch einen LXC-Container (nächste freie CT-ID,
2 vCPU / 2 GB RAM / 8 GB Disk, `onboot=1`), installiert alles und startet den
Service. Am Ende wird die Web-UI-URL ausgegeben.

### Optionale Variablen

```bash
CTID=120 \
MENSA_PORT=8770 \
MENSA_NAME="Kantine Musterfirma" \
MENSA_ADMIN_PASSWORD="geheim123" \
FORCE=1 \
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/MensaSpeiseplan/main/install/mensa-speiseplan.sh)"
```

| Variable | Default | Bedeutung |
|---|---|---|
| `CTID` | nächste freie | Container-ID |
| `MENSA_PORT` | `8770` | Web-UI-Port |
| `MENSA_NAME` | `Firmenmensa` | Name der Kantine |
| `MENSA_CITY` | (leer) | Ort |
| `MENSA_ADMIN_PASSWORD` | `admin` | Admin-Passwort (**ändern!**) |
| `FORCE` | `0` | `1` = vorhandenen Container gleichen Namens zerstören + neu |
| `CT_CORES` / `CT_MEMORY` / `CT_DISK` | `2` / `2048` / `8` | Ressourcen |

## Erreichbarkeit

Nach der Installation: **`http://<CT-IP>:8770`** (IP wird am Ende ausgegeben).
Der Service bindet auf `0.0.0.0`, Port im Container offen.

## Update

Im Container (oder per `pct exec <CTID> --`):

```bash
cd /opt/mensa-speiseplan
git pull
npm ci && npm run build
sudo systemctl restart mensa-speiseplan
```

## Deinstall

```bash
pct destroy <CTID> --purge
```

## Entwicklung (lokal, ohne Proxmox)

```bash
# Backend (Port 8770)
python3 -m venv .venv && ./.venv/bin/pip install -r requirements.txt
MENSA_ADMIN_PASSWORD=admin ./.venv/bin/python app.py

# Frontend getrennt (Dev-Server mit Proxy auf :8770)
npm ci && npm run dev
```

Für den Betrieb muss das Frontend gebaut sein (`npm run build`), Flask liefert
`dist/` aus.

## Tests

```bash
bash -n install/mensa-speiseplan.sh      # Syntax
bash test/mock-install.sh                # Installer-Mock (pct/pveam Attrappen)
```

## Sicherheit

- Admin-Passwort + CSRF-Token, aber **HTTP**. Für externen Zugriff einen
  HTTPS-Reverse-Proxy (Nginx/Caddy) davorsetzen.
- `MENSA_SECRET` wird bei der Installation zufällig erzeugt und in
  `/etc/mensa-speiseplan.env` gespeichert.
- Ausgelegt für **eine** Kantine (kein Multi-Tenant).

## Lizenz

AGPLv3 (wie das OpenMensa-Ökosystem, an das der Feed anknüpft).