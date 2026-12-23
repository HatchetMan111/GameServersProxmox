# Silverware Game Servers

A web app that deploys dedicated game servers to Proxmox VE as LXC containers, plus shell scripts and
Terraform/Packer templates for running the same servers without it.

## Proxmox VE Installer (LXC)

Dieser Fork ergänzt das Upstream-Projekt um einen vollständigen Proxmox-VE-One-Liner-Installer, eine
mobile/desktop-taugliche UI, PWA-Bausteine und einen `/health`-Endpunkt. Der Installer legt auf einem
Proxmox-Host einen unprivilegierten LXC-Container an, installiert Silverware Game Servers als
systemd-Dienst und prüft die Installation.

**Auf dem Proxmox-Host als root ausführen:**

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GameServersProxmox/main/install/gameservers.sh)"
```

Nicht-interaktiv (z. B. für Automatisierung; `CTID` ist optional, sonst nächste freie ID):

```bash
CTID=150 CPU=1 RAM=1024 DISK=4 STORAGE=local \
  bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GameServersProxmox/main/install/gameservers.sh)" -- --non-interactive
```

### Was das Script macht

1. Prüft `root`/`pct`, wählt die nächste freie CT-ID (`pvesh get /cluster/nextid`, überschreibbar mit `--id`) und
   prüft, dass die ID weder als CT noch als VM belegt ist.
2. Wählt den Storage automatisch: Thin-Pools (`lvmthin`, `zfspool`, `btrfs`) nur, wenn nach der Disk
   mindestens 25 % (min. 5 GB) frei bleiben; sonst `dir`/`lvm` mit genug Platz; sonst Abbruch vor `pct create`.
   Alternativ `STORAGE=<name>` bzw. `--storage <name>`.
3. Lädt bei Bedarf das Template `debian-12-standard` aus `local` (`pveam update`, `available`, `download`).
4. Erstellt einen unprivilegierten LXC: 1 vCPU, 1024 MB RAM, 4 GB Disk, `onboot: 1`,
   `features: nesting=1,keyctl=1`, `vmbr0` + DHCP (oder `STATIC_IP`/`GATEWAY`).
5. Installiert Python 3, venv, git und curl im CT, klont dieses Repo nach `/opt/gameservers`, installiert
   `proxmox-deployer/requirements.txt` in `/opt/gameservers/.venv`, legt den Dienstuser `gameservers`,
   `/var/lib/gameservers/deployer.db` und `/opt/gameservers/.env` (Rechte `600`, zufälliger `SECRET_KEY`) an.
6. Installiert `deploy/gameservers.service` (Gunicorn auf `0.0.0.0:5555`, 2 Worker, Timeout 3600 s für
   Deploy-Aufrufe), aktiviert und startet den Dienst.
7. Verifiziert `systemctl is-active gameservers` und `GET /health` und gibt URL, CT-ID, Ressourcen,
   das einmalig generierte Container-Root-Passwort und den Update-Befehl aus.

Voraussetzungen: Proxmox VE 8/9 mit root-SSH-Zugang, Internetzugang im CT für `apt`/`pip`/`git`, Template-
Storage `local` und ein `rootdir`-Storage mit genug Platz inkl. Reserve. `vmbr0` und DHCP sind Defaults.

### Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| leicht (nur UI/Verwaltung, wenige Deployments) | 1 | 1024 MB | 4 GB |
| mittel (viele parallele Deployments/Requests) | 2 | 2048 MB | 8 GB |
| build-/datenintensiv | 2–4 | 4096 MB+ | 16 GB+ |

Empfohlen für diese App: **1 vCPU, 1024 MB RAM, 4 GB Disk**. Flask + SQLite + Gunicorn sind leicht; die
eigentlichen Spielserver laufen in separaten CTs, die die App auf dem Proxmox-Host anlegt und verwaltet.
Der 4-GB-Default reicht für Code, venv und SQLite-Datenbank; bei sehr vielen gleichzeitigen Deployments
oder großem SQLite-Wachstum auf 8 GB erhöhen.

### Update

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GameServersProxmox/main/install/gameservers.sh)" -- --update
```

