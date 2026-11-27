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
Service. Am Ende werden Web-UI-URL, **Passwort** und Feed-URL ausgegeben.

### Modi

```bash
# Neu-Installation (nächste freie CT-ID)
bash -c "$(wget -qLO - <RAW-URL>)"

# App-Code + Assets aktualisieren, Service neu starten
bash -c "$(wget -qLO - <RAW-URL>)" -- --update

# Status (Service + HTTP) des bestehenden Containers
bash -c "$(wget -qLO - <RAW-URL>)" -- --status

# Container entfernen
bash -c "$(wget -qLO - <RAW-URL>)" -- --uninstall
```

### Optionen

| Option | Default | Bedeutung |
|---|---|---|
| `--id <N>` | nächste freie | Container-ID (für `--update`/`--uninstall`/`--status`) |
| `--port <N>` | `8770` | Web-UI-Port im CT |
| `--name X` | `Firmenmensa` | Name der Kantine |
| `--city X` | (leer) | Ort |
| `--admin-pass X` | generiert | Admin-Passwort (wird in der Summary ausgegeben) |
| `--reset-pass` | – | Passwort auch bei bestehender Installation neu setzen |
| `--cores` / `--ram` / `--disk` | `2` / `2048` / `8` | vCPU / RAM (MB) / Disk (GB) |
| `--bridge` / `--storage` | `vmbr0` / `local-lvm` | Netz-Bridge / Rootfs-Storage |
| `--yes` | – | Keine Rückfrage (Automatisierung) |

> **Hinweis:** Das Rootfs wird per `--rootfs <storage>:<GB>` gesetzt (nicht
> `--disk`). Das Script wählt das Debian-Template passend zur Host-Architektur
> (amd64/arm64) und prüft nach `pct start`, ob der Container wirklich läuft.

## Erreichbarkeit

Nach der Installation: **`http://<CT-IP>:8770`** (IP wird am Ende ausgegeben).
Der Service bindet auf `0.0.0.0`, Port im Container offen. Der OpenMensa-Feed
liegt unter **`http://<CT-IP>:8770/feed.xml`**.

## Update

```bash
bash -c "$(wget -qLO - <RAW-URL>)" -- --update
```

Das aktualisiert App-Code + Assets im Container, baut das Frontend neu und
startet den Service neu. Das Admin-Passwort bleibt erhalten (es wird aus dem CT
zurückgelesen und in der Summary angezeigt).

## Deinstall

```bash
bash -c "$(wget -qLO - <RAW-URL>)" -- --uninstall
# oder direkt: pct destroy <CTID> --purge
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
shellcheck install/mensa-speiseplan.sh   # statische Analyse
unshare -rm bash test/mock-install.sh    # Installer-Mock (pct/pveam-Attrappen,
                                         #   braucht root-Mapping via unshare)
```

Der Mock-Harness deckt die Modi `install`/`--update`/`--status`/`--uninstall`
sowie die Einzeiler-Form ab und prüft u. a., dass `pct create --rootfs` (nicht
`--disk`) verwendet wird und das Debian-Template zur Host-Architektur passt.

## Sicherheit

- Admin-Passwort + CSRF-Token, aber **HTTP**. Für externen Zugriff einen
  HTTPS-Reverse-Proxy (Nginx/Caddy) davorsetzen.
- `MENSA_SECRET` wird bei der Installation zufällig erzeugt und in
  `/etc/mensa-speiseplan.env` gespeichert.
- Ausgelegt für **eine** Kantine (kein Multi-Tenant).

## Lizenz

AGPLv3 (wie das OpenMensa-Ökosystem, an das der Feed anknüpft).