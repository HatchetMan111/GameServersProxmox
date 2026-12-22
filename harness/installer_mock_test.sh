#!/usr/bin/env bash
# =============================================================================
#  Mock-Harness für install/gameservers.sh
#
#  Testet den kompletten nicht-interaktiven Ablauf (Install, Update,
#  Fremd-CT-Schutz) gegen gefakte pct/pvesm/pveam/pvesh/curl-Befehle – ohne
#  Berührung eines echten Proxmox-Hosts. pvesm-/pveam-Fixtures entsprechen
#  dem Stand von ProxSmartHome (PVE 9.1.1): local-lvm (lvmthin) fällt wegen
#  der 25-%-Reserve durch, local (dir) wird gewählt.
#
#  Aufruf (braucht einen User-Namespace für den Root-Check):
#      unshare -Ur bash harness/installer_mock_test.sh
# =============================================================================
set -Eeuo pipefail
export LC_ALL=C

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$ROOT/install/gameservers.sh"

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  echo "Bitte als root bzw. via 'unshare -Ur bash harness/installer_mock_test.sh' starten." >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/state" "$TMP/fixtures"

# ── Fixtures ────────────────────────────────────────────────────────────────
cat >"$TMP/fixtures/pvesm.status" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        53037444        14429972   74.57%
local-lvm     lvmthin     active       165195776       142415278        22780497   86.21%
EOF

cat >"$TMP/fixtures/pveam.list" <<'EOF'
NAME                                                         SIZE
local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst        118.00MB
local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst         123.93MB
EOF

cat >"$TMP/fixtures/pveam.available" <<'EOF'
SYSTEM
debian-12-standard_12.12-1_amd64.tar.zst             Debian 12 (Bookworm) standard
debian-13-standard_13.6-1_amd64.tar.zst              Debian 13 (Trixie) standard
EOF

# ── Mocks ───────────────────────────────────────────────────────────────────
cat >"$TMP/bin/pvesh" <<'EOF'
#!/usr/bin/env bash
printf '"150"\n'
EOF

cat >"$TMP/bin/pvesm" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "status" ]]; then cat "$MOCK_FIXTURES/pvesm.status"; fi
EOF

cat >"$TMP/bin/pveam" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list)        cat "$MOCK_FIXTURES/pveam.list" ;;
  available)   cat "$MOCK_FIXTURES/pveam.available" ;;
  update|download) : ;;
  *) exit 0 ;;
esac
EOF

cat >"$TMP/bin/curl" <<'EOF'
#!/usr/bin/env bash
url=""
for a in "$@"; do [[ "$a" == http* ]] && url="$a"; done
printf '%s\n' "$url" >> "$MOCK_STATE/curl.log"
if [[ "$url" == */health ]]; then
  printf '{"status":"ok","service":"silverware-game-servers"}\n'
  exit 0
fi
echo "unexpected curl: $url" >&2
exit 22
EOF

cat >"$TMP/bin/pct" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
state=${MOCK_STATE:?}
cmd=${1:-}; shift || true
log() { printf 'pct %s\n' "$*" >> "$state/calls.log"; }

conf_host() { awk -F': ' '/^hostname:/ {print $2; exit}' "$state/config"; }

case "$cmd" in
  status)
    log "status $*"
    if [[ -f "$state/ct" && "$(cat "$state/ct")" == "${1:-}" ]]; then
      echo "status: running"; exit 0
    fi
    exit 1
    ;;
  config)
    log "config $*"
    [[ -f "$state/ct" && "$(cat "$state/ct")" == "${1:-}" ]] || exit 1
    cat "$state/config"
    ;;
  list)
    echo "VMID       Status     Lock         Name"
    if [[ -f "$state/ct" ]]; then
      printf '%-10s %-10s %-12s %s\n' "$(cat "$state/ct")" running "" "$(conf_host)"
    fi
    ;;
  create)
    log "create $*"
    printf '%s\n' "$@" > "$state/create_args"
    printf '150\n' > "$state/ct"
    hostname=""; rootfs=""
    prev=""
    for a in "$@"; do
      case "$prev" in --hostname) hostname=$a ;; --rootfs) rootfs=$a ;; esac
      prev=$a
    done
    {
      printf 'hostname: %s\n' "$hostname"
      printf 'unprivileged: %s\n' "$(grep -A1 -- '^-unprivileged$' "$state/create_args" | tail -n1 || echo '?')"
      printf 'onboot: %s\n' "$(grep -A1 -- '^-onboot$' "$state/create_args" | tail -n1 || echo '?')"
      printf 'features: nesting=1,keyctl=1\n'
      printf 'rootfs: %s:subvol-150-disk-0,size=4G\n' "${rootfs%%:*}"
      printf 'net0: name=eth0,bridge=vmbr0,ip=dhcp,type=veth\n'
    } > "$state/config"
    ;;
  exec)
    id=${1:-}; shift || true
    [[ "${1:-}" == "--" ]] && shift
    log "exec $id -- $*"
    case "$*" in
      *"systemctl is-active gameservers"*)
        if [[ -f "$state/service_active" ]]; then echo active; exit 0; else echo inactive; exit 3; fi ;;
      *"systemctl restart gameservers"*) touch "$state/service_active"; exit 0 ;;
      *"systemctl enable gameservers"*) exit 0 ;;
      *"ip -4 -o addr show dev eth0"*)
        echo "2: eth0    inet 10.120.1.99/24 brd 10.120.1.255 scope global eth0"; exit 0 ;;
      "test -f /opt/gameservers/.env")
        [[ -f "$state/env" ]] && exit 0 || exit 1 ;;
      *) exit 0 ;;
    esac
    ;;
  push)
    log "push $*"
    printf '%s\n' "$@" > "$state/push_args"
    cp "$2" "$state/env"
    ;;
  start|stop|reboot)
    log "$cmd $*"
    ;;
  *)
    log "$cmd $*"
    ;;