Aktualisiert Code und Python-Abhängigkeiten aus `main`, behält `.env` und `/var/lib/gameservers/deployer.db`
unverändert und startet den Dienst neu. Der Container wird über den Hostnamen `gameservers` gefunden; bei
mehreren Kandidaten `--id <CTID>` ergänzen. Fremde Container werden weder aktualisiert noch verändert.

### Deinstallieren

```bash
pct stop <CTID>
pct destroy <CTID> --purge
```

Vorher ggf. `/var/lib/gameservers/deployer.db` sichern (enthält Proxmox-Zugangsdaten) und auf dem
Proxmox-Host von der App verwaltete Spielserver-Container separat aufräumen.

### Sicherheitshinweis

- **Die Web-UI hat keinen Login.** Wer Port 5555 erreicht, kann Container deployen/löschen und
  Zugangsdaten einsehen. Nur im vertrauenswürdigen LAN, per VPN oder hinter einem authentifizierenden
  Reverse Proxy mit HTTPS betreiben – niemals direkt ins Internet stellen.
- Die App speichert Proxmox-Zugangsdaten im Klartext in `/var/lib/gameservers/deployer.db`. Vor
  Installation/Updates ein Backup bzw. einen Snapshot der bestehenden PVE-Konfiguration und CTs machen;
  den Container und die DB entsprechend schützen.
- Der LXC läuft unprivilegiert als Dienstuser `gameservers`; `.env` ist `600`. Das Root-Passwort des
  Test-CTs wird bei der Installation einmal angezeigt – danach ändern.
- Interne Ports im Spielserver-Kontext: Die App spricht den Proxmox-Host über API (8006) und SSH (22) an;
  im UI unter **Settings → Add Connection** die IP des Proxmox-Hosts eintragen (nicht `localhost`).

### Produktivbetrieb

Die App ist ein Admin-Werkzeug **ohne Login** und speichert Proxmox-Zugangsdaten im Klartext in der
SQLite-Datenbank. Für den Produktivbetrieb sollte der Container deshalb nicht direkt im LAN erreichbar
sein, sondern nur über VPN oder einen authentifizierenden HTTPS-Reverse-Proxy. Empfohlene Einrichtung:

#### 1. Vorbereiten

- Backup bzw. Snapshot der bestehenden PVE-Konfiguration und CTs/VMs erstellen; Wartungsfenster wählen.
- Feste CT-ID und statische IP reservieren (oder DHCP-Reservierung) und einen internen DNS-Namen
  (z. B. `games.example.internal`) auf die CT-IP zeigen lassen.
- `rootdir`-Storage mit genug Platz inkl. Thin-Pool-Reserve wählen; Template-Storage `local` vorhalten.
- Einen dedizierten Proxmox-Benutzer mit den nötigen Rechten für die App verwenden, statt dauerhaft
  `root@pam` zu speichern. Wichtig: Für das Provisioning braucht die App einen SSH-Login auf dem
  PVE-Host mit Passwort (der Benutzername vor `@` wird als SSH-User verwendet, z. B. `root@pam` →
  `root`). Ein API-Token allein kann keine Container provisionieren; ein dedizierter Benutzer muss
  daher per SSH anmeldbar sein und `pct`/`pvesh` ausführen dürfen (siehe
  [docs/getting-started.md](docs/getting-started.md)).
- PVE-Web-UI/API (8006) und SSH (22) nur aus dem Admin-/App-Netz erreichbar halten. Hat der PVE-Host ein
  gültiges TLS-Zertifikat, in der App **Verify SSL Certificate** aktivieren.

#### 2. Installation mit fester IP

