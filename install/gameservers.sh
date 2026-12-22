#!/usr/bin/env bash
# =============================================================================
#  Silverware Game Servers – Proxmox VE One-Liner Installer
#  App:    https://github.com/sp00nznet/gameservers (proxmox-deployer, Flask)
#  Repo:   https://github.com/HatchetMan111/GameServersProxmox
#  Zweck:  Erstellt einen unprivilegierten LXC-Container, installiert Silverware
#          Game Servers (Gunicorn + venv) als systemd-Service und verifiziert
#          die Web-UI über /health.
#  Aufruf (auf dem Proxmox-Host, als root):
#      bash gameservers.sh [--update] [--debug] [--non-interactive]
#  Nicht-interaktiv (Automation):
#      CTID=150 CPU=2 RAM=2048 DISK=4 STORAGE=local \
#      bash gameservers.sh --non-interactive
# =============================================================================
set -Eeuo pipefail
# C-Locale erzwingt Punkt als Dezimaltrenner in awk/pvesm – sonst bricht
# die Storage-Berechnung auf deutschsprachigen Hosts (z. B. "157,5").
export LC_ALL=C

# ── Konfiguration ───────────────────────────────────────────────────────────
APP_NAME="Silverware Game Servers"
APP_SLUG="gameservers"
APP_PORT="5555"
REPO_URL="${REPO_URL:-https://github.com/HatchetMan111/GameServersProxmox.git}"
REPO_BRANCH="${REPO_BRANCH:-main}"
INSTALL_DIR="/opt/${APP_SLUG}"
DATA_DIR="/var/lib/${APP_SLUG}"
SERVICE_USER="${APP_SLUG}"
SERVICE_NAME="${APP_SLUG}"
HEALTH_PATH="/health"
SELF_URL="${SELF_URL:-https://raw.githubusercontent.com/HatchetMan111/GameServersProxmox/main/install/gameservers.sh}"
# shellcheck disable=SC2034  # für GitHub-Release-Abfrage des Upstream-Repos
GH_OWNER="sp00nznet"
# shellcheck disable=SC2034
GH_REPO="gameservers"

# ── Defaults (per Umgebungsvariable überschreibbar) ─────────────────────────
DEFAULT_CPU=1
DEFAULT_RAM=1024               # MB – Flask + Gunicorn, SQLite; reicht für die UI
DEFAULT_DISK=4                 # GB – Code, venv, SQLite; Spielserver laufen in eigenen CTs
DEFAULT_BRIDGE="vmbr0"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="12"

# ── Zustand ─────────────────────────────────────────────────────────────────
CTID="${CTID:-}"
CPU="${CPU:-$DEFAULT_CPU}"
RAM="${RAM:-$DEFAULT_RAM}"
DISK="${DISK:-$DEFAULT_DISK}"
UNPRIV="${UNPRIV:-1}"
BRIDGE="${BRIDGE:-$DEFAULT_BRIDGE}"
STATIC_IP="${STATIC_IP:-}"     # z. B. 192.168.1.50/24, leer = DHCP
GATEWAY="${GATEWAY:-}"         # z. B. 192.168.1.1
CT_PASSWORD="${CT_PASSWORD:-}"
STORAGE="${STORAGE:-}"
TEMPLATE_VOLID=""
CT_IP=""
NON_INTERACTIVE=0
ACTION="install"
CURRENT_STAGE="Initialisierung"

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }

# Vollständige Fehlerkette statt nur der letzten Zeile.
on_error() {
  local exit_code=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$exit_code"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    printf '================================================\n'
  } >&2
  if [[ -n "${CTID:-}" ]] && pct status "$CTID" &>/dev/null; then
    {
      printf -- '---- systemctl status %s ----\n' "$SERVICE_NAME"
      pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l 2>&1 || true
      printf -- '---- journalctl -u %s -n 100 ----\n' "$SERVICE_NAME"
      pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 100 --no-pager 2>&1 || true
    } >&2
  fi
  printf 'Komplette Ausgabe steht oben. Für den vollen Trace erneut mit --debug starten.\n' >&2
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

