#!/usr/bin/env bash
set -Eeuo pipefail
APP_VERSION="0.5.2"
DEFAULT_CTID="1030"
DEFAULT_HOSTNAME="onedance"
LOG_FILE="/var/log/onedance-lxc-installer.log"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec > >(tee -a "$LOG_FILE") 2>&1
fail(){ echo "ERRORE: $*" >&2; exit 1; }
need(){ command -v "$1" >/dev/null 2>&1 || fail "Comando mancante: $1"; }
[[ $EUID -eq 0 ]] || fail "Eseguire come root da shell PVE."
for c in pct pveam pvesm awk grep openssl curl; do need "$c"; done
[[ -x "$SCRIPT_DIR/server/onedance-server" ]] || fail "Binario server mancante o non eseguibile."
echo "=== One Dance Server $APP_VERSION - Proxmox LXC ==="
echo "Crea un nuovo container e non modifica CT esistenti."
read -r -p "ID nuovo container [$DEFAULT_CTID]: " CTID; CTID=${CTID:-$DEFAULT_CTID}
[[ "$CTID" =~ ^[0-9]{1,6}$ ]] || fail "CTID non valido."
[[ ! -e "/etc/pve/lxc/$CTID.conf" ]] || fail "CTID già utilizzato."
read -r -p "Hostname [$DEFAULT_HOSTNAME]: " HOSTNAME; HOSTNAME=${HOSTNAME:-$DEFAULT_HOSTNAME}
[[ "$HOSTNAME" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || fail "Hostname non valido."
mapfile -t ACTIVE_STORES < <(pvesm status | awk 'NR>1 && $3=="active" {print $1}')
if [ "${#ACTIVE_STORES[@]}" -eq 0 ]; then
  echo "Output pvesm status:"
  pvesm status || true
  fail "Nessuno storage Proxmox attivo."
fi
ROOT_STORES=()
TPL_STORES=()
for store in "${ACTIVE_STORES[@]}"; do
  CONTENTS="$(awk -v wanted="$store" '
    /^[^[:space:]]/ {
      inside=($2==wanted)
      next
    }
    inside && $1=="content" { print $2 }
  ' /etc/pve/storage.cfg)"
  case ",${CONTENTS//[[:space:]]/}," in
    *",rootdir,"*) ROOT_STORES+=("$store");;
  esac
  case ",${CONTENTS//[[:space:]]/}," in
    *",vztmpl,"*) TPL_STORES+=("$store");;
  esac
done
if [ "${#ROOT_STORES[@]}" -eq 0 ]; then
  echo "Storage attivi rilevati: ${ACTIVE_STORES[*]}"
  echo "Contenuti configurati in /etc/pve/storage.cfg:"
  cat /etc/pve/storage.cfg
  fail "Nessuno storage attivo abilita rootdir. Abilitare 'Container' nel contenuto dello storage."
fi
echo "Storage rootdir: ${ROOT_STORES[*]}"
read -r -p "Storage disco [${ROOT_STORES[0]}]: " ROOT_STORE; ROOT_STORE=${ROOT_STORE:-${ROOT_STORES[0]}}
printf '%s\n' "${ROOT_STORES[@]}" | grep -Fxq "$ROOT_STORE" || fail "Storage disco non valido."
if [ "${#TPL_STORES[@]}" -eq 0 ]; then
  echo "Storage attivi: ${ACTIVE_STORES[*]}"
  cat /etc/pve/storage.cfg
  fail "Nessuno storage attivo abilita il contenuto vztmpl. Abilitare 'VZDump backup file'/'Container template' sullo storage directory."