```bash
CTID=150 STATIC_IP=192.168.1.50/24 GATEWAY=192.168.1.1 \
  bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GameServersProxmox/main/install/gameservers.sh)" -- --non-interactive
```

Der Installer wählt den Storage automatisch (Thin-Pool nur mit 25-%-Reserve); alternativ `STORAGE=local`
(oder den gewünschten Storage-Namen) setzen. Für viele parallele Deployments `CPU=2 RAM=2048 DISK=8`
setzen. Das generierte Root-Passwort des CTs wird einmal in der Zusammenfassung angezeigt: im CT
(`pct enter 150`) mit `passwd` ändern oder auf SSH-Key-Login umstellen.

Erster Check auf dem PVE-Host:

```bash
curl -fsS http://192.168.1.50:5555/health
# {"service":"silverware-game-servers","status":"ok"}
```

#### 3. Zugriff absichern (Pflicht)

- **Port 5555 niemals direkt ins Internet weiterleiten.** Ohne Reverse Proxy im selben Container per
  Proxmox-Firewall (Firewall für den CT aktivieren) bzw. externer Firewall nur die VPN- oder
  Reverse-Proxy-Quelle auf TCP 5555 zugreifen lassen.
- **Variante A – VPN:** Datenverkehr per VPN ins Admin-Netz; die UI bleibt auf `http://<CT-IP>:5555`
  erreichbar. Für volle PWA-Installierbarkeit zusätzlich HTTPS bereitstellen (siehe unten).
- **Variante B – HTTPS-Reverse-Proxy mit Authentifizierung:** eigenen Hostnamen auf Wurzel `/` zeigen
  lassen, gültiges TLS-Zertifikat verwenden und **alle** Pfade schützen (`/`, `/api/`, `/static/`,
  `/icons/`, `/offline.html`, `/manifest.webmanifest`, `/sw.js`). Eine Anmeldung nur auf `/` reicht
  nicht, weil die JSON-API sonst offen bleibt. `/health` kann für internes Monitoring ohne Auth
  erreichbar bleiben. Die App nicht unter einem Unterpfad (`/gameservers/`) einbinden, da Manifest und
  Service Worker `scope: /` verwenden.
- **Reverse Proxy im selben CT:** Gunicorn per systemd-Drop-in auf `127.0.0.1` binden, damit Port 5555
  nicht im LAN lauscht. Der Drop-in bleibt bei `--update` erhalten (im CT nach `pct enter 150` ausführen):

  ```bash
  mkdir -p /etc/systemd/system/gameservers.service.d
  cat >/etc/systemd/system/gameservers.service.d/bind-localhost.conf <<'EOF'
  [Service]
  ExecStart=
  ExecStart=/opt/gameservers/.venv/bin/gunicorn --bind 127.0.0.1:5555 --workers 2 --timeout 3600 --graceful-timeout 30 --access-logfile - --error-logfile - run:app
  EOF
  systemctl daemon-reload
  systemctl restart gameservers
  ```

  Läuft der Proxy auf einem anderen Host, kann Gunicorn auf `0.0.0.0:5555` bleiben, wenn die Firewall
  TCP 5555 ausschließlich für die Proxy-IP freigibt.
- **Nginx-Beispiel im selben CT** (Paket `nginx` und z. B. `apache2-utils` für `htpasswd`; Zertifikat und
  Zugangsdaten anpassen). Wichtig sind die langen Timeouts, weil Deployments synchron laufen und sonst
  nach 60 s mit `504 Gateway Time-out` abbrechen:

  ```nginx
  server {
      listen 443 ssl;
      server_name games.example.internal;

      ssl_certificate     /etc/ssl/certs/games.example.internal.crt;
      ssl_certificate_key /etc/ssl/private/games.example.internal.key;

      auth_basic           "Silverware Game Servers";
      auth_basic_user_file /etc/nginx/.htpasswd;

      location / {
          proxy_pass http://127.0.0.1:5555;
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_read_timeout 3700s;
          proxy_send_timeout 3700s;
      }
  }
  ```

  `/health` bleibt in diesem Beispiel ebenfalls geschützt; für unauthentifiziertes Monitoring einen
  eigenen `location = /health`-Block mit `auth_basic off;` und denselben `proxy_pass`-Einstellungen
  ergänzen. HTTP auf Port 80 bestenfalls auf HTTPS umleiten.