usage() {
  cat <<EOF
${APP_NAME}-Installer für Proxmox VE

  bash $0 [Optionen]

Optionen:
  --update              Vorhandene Installation aktualisieren (CT wird über
                        Hostname '${APP_SLUG}' automatisch gefunden, sonst CTID setzen)
  --id <CTID>           Container-ID vorgeben
  --storage <name>      Storage für die Root-Disk vorgeben (Default: automatisch)
  --debug, -x           Bash-Trace (set -x) für vollständige Fehlersuche
  --non-interactive     Keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  -h, --help            Diese Hilfe

Umgebungsvariablen: CTID CPU RAM DISK UNPRIV BRIDGE STATIC_IP GATEWAY
                    STORAGE CT_PASSWORD REPO_URL REPO_BRANCH
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
while (($#)); do
  case "$1" in
    --update)          ACTION="update" ;;
    --id)
      [[ $# -ge 2 ]] || { msg_err "--id braucht einen Wert."; exit 1; }
      CTID="$2"; shift ;;
    --id=*)            CTID="${1#--id=}" ;;
    --storage)
      [[ $# -ge 2 ]] || { msg_err "--storage braucht einen Wert."; exit 1; }
      STORAGE="$2"; shift ;;
    --storage=*)       STORAGE="${1#--storage=}" ;;
    --debug|-x)        set -x ;;
    --non-interactive) NON_INTERACTIVE=1 ;;
    -h|--help)         usage; exit 0 ;;
    *)                 msg_err "Unbekannte Option: $1"; usage; exit 1 ;;
  esac
  shift
done

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || {
    msg_err "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
    exit 1
  }
  command -v pct >/dev/null || {
    msg_err "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
    exit 1
  }
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if ((NON_INTERACTIVE)); then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer
  else
    read -erp "${prompt}: " answer
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
  local prompt=$1 default=${2:-n} answer=""
  if ((NON_INTERACTIVE)); then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

# ── Container-Erkennung / Validierung ──────────────────────────────────────
next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[0-9]+$ ]] || id=100
  while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
    ((id++)) || true
  done
  printf '%s\n' "$id"
}

ct_hostname() {
  pct config "$1" 2>/dev/null \
    | awk -F': ' '/^hostname:/ {print $2; exit}' || true
}

find_existing_ct() {
  local id host
  for id in $(pct list 2>/dev/null | awk 'NR>1 {print $1}'); do
    host=$(ct_hostname "$id")
    if [[ "$host" == "$APP_SLUG" ]]; then
      printf '%s\n' "$id"
      return 0
    fi
  done
  return 1
}

validate_ctid() {
  local id=$1
  [[ "$id" =~ ^[0-9]+$ ]] || { msg_err "CTID muss numerisch sein."; return 1; }
  ((id >= 100 && id <= 999999999)) || {
    msg_err "CTID muss zwischen 100 und 999999999 liegen."
    return 1
  }
  if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
    msg_err "ID $id ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
select_storage() {
  if [[ -n "$STORAGE" ]]; then
    pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' \
      | grep -qx "$STORAGE" || {
        msg_err "Storage '$STORAGE' existiert nicht oder unterstützt kein rootdir."
        exit 1
      }
    msg_warn "Storage '${STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
    return
  fi

  # pvesm status: Name Type Status Total Used Available %. PVE 9 druckt KiB
  # (Header enthält "KiB"), ältere Versionen Bytes – der Header verrät die Einheit.
  local -a rows=()
  mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4
      avail = $(NF-1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }')

  local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
  local row name type total_gb avail_gb reserve_gb fits
  for row in "${rows[@]}"; do
    read -r name type total_gb avail_gb <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
        reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$DISK" -v r="$reserve_gb" \
          'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        ((fits)) && [[ -z "$thin_pick" ]] && { thin_pick="$name"; thin_pick_avail="$avail_gb"; }
        ;;
      dir|lvm)
        # Andere Storages brauchen mindestens die Disk-Größe frei.
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        ((fits)) && [[ -z "$other_pick" ]] && { other_pick="$name"; other_pick_avail="$avail_gb"; }
        ;;
    esac
  done

  if [[ -n "$thin_pick" ]]; then
    STORAGE="$thin_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    STORAGE="$other_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (${other_pick_avail} GB frei)"
    msg_info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${STORAGE}."
  else
    msg_err "Kein Storage hat genug freien Platz für ${DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    msg_info "pvesm status prüfen, aufräumen, kleineres Disk wählen oder STORAGE explizit setzen."
    exit 1
  fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
  CURRENT_STAGE="Template"
  local tpl="" local_volid=""
  local pattern="^${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard_"

  # Bereits heruntergeladenes Template bevorzugen (kein Netz nötig).
  local_volid=$(pveam list local 2>/dev/null | awk '{print $1}' \
    | grep -E "local:vztmpl/${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard_[^ ]+" | sort -V | tail -n1 || true)

  if [[ -z "$local_volid" ]]; then
    msg_info "Aktualisiere Template-Liste (pveam update)"
    pveam update >/dev/null || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Liste."

    tpl=$(pveam available --section system 2>/dev/null \
      | awk -v p="$pattern" '$2 ~ p {print $2}' \
      | sort -V | tail -n1 || true)
    [[ -n "$tpl" ]] || {
      msg_err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard verfügbar."
      exit 1
    }

    msg_info "Lade Template ${tpl}"
    pveam download local "$tpl" >/dev/null 2>&1 || true

    local_volid=$(pveam list local 2>/dev/null | awk '{print $1}' \
      | grep -F "$tpl" | head -n1 || true)
  fi

  TEMPLATE_VOLID="$local_volid"
  [[ -n "$TEMPLATE_VOLID" ]] || {
    msg_err "Template ${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard wurde nicht in 'local' gefunden."
    exit 1
  }
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP}"
    [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$APP_SLUG"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$RAM"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --description "${APP_NAME} – ${REPO_URL}"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, ${STORAGE}"
  pct create "${args[@]}"
  msg_ok "Container ${CTID} erstellt und gestartet"
}

wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for ((i = 1; i <= 60; i++)); do
    pct status "$CTID" 2>/dev/null | grep -q running && break
    sleep 1
  done
  pct status "$CTID" 2>/dev/null | grep -q running || {
    msg_err "Container ${CTID} läuft nach 60 s nicht."
    exit 1
  }

  for ((i = 1; i <= 90; i++)); do
    CT_IP=$(pct exec "$CTID" -- ip -4 -o addr show dev eth0 2>/dev/null \
      | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  [[ -n "$CT_IP" ]] || {
    msg_err "Container ${CTID} hat keine IPv4-Adresse erhalten."
    pct exec "$CTID" -- ip addr || true
    exit 1
  }
  msg_ok "Container-IP: ${CT_IP}"
}

# ── App-Installation ────────────────────────────────────────────────────────
install_app() {
  CURRENT_STAGE="App-Installation"

  msg_info "Installiere Basis-Abhängigkeiten im Container (Python, git, curl, venv)"
  pct exec "$CTID" -- bash -c '
    set -Eeuo pipefail
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends \
      ca-certificates curl git python3 python3-venv python3-pip openssl tzdata iproute2
  '

  CURRENT_STAGE="App-Quellcode"
  msg_info "Klone ${REPO_URL} (${REPO_BRANCH}) nach ${INSTALL_DIR}"
  pct exec "$CTID" -- git clone --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$INSTALL_DIR"

  CURRENT_STAGE="Python-venv + Abhängigkeiten"
  msg_info "Erstelle venv und installiere requirements.txt"
  pct exec "$CTID" -- python3 -m venv "${INSTALL_DIR}/.venv"
  pct exec "$CTID" -- "${INSTALL_DIR}/.venv/bin/pip" install \
    --no-cache-dir --disable-pip-version-check -q \
    -r "${INSTALL_DIR}/proxmox-deployer/requirements.txt"

  CURRENT_STAGE="Dienstbenutzer + Datenverzeichnis"
  msg_info "Lege Dienstbenutzer '${SERVICE_USER}' und ${DATA_DIR} an"
  pct exec "$CTID" -- useradd --system --home-dir "$INSTALL_DIR" \
    --shell /usr/sbin/nologin "$SERVICE_USER" 2>/dev/null || true
  pct exec "$CTID" -- install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 0750 "$DATA_DIR"

  # .env nur beim ersten Install anlegen; --update behält Secrets/DB-Konfiguration.
  if ! pct exec "$CTID" -- test -f "${INSTALL_DIR}/.env"; then
    local secret tmp_env
    secret=$(openssl rand -hex 32 2>/dev/null || date +%s%N | sha256sum | cut -c1-64)
    tmp_env=$(mktemp)
    chmod 600 "$tmp_env"
    cat >"$tmp_env" <<EOF
SECRET_KEY=${secret}
DATABASE_URL=sqlite:///${DATA_DIR}/deployer.db
FLASK_ENV=production
PYTHONUNBUFFERED=1
EOF
    pct push "$CTID" "$tmp_env" "${INSTALL_DIR}/.env" --perms 600
    rm -f "$tmp_env"
    pct exec "$CTID" -- chown "${SERVICE_USER}:${SERVICE_USER}" "${INSTALL_DIR}/.env"
    pct exec "$CTID" -- chmod 0600 "${INSTALL_DIR}/.env"
    msg_ok ".env erzeugt (SECRET_KEY zufällig, DATABASE_URL=${DATA_DIR}/deployer.db, Rechte 600)"
  else
    msg_info ".env existiert bereits – bleibt unverändert."
  fi

  pct exec "$CTID" -- timedatectl set-timezone Europe/Berlin || true

  CURRENT_STAGE="systemd-Service"
  msg_info "Installiere systemd-Unit ${SERVICE_NAME}.service"
  pct exec "$CTID" -- install -m 0644 "${INSTALL_DIR}/deploy/gameservers.service" \
    "/etc/systemd/system/${SERVICE_NAME}.service"
  pct exec "$CTID" -- systemctl daemon-reload
  pct exec "$CTID" -- systemctl enable "$SERVICE_NAME"
  pct exec "$CTID" -- systemctl restart "$SERVICE_NAME"
  msg_ok "Service ${SERVICE_NAME} aktiviert und gestartet"
}