fi
echo "Storage template: ${TPL_STORES[*]}"
read -r -p "Storage template [${TPL_STORES[0]}]: " TPL_STORE; TPL_STORE=${TPL_STORE:-${TPL_STORES[0]}}
printf '%s\n' "${TPL_STORES[@]}" | grep -Fxq "$TPL_STORE" || fail "Storage template non valido."
mapfile -t BRIDGES < <(find /sys/class/net -maxdepth 1 -type l -printf '%f\n' | grep -E '^vmbr[0-9]+$' || true)
BRIDGE_DEFAULT=${BRIDGES[0]:-vmbr0}
read -r -p "Bridge rete [$BRIDGE_DEFAULT]: " BRIDGE; BRIDGE=${BRIDGE:-$BRIDGE_DEFAULT}
[[ -d "/sys/class/net/$BRIDGE" ]] || fail "Bridge $BRIDGE non trovato."
read -r -p "Rete DHCP o static [dhcp]: " IP_MODE; IP_MODE=${IP_MODE:-dhcp}
if [[ "$IP_MODE" == dhcp ]]; then NET0="name=eth0,bridge=$BRIDGE,ip=dhcp"
elif [[ "$IP_MODE" == static ]]; then
  read -r -p "IPv4 con prefisso (es. 192.168.1.80/24): " IP_CIDR
  read -r -p "Gateway IPv4: " GATEWAY
  [[ "$IP_CIDR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || fail "CIDR non valido."
  [[ "$GATEWAY" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail "Gateway non valido."
  NET0="name=eth0,bridge=$BRIDGE,ip=$IP_CIDR,gw=$GATEWAY"
else fail "Scegliere dhcp o static."; fi
read -r -p "CPU [1]: " CORES; CORES=${CORES:-1}
read -r -p "RAM MB [512]: " MEMORY; MEMORY=${MEMORY:-512}
read -r -p "Swap MB [512]: " SWAP; SWAP=${SWAP:-512}
read -r -p "Disco GB [8]: " DISK; DISK=${DISK:-8}
for n in "$CORES" "$MEMORY" "$SWAP" "$DISK"; do [[ "$n" =~ ^[0-9]+$ ]] || fail "Risorse devono essere numeri interi."; done
(( CORES >= 1 && MEMORY >= 384 && DISK >= 4 )) || fail "Minimi: 1 CPU, 384 MB RAM, 4 GB disco."
TEMPLATE="$(pveam available --section system | awk '$2 ~ /^debian-12-standard_12\./{print $2}' | sort -V | tail -n1)"
[[ -n "$TEMPLATE" ]] || fail "Template Debian 12 non trovato: eseguire pveam update."
PUBLIC_URL="https://onedance.duckdns.org"
read -r -p "URL pubblico OAuth [$PUBLIC_URL]: " PUBLIC_URL; PUBLIC_URL=${PUBLIC_URL:-https://onedance.duckdns.org}; PUBLIC_URL=${PUBLIC_URL%/}
[[ "$PUBLIC_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || fail "URL HTTPS non valido."
echo
echo "CTID $CTID | $HOSTNAME | $TEMPLATE | $ROOT_STORE | $NET0"
echo "$CORES CPU | $MEMORY MB RAM | $DISK GB | OAuth $PUBLIC_URL"
read -r -p "Confermi la creazione del NUOVO container? [s/N]: " OK
[[ "$OK" =~ ^[sS]([iI])?$ ]] || { echo "Annullato."; exit 0; }
if ! pveam list "$TPL_STORE" | grep -Fq "$TEMPLATE"; then pveam download "$TPL_STORE" "$TEMPLATE"; fi
trap 'rc=$?; if ((rc)); then echo "Installazione fallita. CT non rimosso automaticamente. Log: $LOG_FILE"; fi; exit $rc' ERR
pct create "$CTID" "$TPL_STORE:vztmpl/$TEMPLATE" --hostname "$HOSTNAME" --ostype debian --arch amd64 --cores "$CORES" --memory "$MEMORY" --swap "$SWAP" --rootfs "$ROOT_STORE:$DISK" --net0 "$NET0" --unprivileged 1 --onboot 1 --start 1
READY=0
for i in {1..45}; do if pct exec "$CTID" -- true >/dev/null 2>&1; then READY=1; break; fi; sleep 2; done
(( READY == 1 )) || fail "LXC non avviato."
STAGE="/tmp/onedance-stage-$CTID"; mkdir -p "$STAGE"
cp "$SCRIPT_DIR/server/onedance-server" "$STAGE/"
pct exec "$CTID" -- bash -lc 'export DEBIAN_FRONTEND=noninteractive; apt-get update; apt-get install -y --no-install-recommends ca-certificates curl libsqlite3-0 libssl3 libffi8; apt-get clean; rm -rf /var/lib/apt/lists/*'
pct push "$CTID" "$STAGE/onedance-server" /tmp/onedance-server
pct exec "$CTID" -- bash -lc '
set -Eeuo pipefail
getent group onedance >/dev/null || groupadd --system onedance
id onedance >/dev/null 2>&1 || useradd --system --gid onedance --home-dir /opt/onedance --shell /usr/sbin/nologin onedance
install -d -o root -g onedance -m 0750 /opt/onedance/server
install -d -o onedance -g onedance -m 0750 /var/lib/onedance
install -d -o root -g onedance -m 0750 /etc/onedance
install -o root -g onedance -m 0755 /tmp/onedance-server /opt/onedance/server/onedance-server
rm -f /tmp/onedance-server
'
ADMIN_KEY="$(openssl rand -hex 32)"; SIGNING_SECRET="$(openssl rand -hex 48)"
ENV_TMP="$(mktemp)"; chmod 0600 "$ENV_TMP"
cat > "$ENV_TMP" <<ENV
ONEDANCE_HOST=0.0.0.0
ONEDANCE_PORT=8765
ONEDANCE_PUBLIC_URL=$PUBLIC_URL
ONEDANCE_DB=/var/lib/onedance/onedance.sqlite3
ONEDANCE_ADMIN_KEY=$ADMIN_KEY
ONEDANCE_SIGNING_SECRET=$SIGNING_SECRET
ENV
pct push "$CTID" "$ENV_TMP" /tmp/onedance-server.env; rm -f "$ENV_TMP"
pct exec "$CTID" -- bash -lc 'install -o root -g onedance -m 0640 /tmp/onedance-server.env /etc/onedance/server.env; rm -f /tmp/onedance-server.env'
pct exec "$CTID" -- bash -lc "cat > /etc/systemd/system/onedance.service <<'UNIT'
[Unit]
Description=One Dance Central Server
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
User=onedance
Group=onedance
WorkingDirectory=/opt/onedance/server
EnvironmentFile=/etc/onedance/server.env
ExecStart=/opt/onedance/server/onedance-server
Restart=always
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/onedance
UMask=0027
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now onedance.service"
for utility in onedance-backup onedance-update onedance-restore; do pct push "$CTID" "$SCRIPT_DIR/scripts/$utility" "/usr/local/sbin/$utility"; done
pct exec "$CTID" -- chmod 0750 /usr/local/sbin/onedance-backup /usr/local/sbin/onedance-update /usr/local/sbin/onedance-restore
HEALTH=""
for i in {1..30}; do HEALTH="$(pct exec "$CTID" -- curl -fsS http://127.0.0.1:8765/health 2>/dev/null || true)"; [[ "$HEALTH" == *'"version":"0.5.2"'* ]] && break; sleep 2; done
if [[ "$HEALTH" != *'"version":"0.5.2"'* ]]; then pct exec "$CTID" -- systemctl --no-pager --full status onedance.service || true; fail "Health check fallito. Log: pct exec $CTID -- journalctl -u onedance -n 100 --no-pager"; fi
IP_INFO="$(pct exec "$CTID" -- hostname -I | awk '{print $1}')"
echo
echo "INSTALLAZIONE COMPLETATA: $HEALTH"
echo "Container: $CTID ($HOSTNAME) - IP: $IP_INFO - porta TCP 8765"
echo "Admin Key (conservare): $ADMIN_KEY"
echo "Health: http://$IP_INFO:8765/health"
echo "Backup: pct exec $CTID -- onedance-backup"
echo "Log installer: $LOG_FILE"
echo "Configurare reverse proxy HTTPS/WebSocket verso $IP_INFO:8765."