#### 4. Proxmox-Verbindung einrichten

Im UI unter **Settings → Add Connection**: Host-IP oder DNS-Name des PVE-Hosts, Port `8006`,
Benutzername und Passwort (für API **und** SSH-Provisioning) sowie ggf. **Verify SSL Certificate**
aktivieren und mit **Test** prüfen. Die App muss den PVE-Host auf `8006/tcp` und `22/tcp` erreichen;
`localhost` im Container ist der falsche Host. Gespeicherte Spielserver-Zugangsdaten (Steam-Tokens,
Passwörter, SSH-Keys) landen ebenfalls im Klartext in der DB und sollten nur bei Bedarf hinterlegt
werden.

#### 5. Backups

Alle Zustände stecken in `/var/lib/gameservers/deployer.db` und `/opt/gameservers/.env`. Auf dem
PVE-Host (CTID anpassen) für ein konsistentes Backup den Dienst kurz stoppen, DB und `.env` direkt auf
den Host ziehen und den Dienst wieder starten:

```bash
CTID=150
CTIP=192.168.1.50   # IP des Containers
STAMP=$(date +%F)
pct exec "$CTID" -- systemctl stop gameservers
pct pull "$CTID" /var/lib/gameservers/deployer.db "/root/gameservers-deployer-${STAMP}.db"
pct pull "$CTID" /opt/gameservers/.env "/root/gameservers-${STAMP}.env"
pct exec "$CTID" -- systemctl start gameservers
chmod 600 "/root/gameservers-deployer-${STAMP}.db" "/root/gameservers-${STAMP}.env"
for i in $(seq 1 20); do curl -fsS "http://${CTIP}:5555/health" && break; sleep 1; done
```

Schlägt ein Schritt fehl, den Dienst mit `pct exec "$CTID" -- systemctl start gameservers` wieder starten.
Die Backups **enthalten die Proxmox-Zugangsdaten im Klartext** – verschlüsselt und getrennt vom
Produktivsystem aufbewahren. Wiederherstellung (vorher Dienst stoppen, CTID/CTIP/Backup-Namen anpassen):

```bash
CTID=150
CTIP=192.168.1.50
STAMP=2026-12-23
pct exec "$CTID" -- systemctl stop gameservers
pct push "$CTID" "/root/gameservers-deployer-${STAMP}.db" /var/lib/gameservers/deployer.db --perms 640
pct exec "$CTID" -- chown gameservers:gameservers /var/lib/gameservers/deployer.db
pct push "$CTID" "/root/gameservers-${STAMP}.env" /opt/gameservers/.env --perms 600
pct exec "$CTID" -- chown gameservers:gameservers /opt/gameservers/.env
pct exec "$CTID" -- systemctl start gameservers
for i in $(seq 1 20); do curl -fsS "http://${CTIP}:5555/health" && break; sleep 1; done
```

Backups vor jedem `--update` und regelmäßig automatisieren; gelegentlich eine Wiederherstellung testen.

#### 6. Updates, Betrieb und Monitoring

- App-Update über den veröffentlichten One-Liner mit `-- --update` (siehe oben); `.env` und DB bleiben
  erhalten. Vorher Backup erstellen, danach `/health` und die Deployments-Ansicht prüfen.
- Betriebssystempakete im CT regelmäßig aktualisieren, z. B. auf dem Host:
  `pct exec 150 -- sh -c 'apt-get update && apt-get -y upgrade'`