verify() {
  CURRENT_STAGE="Verifikation"
  local ok=1 i svc_state=""

  for ((i = 1; i <= 20; i++)); do
    svc_state=$(pct exec "$CTID" -- systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)
    [[ "$svc_state" == "active" ]] && break
    sleep 1
  done
  if [[ "$svc_state" == "active" ]]; then
    msg_ok "Service ${SERVICE_NAME} ist aktiv"
  else
    msg_err "Service ${SERVICE_NAME} ist NICHT aktiv (Status: ${svc_state:-unbekannt})"
    ok=0
  fi

  local health_ok=0
  for ((i = 1; i <= 20; i++)); do
    if curl -fsS --max-time 10 "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}" >/dev/null 2>&1; then
      health_ok=1
      break
    fi
    sleep 1
  done
  if ((health_ok)); then
    msg_ok "Web-UI antwortet unter http://${CT_IP}:${APP_PORT}${HEALTH_PATH}"
  else
    msg_err "Web-UI antwortet nicht auf Port ${APP_PORT}${HEALTH_PATH}"
    ok=0
  fi

  if ((!ok)); then
    msg_info "---- Diagnose ----"
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
    pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 100 --no-pager || true
    msg_err "Installation unvollständig – siehe Ausgabe oben."
    exit 1
  fi
}

