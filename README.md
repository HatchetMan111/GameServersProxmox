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

### Bekannte Stolpersteine

- **PWA im LAN:** `http://<CT-IP>:5555` ist kein Secure Context. Manifest, Icons, Favicon und iOS-Web-Clip
  funktionieren, aber Service Worker (Offline-Shell) und der Chrome-Install-Prompt benötigen HTTPS oder
  `localhost`. Test über SSH-Tunnel: `ssh -N -L 5555:<CT-IP>:5555 root@<PVE-HOST>`, dann
  `http://localhost:5555` öffnen. Für dauerhafte PWA-Installierbarkeit einen HTTPS-Reverse-Proxy im
  LAN setzen.
- **Deploy-Aufrufe dauern lange:** Der systemd-Dienst hat `--timeout 3600`, damit die synchronen
  Install-Script-Läufe nicht in ein Gunicorn-Timeout laufen.
- **Template/Storage:** Der Installer nutzt `local` für das Template; `local-lvm` (Thin-Pool) wird nur
  gewählt, wenn die 25-%-Reserve eingehalten ist. Sonst bricht er vor `pct create` ab.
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