- Monitoring: `GET /health` sollte `200` mit `{"status":"ok"}` liefern. Auf dem Host bei Problemen:
  `pct exec 150 -- systemctl status gameservers` und
  `pct exec 150 -- journalctl -u gameservers -n 100 --no-pager`.
- Der Dienst ist per systemd `enabled` und `Restart=always`; der CT hat `onboot: 1`, startet also nach
  einem PVE-Neustart automatisch. Storage-Reserven und DB-Größe im Blick behalten.
- Deployments dauern bei großen Steam-Downloads mehrere Minuten; der Gunicorn-Timeout von 3600 s ist
  dafür ausgelegt. Während eines Updates kurz auf laufende Deployments achten.

#### 7. PWA im Produktivbetrieb

Für die volle PWA-Installierbarkeit („Zum Home-Bildschirm hinzufügen“ mit Service Worker und
Offline-Shell) muss die UI über **HTTPS mit einem von den Clients als vertrauenswürdig akzeptierten
Zertifikat** auf Wurzel `/` erreichbar sein. Bei interner CA müssen die Geräte das CA-Zertifikat
kennen; bei einer öffentlichen Domain mit Let's-Encrypt-Zertifikat ist das automatisch der Fall.
Über reines LAN-HTTP `http://<CT-IP>:5555` funktionieren nur Manifest, Icons, Favicon und der
iOS-Web-Clip; Service Worker und Chrome-Install-Prompt bleiben deaktiviert.

### Bekannte Stolpersteine

- **PWA im LAN:** `http://<CT-IP>:5555` ist kein Secure Context. Manifest, Icons, Favicon und iOS-Web-Clip
  funktionieren, aber Service Worker (Offline-Shell) und der Chrome-Install-Prompt benötigen HTTPS oder
  `localhost`. Test über SSH-Tunnel: `ssh -N -L 5555:<CT-IP>:5555 root@<PVE-HOST>`, dann
  `http://localhost:5555` öffnen. Für dauerhafte PWA-Installierbarkeit einen HTTPS-Reverse-Proxy im
  LAN setzen.
- **Deploy-Aufrufe dauern lange:** Der systemd-Dienst hat `--timeout 3600`, damit die synchronen
  Install-Script-Läufe nicht in ein Gunicorn-Timeout laufen.
- **Storage/Template:** Der Installer wählt den Storage automatisch (`lvmthin`/`zfspool`/`btrfs` nur, wenn
  nach der Disk mindestens 25 % bzw. 5 GB frei bleiben; sonst `dir`/`lvm` mit genug Platz; sonst Abbruch).
  Das Debian-12-Template kommt aus `local`. Am 2026-12-22 mit nur 22,8 GB freiem Thin-Pool wählte das
  Script `local` (dir); am 2026-12-23 mit 44,4 GB frei `local-lvm` – beides regelkonform.
- **GUI/API des Proxmox-Hosts:** Der Installer installiert nur den Deployer-Container, keine Spielserver.
  Diese werden erst über die Web-UI auf dem Ziel-Host angelegt.

### UI/PWA-Verifikation

Die UI wurde mit `harness/ui_check.py` (Playwright/Chromium) auf Mobile (320–430 px), Tablet (768 px) und
Desktop (1024–1920 px) geprüft, inklusive offenem Drawer/Modal, `:focus-visible`, Hover, 16-px-Inputs,
Touch-Zielen ≥ 40 px, sicheren Bereichen (`env(safe-area-inset-*)`) und PWA-Bausteinen. Der
Installer-Ablauf wurde mit `harness/installer_mock_test.sh` (Mock-`pct`/`pvesm`/`pveam`) getestet.

```bash
# UI/PWA (benötigt laufende Instanz + Playwright)
pip install playwright && playwright install chromium
python3 harness/ui_check.py --base-url http://localhost:5555 --outdir harness/screenshots

# Installer-Mock (ohne echten Proxmox-Host, nutzt User-Namespace)
unshare -Ur bash harness/installer_mock_test.sh
```