esac
EOF

chmod +x "$TMP/bin/"*

run_installer() {
  PATH="$TMP/bin:$PATH" MOCK_STATE="$TMP/state" MOCK_FIXTURES="$TMP/fixtures" \
    bash "$SCRIPT" "$@"
}

fail() { echo "FAIL: $*" >&2; exit 1; }

# ── 1. Frischer nicht-interaktiver Install ──────────────────────────────────
echo "== 1. Install (--non-interactive) =="
run_installer --non-interactive >"$TMP/install.log" 2>&1 || {
  cat "$TMP/install.log" >&2
  fail "Install-Exit ungleich 0"
}
grep -q 'Storage automatisch gewählt: local' "$TMP/install.log" \
  || fail "Storage-Auswahl war nicht 'local' (Thin-Pool-Reserve ignoriert?)"
grep -q 'Erstelle Container 150' "$TMP/install.log" || fail "nextid 150 nicht verwendet"
grep -q 'Update    :' "$TMP/install.log" || fail "Update-Hinweis fehlt in Zusammenfassung"
grep -q 'Hinweis   : Web-UI hat keinen Login' "$TMP/install.log" || fail "Sicherheitshinweis fehlt"

for needle in '150' 'local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst' \
  '--hostname' 'gameservers' '--cores' '1' '--memory' '1024' \
  '--rootfs' 'local:4' '--unprivileged' '1' '--features' 'nesting=1,keyctl=1' \
  '--onboot' '1' '--start' '1'; do
  grep -qxF -- "$needle" "$TMP/state/create_args" || fail "pct create: Argument '$needle' fehlt"
done

# .env: SECRET_KEY zufällig (64 Hex), DB im Datenverzeichnis, Rechte 600
grep -qE '^SECRET_KEY=[0-9a-f]{64}$' "$TMP/state/env" || fail ".env: SECRET_KEY fehlt/zu kurz"
grep -qxF 'DATABASE_URL=sqlite:////var/lib/gameservers/deployer.db' "$TMP/state/env" || fail ".env: DATABASE_URL falsch"
grep -q -- '--perms' "$TMP/state/push_args" || fail "pct push ohne --perms"
grep -q -- '600' "$TMP/state/push_args" || fail "pct push nicht mit 600"
grep -qxF 'http://10.120.1.99:5555/health' "$TMP/state/curl.log" || fail "Health-Check nicht ausgeführt"
[[ -f "$TMP/state/service_active" ]] || fail "Service wurde nicht gestartet"
grep -q 'Getestet\|erfolgreich installiert' "$TMP/install.log" || fail "Erfolgsmeldung fehlt"
echo "PASS: Install, Storage=local, Template, pct-create-Argumente, .env, Health"

# ── 2. Update über --non-interactive --update ───────────────────────────────
echo "== 2. Update (--non-interactive --update) =="
secret_before=$(grep '^SECRET_KEY=' "$TMP/state/env")
: >"$TMP/state/calls.log"
run_installer --non-interactive --update >"$TMP/update.log" 2>&1 || {
  cat "$TMP/update.log" >&2
  fail "Update-Exit ungleich 0"
}
grep -q 'Vorhandenen Container erkannt: CTID 150' "$TMP/update.log" || fail "CT nicht über Hostname gefunden"
grep -q 'Update abgeschlossen' "$TMP/update.log" || fail "Update-Erfolgsmeldung fehlt"
grep -q 'git fetch --depth 1 origin' "$TMP/state/calls.log" || fail "git fetch nicht ausgeführt"
grep -q 'git reset --hard' "$TMP/state/calls.log" || fail "git reset nicht ausgeführt"
! grep -q '^pct push' "$TMP/state/calls.log" || fail "Update hat .env überschrieben"
! grep -q '^pct create' "$TMP/state/calls.log" || fail "Update hat neuen CT erstellt"
[[ "$(grep '^SECRET_KEY=' "$TMP/state/env")" == "$secret_before" ]] || fail "SECRET_KEY verändert"
grep -qxF 'http://10.120.1.99:5555/health' "$TMP/state/curl.log" || fail "Health-Check nach Update fehlt"
echo "PASS: Update erkennt CT per Hostname, .env unverändert, Dienst/Health grün"

# ── 3. Fremd-CT-Schutz ──────────────────────────────────────────────────────
echo "== 3. Fremd-CT-Schutz (--id 100 auf fremdem CT) =="
mkdir -p "$TMP/state2"
printf '100\n' >"$TMP/state2/ct"
printf 'hostname: other-app\nunprivileged: 1\nonboot: 0\n' >"$TMP/state2/config"
if PATH="$TMP/bin:$PATH" MOCK_STATE="$TMP/state2" MOCK_FIXTURES="$TMP/fixtures" \
  bash "$SCRIPT" --non-interactive --id 100 >"$TMP/foreign.log" 2>&1; then
  fail "Script lief gegen fremden CT durch"
fi
grep -q 'bereits belegt (Hostname: other-app)' "$TMP/foreign.log" || fail "Fremd-CT-Meldung fehlt"
if [[ -f "$TMP/state2/calls.log" ]] && grep -qE '^pct (create|exec|push|start|stop|reboot)' "$TMP/state2/calls.log"; then
  fail "Fremder CT wurde verändert"
fi
echo "PASS: Fremd-CT wird abgelehnt, bevor etwas verändert wird"

echo
echo "Alle Mock-Harness-Tests bestanden."