summary() {
  local storage_info="${STORAGE:-}"
  if [[ -z "$storage_info" ]]; then
    storage_info=$(pct config "$CTID" 2>/dev/null \
      | awk -F': ' '/^rootfs/ {split($2, a, ":"); print a[1]; exit}' || true)
  fi
  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '  URL       : %shttp://%s:%s/%s\n' "$GN" "$CT_IP" "$APP_PORT" "$CL"
  printf '  Health    : http://%s:%s%s\n' "$CT_IP" "$APP_PORT" "$HEALTH_PATH"
  printf '  Hostname  : %s\n' "$APP_SLUG"
  printf '  CTID      : %s\n' "$CTID"
  printf '  Ressourcen: %s vCPU, %s MB RAM, %s GB Disk' "$CPU" "$RAM" "$DISK"
  [[ -n "$storage_info" ]] && printf ' (%s)' "$storage_info"
  printf '\n'
  if [[ -n "$CT_PASSWORD" ]]; then
    printf '  Root-PW   : %s (wird im Klartext angezeigt – danach ändern!)\n' "$CT_PASSWORD"
  fi
  printf '  Update    : bash -c "$(wget --no-cache -qLO - %s)" -- --update\n' "$SELF_URL"
  printf '  Konsole   : pct enter %s\n' "$CTID"
  printf '  Hinweis   : Web-UI hat keinen Login – nur im vertrauenswürdigen LAN betreiben.\n'
  printf '  Nächster Schritt: Settings → Add Connection → Proxmox-Host (z. B. %s, Port 8006)\n' "${PVE_HOST_HINT:-<Proxmox-IP>}"
  printf '\n'
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
  CURRENT_STAGE="Update"
  pct status "$CTID" &>/dev/null || {
    msg_err "Container ${CTID} existiert nicht."
    exit 1
  }
  pct status "$CTID" | grep -q running || pct start "$CTID"
  wait_for_container

  CURRENT_STAGE="Update: Code + Abhängigkeiten"
  msg_info "Aktualisiere ${APP_NAME} aus ${REPO_URL} (${REPO_BRANCH}) – .env und ${DATA_DIR} bleiben erhalten."
  pct exec "$CTID" -- bash -c "
    set -Eeuo pipefail
    cd '${INSTALL_DIR}'
    git fetch --depth 1 origin '${REPO_BRANCH}'
    git reset --hard 'origin/${REPO_BRANCH}'
    '${INSTALL_DIR}/.venv/bin/pip' install --no-cache-dir --disable-pip-version-check -q -r '${INSTALL_DIR}/proxmox-deployer/requirements.txt'
    install -m 0644 '${INSTALL_DIR}/deploy/gameservers.service' '/etc/systemd/system/${SERVICE_NAME}.service'
    systemctl daemon-reload
    systemctl enable '${SERVICE_NAME}'
    systemctl restart '${SERVICE_NAME}'
  "
  verify
  msg_ok "Update abgeschlossen."
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  require_root

  if [[ "$ACTION" == "update" ]]; then
    if [[ -z "$CTID" ]]; then
      CTID=$(find_existing_ct || true)
      if [[ -z "$CTID" ]]; then
        msg_err "Kein Container mit Hostname '${APP_SLUG}' gefunden. Bitte --id <CTID> angeben."
        exit 1
      fi
      msg_info "Vorhandenen Container erkannt: CTID ${CTID} (Hostname ${APP_SLUG})"
    fi
    [[ "$CTID" =~ ^[0-9]+$ ]] || { msg_err "CTID muss numerisch sein."; exit 1; }
    update_script
    summary
    exit 0
  fi

  if [[ -z "$CTID" ]]; then
    CTID=$(next_free_id)
  fi

  # Idempotenz: nur einen eigenen Container (Hostname = App-Slug) aktualisieren –
  # niemals fremde CTs/VMs anfassen, auch wenn deren ID explizit übergeben wurde.
  if pct status "$CTID" &>/dev/null; then
    local existing_host
    existing_host=$(ct_hostname "$CTID")
    if [[ "$existing_host" != "$APP_SLUG" ]]; then
      msg_err "ID ${CTID} ist bereits belegt (Hostname: ${existing_host:-unbekannt}). Bitte andere ID wählen."
      exit 1
    fi
    msg_warn "Container ${CTID} (${APP_SLUG}) existiert bereits."
    if ask_yes_no "Update von ${APP_NAME} in ${CTID} durchführen?" y; then
      update_script
      summary
      exit 0
    fi
    msg_info "Kein Update gewünscht – beende."
    exit 0
  fi

  # Interaktive Abfragen (Defaults in Klammern).
  if ((!NON_INTERACTIVE)); then
    local input
    ask "Container-ID" "$CTID" input
    while ! validate_ctid "$input"; do
      ask "Container-ID" "$CTID" input
    done
    CTID="$input"

    ask "CPU-Kerne" "$CPU" CPU
    ask "RAM in MB" "$RAM" RAM
    ask "Disk in GB" "$DISK" DISK

    if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
      UNPRIV=1
    else
      UNPRIV=0
      msg_warn "Privileged Container: mehr Rechte im Host-Kernel. Nur wenn die App es zwingend braucht."
    fi

    ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
    if [[ -n "$STATIC_IP" ]]; then
      ask "Gateway" "$GATEWAY" GATEWAY
    fi
    ask "Root-Passwort für den Container (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
  fi

  if [[ -z "$CT_PASSWORD" ]]; then
    CT_PASSWORD=$(openssl rand -hex 8 2>/dev/null || date +%s | sha256sum | cut -c1-16)
  fi

  validate_ctid "$CTID" || exit 1
  select_storage
  select_template
  create_container
  wait_for_container
  install_app
  verify
  summary
}

main "$@"