### Live-Test-Nachweis

**Real auf Proxmox VE 9.1.1 getestet (2026-12-23, `ProxSmartHome` 10.120.1.11, Kernel 6.17.2-2-pve):**

- Getesteter Installer-Commit: `39e3db04a4334f1939b4d1b6c53c0100dee1df2f` (`main`); Raw-Link
  `https://raw.githubusercontent.com/HatchetMan111/GameServersProxmox/main/install/gameservers.sh` →
  HTTP 200, SHA-256 `7a230cf790e701451df1bf78de78466905dcede41dedbb6048a993ec7db8db39` (identisch mit lokal).
- **Frischer Install** über den veröffentlichten One-Liner mit `-- --non-interactive` → Exit 0.
  CT **104** `gameservers` @ **10.120.1.99:5555**, 1 vCPU / 1024 MB RAM / 4 GB Disk, `unprivileged: 1`,
  `onboot: 1`, `features: nesting=1,keyctl=1`, Storage **`local-lvm`** (Thin-Pool, 44,4 GB frei,
  25-%-Reserve eingehalten), Template `local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst`.
  `.env` = `600 gameservers:gameservers`, DB `/var/lib/gameservers/deployer.db` = `640`, Dienst aktiv.
- `systemctl is-active gameservers` = `active`; `GET /health` = `200 application/json`
  (`{"status":"ok","service":"silverware-game-servers"}`), `GET /` = `200`.
- **Reboot-Test:** `pct reboot 104` → Dienst wieder `active` (Poll nach 4 Iterationen), HTTP `/health`
  und `/` = `200`, IP unverändert `10.120.1.99`, `onboot: 1`.
- **Update-Test** über denselben veröffentlichten One-Liner mit `-- --update` → Exit 0, CT per Hostname
  gefunden. `.env` unverändert (SHA-256 `1afabdee…6cabc`), DB unverändert (SHA-256 `1ab4d2c8…569124`),
  MainPID `7281 → 403` (Dienst neu gestartet), `active`, `/health` = `200`.
- **Backup/Restore:** Der oben beschriebene Ablauf (`pct pull` → `pct push` → `chown`/`chmod`) wurde am
  Test-CT 104 verifiziert; DB- und `.env`-Hashes waren vor/nach dem Roundtrip identisch, Rechte
  `640`/`600`, Dienst danach `active`, `/health` = `200`.
- **UI/PWA:** `harness/ui_check.py` gegen die Live-Instanz über SSH-Tunnel (`localhost` →
  `10.120.1.99:5555`): **617 passed, 0 failed, 0 skipped** (Mobile 320/360/375/390/414/430 px,
  Tablet 768 px, Desktop 1024/1280/1440/1920 px; Drawer/Modals, Inputs ≥ 16 px, Touch-Ziele ≥ 40 px,
  `:focus-visible`, Hover). Direkt über LAN-HTTP `http://10.120.1.99:5555`: **614 passed, 0 failed,
  1 skipped** (nur Service-Worker/Offline-Test, da LAN-HTTP kein Secure Context ist). PWA: Manifest,
  Icons 192/512/maskable, Apple-Touch 180, Favicon = 200; `/sw.js` und `/manifest.webmanifest` mit
  `no-cache`; Service Worker auf `localhost` registriert, Offline-Reload zeigt die gecachte App-Shell.
  Screenshots (320/390/768/1440 px, Drawer, Modal, Offline-Shell) liegen unter
  `docs/screenshots/proxmox-live-*.png`.
- Logs auf dem Host: `/root/gameservers-install-2026-12-23-084802.log`,
  `/root/gameservers-update-2026-12-23-085457.log` (Rechte `600`, Root-Passwort-Zeile redigiert).
- Hinweis: Der Test-CT **104** wurde nach dem Test nicht entfernt; Root-Passwort wird hier nicht
  dokumentiert. Am 2026-12-22 lief derselbe One-Liner bereits erfolgreich auf CT 128 mit Storage `local`
  (siehe Storage-Hinweis oben); CT 128 war am Morgen des 23.12. nicht mehr vorhanden, daher wurde der
  Live-Test auf dem aktuellen Host-Zustand mit CT 104 wiederholt.

| Live 390 px | Live 1440 px |
|---|---|
| ![Live Mobile Dashboard](docs/screenshots/proxmox-live-390-dashboard.png) | ![Live Desktop Dashboard](docs/screenshots/proxmox-live-1440-dashboard.png) |
| **Mobile Drawer** | **Offline-App-Shell (localhost)** |
| ![Live Drawer](docs/screenshots/proxmox-live-390-mobile-drawer.png) | ![Live Offline](docs/screenshots/proxmox-live-390-offline-shell.png) |

## Status

**v0.1.0, alpha.** 217 games in the catalog; 72 install themselves after deploy, the rest get a
container sized for the game ([full list](docs/games.md)). LXC only for now. The web UI has **no
login**, so keep it on a trusted network ([SECURITY.md](SECURITY.md)).

## Screenshots

| Dashboard | Game catalog |
|---|---|
| ![Dashboard](docs/screenshots/dashboard.png) | ![Game catalog](docs/screenshots/servers.png) |
| **Deploying a server** | **Proxmox connections** |
| ![Deploy form](docs/screenshots/deploy.png) | ![Settings](docs/screenshots/settings.png) |

## Getting Started

You need a Proxmox VE 7 or 8 host reachable on ports 8006 and 22, with an LXC template downloaded.

**Quick start (Docker):**

1. Install and start [Docker Desktop](https://www.docker.com/products/docker-desktop).
2. Download the [zip](https://github.com/sp00nznet/gameservers/archive/refs/heads/main.zip) and unzip it.
3. Double-click `proxmox-deployer\start.bat` (Linux/macOS: `./proxmox-deployer/start.sh docker`).
4. Open <http://localhost:5555>. The dashboard shows "217 Available Servers".

**Step by step (Python 3.10+):**

```bash
git clone https://github.com/sp00nznet/gameservers.git
cd gameservers/proxmox-deployer
python3 -m venv venv && source venv/bin/activate   # Windows: venv\Scripts\activate
pip install -r requirements.txt
python run.py                                      # → Running on http://127.0.0.1:5555
```

Then add your Proxmox host under **Settings** and deploy a game. The full guide covers expected
output, common mistakes, the first deploy, and running without the web app:
**[docs/getting-started.md](docs/getting-started.md)**.

## Usage

Everything in the UI is also a JSON API, e.g. `curl localhost:5555/api/stats`.

| Topic | Doc |
|---|---|
| Setup, first deploy, single-host scripts, Terraform | [getting-started.md](docs/getting-started.md) |
| Running, upgrading, backing up | [running.md](docs/running.md) |
| REST API with examples | [api.md](docs/api.md) |
| Every game and its ports | [games.md](docs/games.md) |
| Per-game settings | [game-configuration.md](docs/game-configuration.md) |
| Firewall ports | [firewall.md](docs/firewall.md) |
| Troubleshooting | [troubleshooting.md](docs/troubleshooting.md) |
| How it's built | [architecture.md](docs/architecture.md), [data-model.md](docs/data-model.md) |

## Building from source

Nothing to compile. Build the image and run the tests (no Proxmox needed; CI runs the same):

```bash
cd proxmox-deployer
docker build -t silverware-deployer .
python -m unittest discover tests
```

## Contributors

See [CONTRIBUTORS.md](CONTRIBUTORS.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT, see [LICENSE](LICENSE). Game servers are downloaded from their official sources at install time;
none of their files are in this repo.
