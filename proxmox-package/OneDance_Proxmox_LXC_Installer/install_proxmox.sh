#!/usr/bin/env bash
set -Eeuo pipefail

APP_VERSION="0.6.1"
APP_HOSTNAME="onedance"
NPM_HOSTNAME="onedance-proxy"
LOG_FILE="/var/log/onedance-lxc-installer.log"
STATE_DIR="/etc/onedance-proxmox"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec > >(tee -a "$LOG_FILE") 2>&1

CURRENT_STEP="inizializzazione"
fail(){ echo; echo "ERRORE durante: $CURRENT_STEP" >&2; echo "Dettagli nel log: $LOG_FILE" >&2; exit 1; }
trap 'rc=$?; if (( rc != 0 )); then echo "[ERRORE] riga ${BASH_LINENO[0]:-?}, comando: ${BASH_COMMAND:-sconosciuto}, codice: $rc"; echo "I container creati NON vengono eliminati automaticamente."; echo "Puoi riprendere la procedura rieseguendo lo stesso installer dopo aver risolto il problema."; fi' EXIT
need(){ command -v "$1" >/dev/null 2>&1 || { echo "Comando mancante: $1"; fail; }; }
[[ $EUID -eq 0 ]] || { echo "Eseguire dalla shell del nodo Proxmox come root."; exit 1; }
for c in pct pveam pvesm awk grep openssl curl python3 apt-get; do need "$c"; done

say(){ printf '\n\033[1;36m%s\033[0m\n' "$*"; }
valid_domain(){ [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }

CURRENT_STEP="rilevamento infrastruttura"
say "ONE DANCE PROXMOX INSTALLER $APP_VERSION"
echo "Verifico prima i componenti già presenti: non installerò copie duplicate."
# Rilevamento basato sull'identità tecnica, non su hostname, nome visualizzato o CTID.
# Per i CT spenti ispeziona il filesystem senza modificarne intenzionalmente i contenuti.
CURRENT_STEP="riconoscimento tecnico installazioni esistenti"
NPM_CANDIDATES=()
APP_CANDIDATES=()
STOPPED_NPM=()
STOPPED_APP=()
UNKNOWN_CANDIDATES=()

detect_signatures_running(){
  local id="$1"
  pct exec "$id" -- sh -lc '
    set +e
    NPM=0; APP=0
    if command -v docker >/dev/null 2>&1; then
      docker ps -a --format "{{.Image}}" 2>/dev/null | grep -Eqi "^(jc21/)?nginx-proxy-manager([:@]|$)" && NPM=1
      docker image ls --format "{{.Repository}}" 2>/dev/null | grep -Eqi "^(jc21/)?nginx-proxy-manager$" && NPM=1
    fi
    if grep -RIlE "(jc21/)?nginx-proxy-manager" /opt /srv /etc 2>/dev/null | head -1 | grep -q .; then NPM=1; fi
    UNKNOWN=0
    if test -x /opt/onedance/server/onedance-server && test -s /etc/onedance/server.env; then
      APP=1
    elif grep -RIlE "ONEDANCE_(HOST|PORT|DB|ADMIN_KEY)|onedance-server" /etc/systemd/system /lib/systemd/system /usr/local/lib/systemd/system 2>/dev/null | head -1 | grep -q .; then
      UNKNOWN=1
    fi
    ((NPM)) && echo NPM
    ((APP)) && echo APP
    ((UNKNOWN)) && echo UNKNOWN
    ((NPM==0 && APP==0 && UNKNOWN==0)) && echo NONE
    return 0
  ' 2>/dev/null
}

detect_signatures_stopped(){
  local id="$1" root="/var/lib/lxc/$1/rootfs" mounted=0 result=""
  if ! grep -Fq " $root " /proc/mounts; then
    pct mount "$id" >/dev/null 2>&1 || { echo "UNKNOWN"; return 0; }
    mounted=1
  fi
  if [[ ! -d "$root" ]]; then
    ((mounted)) && pct unmount "$id" >/dev/null 2>&1 || true
    echo "UNKNOWN"; return 0
  fi
  local npm=0 app=0
  unknown=0
  if grep -RIlE '(jc21/)?nginx-proxy-manager' "$root/var/lib/docker/containers" "$root/opt" "$root/srv" 2>/dev/null | head -1 | grep -q .; then npm=1; fi
  if [[ -x "$root/opt/onedance/server/onedance-server" && -s "$root/etc/onedance/server.env" ]]; then
    app=1
  elif grep -RIlE 'ONEDANCE_(HOST|PORT|DB|ADMIN_KEY)|onedance-server' "$root/etc/systemd/system" "$root/lib/systemd/system" "$root/usr/local/lib/systemd/system" 2>/dev/null | head -1 | grep -q .; then
    unknown=1
  fi
  ((mounted)) && pct unmount "$id" >/dev/null 2>&1 || true
  ((npm)) && echo NPM
  ((app)) && echo APP
  ((unknown)) && echo UNKNOWN
  ((npm==0 && app==0 && unknown==0)) && echo NONE
  return 0
}

while read -r id status _; do
  [[ "$id" =~ ^[0-9]+$ ]] || continue
  signatures=""
  if [[ "$status" == "running" ]]; then
    if signatures="$(detect_signatures_running "$id")"; then :; else signatures="UNKNOWN"; fi
  else
    if signatures="$(detect_signatures_stopped "$id")"; then :; else signatures="UNKNOWN"; fi
  fi
  if grep -qx NPM <<<"$signatures"; then
    if [[ "$status" == "running" ]]; then NPM_CANDIDATES+=("$id"); else STOPPED_NPM+=("$id"); fi
  fi
  if grep -qx APP <<<"$signatures"; then
    if [[ "$status" == "running" ]]; then APP_CANDIDATES+=("$id"); else STOPPED_APP+=("$id"); fi
  fi
  if grep -qx UNKNOWN <<<"$signatures"; then UNKNOWN_CANDIDATES+=("$id"); fi
done < <(pct list | awk 'NR>1 {print $1, $2}')

if (("${#NPM_CANDIDATES[@]}" > 1 || "${#STOPPED_NPM[@]}" > 1)); then
  echo "Rilevate più installazioni NPM: attive [${NPM_CANDIDATES[*]:-nessuna}], spente [${STOPPED_NPM[*]:-nessuna}]. Interrompo per evitare una scelta ambigua."
  exit 1
fi
if (("${#APP_CANDIDATES[@]}" > 1 || "${#STOPPED_APP[@]}" > 1)); then
  echo "Rilevate più installazioni One Dance: attive [${APP_CANDIDATES[*]:-nessuna}], spente [${STOPPED_APP[*]:-nessuna}]. Interrompo per evitare una scelta ambigua."
  exit 1
fi
if (("${#STOPPED_NPM[@]}" > 0 || "${#STOPPED_APP[@]}" > 0)); then
  echo "Ho riconosciuto un componente installato ma spento: NPM CT [${STOPPED_NPM[*]:-nessuno}], One Dance CT [${STOPPED_APP[*]:-nessuno}]."
  echo "Non creo duplicati e non avvio/modifico automaticamente container esistenti. Avvia il componente esistente e riesegui l'installer."
  exit 1
fi
if (("${#UNKNOWN_CANDIDATES[@]}" > 0)); then
  echo "Non riesco a ispezionare in sicurezza questi container: ${UNKNOWN_CANDIDATES[*]}."
  echo "Per evitare duplicati, interrompo senza installare nulla. Verifica manualmente questi CT e riesegui."
  exit 1
fi
NPM_EXISTING="${NPM_CANDIDATES[0]:-}"
APP_EXISTING="${APP_CANDIDATES[0]:-}"

# Se entrambi i componenti esistono, l'installer non installa, aggiorna o riconfigura nulla.
if [[ -n "$APP_EXISTING" && -n "$NPM_EXISTING" ]]; then
  echo "One Dance già rilevato nel CT $APP_EXISTING."
  echo "Nginx Proxy Manager già rilevato nel CT $NPM_EXISTING."
  echo "Entrambi i componenti sono presenti: nessuna installazione o modifica eseguita."
  exit 0
fi
if [[ -z "$APP_EXISTING" && ! -x "$SCRIPT_DIR/server/onedance-server" ]]; then
  echo "Il componente One Dance manca, ma il pacchetto non contiene il server binario. Interrompo senza modificare i container."
  exit 1
fi

read -r -p "Dominio pubblico (es. musica.miodominio.it oppure onedance.duckdns.org): " DOMAIN
DOMAIN="${DOMAIN,,}"
valid_domain "$DOMAIN" || { echo "Dominio non valido."; exit 1; }
PUBLIC_URL="https://$DOMAIN"

mapfile -t ACTIVE_STORES < <(pvesm status | awk 'NR>1 && $3=="active" {print $1}')
ROOT_STORES=(); TPL_STORES=()
for store in "${ACTIVE_STORES[@]}"; do
  CONTENTS="$(awk -v wanted="$store" '/^[^[:space:]]/ {inside=($2==wanted); next} inside && $1=="content" {print $2}' /etc/pve/storage.cfg)"
  [[ ",$CONTENTS," == *",rootdir,"* ]] && ROOT_STORES+=("$store")
  [[ ",$CONTENTS," == *",vztmpl,"* ]] && TPL_STORES+=("$store")
done
(("${#ROOT_STORES[@]}")) || { echo "Nessuno storage attivo abilita rootdir."; exit 1; }
(("${#TPL_STORES[@]}")) || { echo "Nessuno storage attivo abilita vztmpl."; exit 1; }
mapfile -t BRIDGES < <(find /sys/class/net -maxdepth 1 -type l -printf '%f\n' | grep -E '^vmbr[0-9]+$' || true)
BRIDGE_DEFAULT="${BRIDGES[0]:-vmbr0}"
read -r -p "Storage LXC [${ROOT_STORES[0]}]: " ROOT_STORE; ROOT_STORE="${ROOT_STORE:-${ROOT_STORES[0]}}"
printf '%s\n' "${ROOT_STORES[@]}" | grep -Fxq "$ROOT_STORE" || { echo "Storage non valido."; exit 1; }
read -r -p "Storage template [${TPL_STORES[0]}]: " TPL_STORE; TPL_STORE="${TPL_STORE:-${TPL_STORES[0]}}"
printf '%s\n' "${TPL_STORES[@]}" | grep -Fxq "$TPL_STORE" || { echo "Storage template non valido."; exit 1; }
read -r -p "Bridge rete [$BRIDGE_DEFAULT]: " BRIDGE; BRIDGE="${BRIDGE:-$BRIDGE_DEFAULT}"
[[ -d "/sys/class/net/$BRIDGE" ]] || { echo "Bridge non trovato."; exit 1; }
TEMPLATE="$(pveam available --section system | awk '$2 ~ /^debian-12-standard_12\./{print $2}' | sort -V | tail -n1)"
[[ -n "$TEMPLATE" ]] || { echo "Template Debian 12 non trovato. Eseguire pveam update."; exit 1; }

if [[ -n "$APP_EXISTING" ]]; then
  CURRENT_PUBLIC="$(pct exec "$APP_EXISTING" -- sh -lc "sed -n 's/^ONEDANCE_PUBLIC_URL=//p' /etc/onedance/server.env" | head -n1)"
  if [[ -n "$CURRENT_PUBLIC" && "$CURRENT_PUBLIC" != "$PUBLIC_URL" ]]; then
    echo "Il server One Dance esistente usa già $CURRENT_PUBLIC. Per sicurezza non cambio dominio né OAuth in automatico."
    exit 1
  fi
fi

# Individua ID disponibili; quando servono due CT nuovi sceglie una coppia consecutiva.
CURRENT_STEP="assegnazione automatica CTID"
used(){ [[ -e "/etc/pve/lxc/$1.conf" || -e "/etc/pve/qemu-server/$1.conf" ]]; }
if [[ -n "$APP_EXISTING" ]]; then
  APP_CTID="$APP_EXISTING"
  if [[ -n "$NPM_EXISTING" ]]; then
    NPM_CTID="$NPM_EXISTING"
  else
    NPM_CTID=""
    for ((id=100; id<100000; id++)); do if ! used "$id"; then NPM_CTID="$id"; break; fi; done
    [[ -n "$NPM_CTID" ]] || { echo "Nessun CTID libero per NPM."; exit 1; }
  fi
  echo "Server One Dance già presente nel CT $APP_CTID: lo riutilizzo senza reinstallarlo."
  [[ -n "$NPM_EXISTING" ]] && echo "Nginx Proxy Manager esistente rilevato nel CT $NPM_EXISTING: verrà riutilizzato."
elif [[ -n "$NPM_EXISTING" ]]; then
  APP_CTID=""
  for ((id=100; id<100000; id++)); do if ! used "$id"; then APP_CTID="$id"; break; fi; done
  [[ -n "$APP_CTID" ]] || { echo "Nessun CTID libero."; exit 1; }
  NPM_CTID="$NPM_EXISTING"
  echo "Nginx Proxy Manager esistente rilevato nel CT $NPM_CTID: verrà riutilizzato."
else
  APP_CTID=""; NPM_CTID=""
  for ((id=100; id<99999; id++)); do
    if ! used "$id" && ! used "$((id+1))"; then APP_CTID="$id"; NPM_CTID="$((id+1))"; break; fi
  done
  [[ -n "$APP_CTID" ]] || { echo "Non trovo due CTID liberi consecutivi."; exit 1; }
  echo "Assegnazione automatica: One Dance CT $APP_CTID, Nginx Proxy Manager CT $NPM_CTID."
fi

APP_CPU=1; APP_RAM=1024; APP_DISK=8
NPM_CPU=1; NPM_RAM=1024; NPM_DISK=8
if [[ -z "$APP_EXISTING" ]]; then
  read -r -p "CPU One Dance [1]: " APP_CPU; APP_CPU="${APP_CPU:-1}"
  read -r -p "RAM One Dance MB [1024]: " APP_RAM; APP_RAM="${APP_RAM:-1024}"
  read -r -p "Disco One Dance GB [8]: " APP_DISK; APP_DISK="${APP_DISK:-8}"
  for n in "$APP_CPU" "$APP_RAM" "$APP_DISK"; do [[ "$n" =~ ^[0-9]+$ ]] || { echo "Le risorse One Dance devono essere numeri interi."; exit 1; }; done
  ((APP_CPU>=1 && APP_RAM>=512 && APP_DISK>=5)) || { echo "Minimi One Dance: 1 CPU, 512MB RAM, 5GB disco."; exit 1; }
fi
if [[ -z "$NPM_EXISTING" ]]; then
  read -r -p "CPU Nginx Proxy Manager [1]: " NPM_CPU; NPM_CPU="${NPM_CPU:-1}"
  read -r -p "RAM Nginx Proxy Manager MB [1024]: " NPM_RAM; NPM_RAM="${NPM_RAM:-1024}"
  read -r -p "Disco Nginx Proxy Manager GB [8]: " NPM_DISK; NPM_DISK="${NPM_DISK:-8}"
  for n in "$NPM_CPU" "$NPM_RAM" "$NPM_DISK"; do [[ "$n" =~ ^[0-9]+$ ]] || { echo "Le risorse NPM devono essere numeri interi."; exit 1; }; done
  ((NPM_CPU>=1 && NPM_RAM>=768 && NPM_DISK>=5)) || { echo "Minimi NPM: 1 CPU, 768MB RAM, 5GB disco."; exit 1; }
fi

say "Riepilogo"
echo "Dominio: $DOMAIN"
if [[ -n "$APP_EXISTING" ]]; then echo "One Dance: riutilizzo CT $APP_CTID (nessuna reinstallazione)"; else echo "One Dance: nuovo CT $APP_CTID (DHCP), $APP_CPU CPU, ${APP_RAM}MB, ${APP_DISK}GB"; fi
if [[ -n "$NPM_EXISTING" ]]; then echo "NPM: riutilizzo CT $NPM_CTID"; else echo "NPM: nuovo CT $NPM_CTID, $NPM_CPU CPU, ${NPM_RAM}MB, ${NPM_DISK}GB"; fi
read -r -p "Confermi? [s/N]: " CONFIRM
[[ "$CONFIRM" =~ ^[sS]([iI])?$ ]] || { echo "Annullato."; exit 0; }

CURRENT_STEP="download template Debian"
if ! pveam list "$TPL_STORE" | grep -Fq "$TEMPLATE"; then pveam download "$TPL_STORE" "$TEMPLATE"; fi

create_ct(){
  local id="$1" host="$2" cpu="$3" ram="$4" disk="$5" features="${6:-}"
  pct create "$id" "$TPL_STORE:vztmpl/$TEMPLATE" --hostname "$host" --ostype debian --arch amd64 --cores "$cpu" --memory "$ram" --swap 512 --rootfs "$ROOT_STORE:$disk" --net0 "name=eth0,bridge=$BRIDGE,ip=dhcp" --unprivileged 1 --onboot 1
  if [[ -n "$features" ]]; then pct set "$id" --features "$features"; fi
  pct start "$id"
  local ready=0
  for _ in {1..60}; do if pct exec "$id" -- true >/dev/null 2>&1; then ready=1; break; fi; sleep 2; done
  ((ready==1)) || { echo "CT $id non si avvia."; return 1; }
}

CURRENT_STEP="creazione e configurazione LXC One Dance"
if [[ -z "$APP_EXISTING" ]]; then
create_ct "$APP_CTID" "$APP_HOSTNAME" "$APP_CPU" "$APP_RAM" "$APP_DISK"
pct exec "$APP_CTID" -- bash -lc 'export DEBIAN_FRONTEND=noninteractive; apt-get update; apt-get install -y --no-install-recommends ca-certificates curl libsqlite3-0 libssl3 libffi8; apt-get clean; rm -rf /var/lib/apt/lists/*'
STAGE="$(mktemp -d)"; cp "$SCRIPT_DIR/server/onedance-server" "$STAGE/onedance-server"
pct push "$APP_CTID" "$STAGE/onedance-server" /tmp/onedance-server; rm -rf "$STAGE"
pct exec "$APP_CTID" -- bash -lc '
set -Eeuo pipefail
getent group onedance >/dev/null || groupadd --system onedance
id onedance >/dev/null 2>&1 || useradd --system --gid onedance --home-dir /opt/onedance --shell /usr/sbin/nologin onedance
install -d -o root -g onedance -m 0750 /opt/onedance/server /etc/onedance
install -d -o onedance -g onedance -m 0750 /var/lib/onedance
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
pct push "$APP_CTID" "$ENV_TMP" /tmp/onedance-server.env; rm -f "$ENV_TMP"
pct exec "$APP_CTID" -- bash -lc 'install -o root -g onedance -m 0640 /tmp/onedance-server.env /etc/onedance/server.env; rm -f /tmp/onedance-server.env; cat > /etc/systemd/system/onedance.service <<"UNIT"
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
systemctl daemon-reload; systemctl enable --now onedance.service'
for utility in onedance-backup onedance-update onedance-restore; do [[ -f "$SCRIPT_DIR/scripts/$utility" ]] && pct push "$APP_CTID" "$SCRIPT_DIR/scripts/$utility" "/usr/local/sbin/$utility"; done
pct exec "$APP_CTID" -- chmod 0750 /usr/local/sbin/onedance-backup /usr/local/sbin/onedance-update /usr/local/sbin/onedance-restore 2>/dev/null || true
else
  echo "One Dance già installato: mantengo configurazione, database, chiavi e servizio esistenti."
  ADMIN_KEY="$(pct exec "$APP_CTID" -- sh -lc "sed -n 's/^ONEDANCE_ADMIN_KEY=//p' /etc/onedance/server.env" | head -n1)"
fi

if [[ -z "$NPM_EXISTING" ]]; then
  if [[ -n "$APP_EXISTING" ]]; then
    NPM_CTID=""
    for ((id=100; id<100000; id++)); do if ! used "$id"; then NPM_CTID="$id"; break; fi; done
    [[ -n "$NPM_CTID" ]] || { echo "Nessun CTID libero per NPM."; exit 1; }
  fi
  CURRENT_STEP="creazione LXC Nginx Proxy Manager"
  create_ct "$NPM_CTID" "$NPM_HOSTNAME" "$NPM_CPU" "$NPM_RAM" "$NPM_DISK" "nesting=1,keyctl=1"
  CURRENT_STEP="installazione Docker e Nginx Proxy Manager"
  pct exec "$NPM_CTID" -- bash -lc 'set -Eeuo pipefail; export DEBIAN_FRONTEND=noninteractive; apt-get update; apt-get install -y ca-certificates curl docker.io docker-compose; systemctl enable --now docker; mkdir -p /opt/nginx-proxy-manager/data /opt/nginx-proxy-manager/letsencrypt; cat > /opt/nginx-proxy-manager/docker-compose.yml <<"YAML"
version: "3.8"
services:
  app:
    image: jc21/nginx-proxy-manager:2.17.1
    restart: unless-stopped
    ports:
      - "80:80"
      - "81:81"
      - "443:443"
    environment:
      TZ: Europe/Rome
    volumes:
      - ./data:/data
      - ./letsencrypt:/etc/letsencrypt
YAML
cd /opt/nginx-proxy-manager; docker-compose up -d;'
fi

CURRENT_STEP="rilevamento indirizzi e accesso NPM"
APP_IP=""
for _ in {1..30}; do APP_IP="$(pct exec "$APP_CTID" -- hostname -I 2>/dev/null | awk '{print $1}' || true)"; [[ -n "$APP_IP" ]] && break; sleep 2; done
[[ -n "$APP_IP" ]] || { echo "Non riesco a rilevare l'IP DHCP di One Dance."; exit 1; }
NPM_IP="$(pct exec "$NPM_CTID" -- hostname -I 2>/dev/null | awk '{print $1}' || true)"
[[ -n "$NPM_IP" ]] || { echo "Non riesco a rilevare l'IP di NPM. Verificare che il CT $NPM_CTID sia acceso."; exit 1; }
if ! pct exec "$NPM_CTID" -- sh -lc 'docker ps --format "{{.Image}}" | grep -Eqi "jc21/nginx-proxy-manager|nginx-proxy-manager"'; then
  echo "Nginx Proxy Manager non risulta in esecuzione nel CT $NPM_CTID. Nessuna modifica effettuata."; exit 1
fi
NPM_READY=0
for _ in {1..60}; do
  HTTP_CODE="$(curl -sS -o /dev/null -w "%{http_code}" --connect-timeout 2 "http://$NPM_IP:81/api/nginx/proxy-hosts" || true)"; if [[ "$HTTP_CODE" == "200" || "$HTTP_CODE" == "401" || "$HTTP_CODE" == "403" ]]; then NPM_READY=1; break; fi
  sleep 2
done
((NPM_READY==1)) || { echo "Pannello/API NPM non pronto su http://$NPM_IP:81. Verificare il container Docker."; exit 1; }

if [[ -z "$NPM_EXISTING" ]]; then
  echo
  echo "Nginx Proxy Manager è pronto. Per completare la configurazione iniziale apri: http://$NPM_IP:81"
  echo "Crea l'account amministratore dalla schermata iniziale. Poi torna qui."
  read -r -p "Premi INVIO quando hai creato l'account amministratore... " _
fi
read -r -p "Email amministratore NPM: " NPM_EMAIL
read -r -s -p "Password amministratore NPM: " NPM_PASSWORD; echo
[[ -n "$NPM_EMAIL" && -n "$NPM_PASSWORD" ]] || { echo "Credenziali NPM mancanti."; exit 1; }
if ! command -v jq >/dev/null 2>&1; then
  echo "Installo jq, necessario solo ora per configurare le API NPM..."
  apt-get update
  apt-get install -y jq
fi
NPM_API="http://$NPM_IP:81/api"
TOKEN="$(curl -fsS --connect-timeout 5 -H 'Content-Type: application/json' -d "$(jq -n --arg e "$NPM_EMAIL" --arg p "$NPM_PASSWORD" '{identity:$e,secret:$p}')" "$NPM_API/tokens" | jq -r '.token // empty')" || true
[[ -n "$TOKEN" ]] || { echo "Autenticazione NPM non riuscita. Verifica email/password e ripeti l'installer."; exit 1; }

CURRENT_STEP="verifica collisioni e configurazione Proxy Host NPM"
HOSTS="$(curl -fsS -H "Authorization: Bearer $TOKEN" "$NPM_API/nginx/proxy-hosts")"
MATCH="$(jq -c --arg d "$DOMAIN" '[.[] | select((.domain_names // []) | index($d))]' <<<"$HOSTS")"
COUNT="$(jq 'length' <<<"$MATCH")"
if (( COUNT > 1 )); then echo "Il dominio compare in più Proxy Host NPM. Interrompo per evitare modifiche ambigue."; exit 1; fi
if (( COUNT == 1 )); then
  HOST_ID="$(jq -r '.[0].id' <<<"$MATCH")"
  EXISTING_PORT="$(jq -r '.[0].forward_port // 0' <<<"$MATCH")"
  EXISTING_IP="$(jq -r '.[0].forward_host // empty' <<<"$MATCH")"
  if [[ "$EXISTING_PORT" != "8765" ]]; then
    echo "Il dominio $DOMAIN è già usato da un altro servizio (upstream $EXISTING_IP:$EXISTING_PORT). Non lo modifico."
    exit 1
  fi
  if [[ "$EXISTING_IP" != "$APP_IP" ]]; then
    echo "Il Proxy Host usa già la porta One Dance 8765 ma ha IP $EXISTING_IP; il nuovo IP DHCP rilevato è $APP_IP."
    read -r -p "Confermi che questo Proxy Host appartiene a One Dance e autorizzi l'aggiornamento dell'IP? [s/N]: " CONFIRM_UPSTREAM
    [[ "$CONFIRM_UPSTREAM" =~ ^[sS]([iI])?$ ]] || { echo "Aggiornamento Proxy Host annullato."; exit 1; }
  fi
  echo "Il dominio è assegnato alla porta One Dance 8765: aggiorno l'upstream preservando le altre impostazioni."
  HOST_NOW="$(curl -fsS -H "Authorization: Bearer $TOKEN" "$NPM_API/nginx/proxy-hosts/$HOST_ID")"
  HOST_BODY="$(jq -n --arg ip "$APP_IP" --argjson h "$HOST_NOW" '{domain_names:$h.domain_names,forward_scheme:"http",forward_host:$ip,forward_port:8765,certificate_id:($h.certificate_id // 0),ssl_forced:($h.ssl_forced // false),hsts_enabled:($h.hsts_enabled // false),hsts_subdomains:($h.hsts_subdomains // false),trust_forwarded_proto:($h.trust_forwarded_proto // false),http2_support:($h.http2_support // true),block_exploits:($h.block_exploits // true),caching_enabled:($h.caching_enabled // false),allow_websocket_upgrade:true,access_list_id:($h.access_list_id // 0),advanced_config:($h.advanced_config // ""),enabled:($h.enabled // true),meta:($h.meta // {}),locations:($h.locations // [])}')"
  curl -fsS -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$HOST_BODY" "$NPM_API/nginx/proxy-hosts/$HOST_ID" >/dev/null
else
  HOST_BODY="$(jq -n --arg d "$DOMAIN" --arg ip "$APP_IP" '{domain_names:[$d],forward_scheme:"http",forward_host:$ip,forward_port:8765,allow_websocket_upgrade:true,block_exploits:true,caching_enabled:false,access_list_id:0,certificate_id:0,ssl_forced:false,http2_support:true,enabled:true,meta:{}}')"
  HOST_ID="$(curl -fsS -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$HOST_BODY" "$NPM_API/nginx/proxy-hosts" | jq -r '.id // empty')"
  [[ -n "$HOST_ID" ]] || { echo "Creazione Proxy Host non riuscita."; exit 1; }
fi

# Persistenza root-only: il timer aggiorna l'upstream quando cambia il lease DHCP.
CURRENT_STEP="installazione sincronizzazione DHCP"
install -d -m 0700 "$STATE_DIR"
printf '%s\n' "$NPM_EMAIL" > "$STATE_DIR/npm-email"
printf '%s\n' "$NPM_PASSWORD" > "$STATE_DIR/npm-password"
printf '%s\n' "$DOMAIN" > "$STATE_DIR/domain"
printf '%s\n' "$APP_CTID" > "$STATE_DIR/app-ctid"
printf '%s\n' "$NPM_CTID" > "$STATE_DIR/npm-ctid"
printf '%s\n' "$HOST_ID" > "$STATE_DIR/host-id"
printf '%s\n' "$APP_IP" > "$STATE_DIR/last-ip"
chmod 0600 "$STATE_DIR"/*
cat > /usr/local/sbin/onedance-proxy-sync <<'SYNC'
#!/usr/bin/env bash
set -Eeuo pipefail
D=/etc/onedance-proxmox
[[ -s "$D/app-ctid" && -s "$D/npm-ctid" && -s "$D/npm-email" && -s "$D/npm-password" && -s "$D/host-id" ]] || exit 0
APP=$(cat "$D/app-ctid"); NPM=$(cat "$D/npm-ctid"); EMAIL=$(cat "$D/npm-email"); PASS=$(cat "$D/npm-password"); ID=$(cat "$D/host-id")
IP=$(pct exec "$APP" -- hostname -I 2>/dev/null | awk '{print $1}' || true); [[ -n "$IP" ]] || exit 0
LAST=$(cat "$D/last-ip" 2>/dev/null || true); [[ "$IP" != "$LAST" ]] || exit 0
NIP=$(pct exec "$NPM" -- hostname -I 2>/dev/null | awk '{print $1}' || true); [[ -n "$NIP" ]] || exit 0
API="http://$NIP:81/api"
TOKEN=$(curl -fsS --connect-timeout 5 -H 'Content-Type: application/json' -d "$(jq -n --arg e "$EMAIL" --arg p "$PASS" '{identity:$e,secret:$p}')" "$API/tokens" | jq -r '.token // empty') || exit 0
CURRENT=$(curl -fsS --connect-timeout 5 -H "Authorization: Bearer $TOKEN" "$API/nginx/proxy-hosts/$ID" | jq -r '.forward_host // empty') || exit 0
[[ "$CURRENT" == "$IP" ]] && exit 0
HOST_NOW=$(curl -fsS --connect-timeout 5 -H "Authorization: Bearer $TOKEN" "$API/nginx/proxy-hosts/$ID") || exit 0
BODY=$(jq -n --arg ip "$IP" --argjson h "$HOST_NOW" '{domain_names:$h.domain_names,forward_scheme:"http",forward_host:$ip,forward_port:8765,certificate_id:($h.certificate_id // 0),ssl_forced:($h.ssl_forced // false),hsts_enabled:($h.hsts_enabled // false),hsts_subdomains:($h.hsts_subdomains // false),trust_forwarded_proto:($h.trust_forwarded_proto // false),http2_support:($h.http2_support // true),block_exploits:($h.block_exploits // true),caching_enabled:($h.caching_enabled // false),allow_websocket_upgrade:true,access_list_id:($h.access_list_id // 0),advanced_config:($h.advanced_config // ""),enabled:($h.enabled // true),meta:($h.meta // {}),locations:($h.locations // [])}')
curl -fsS -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$BODY" "$API/nginx/proxy-hosts/$ID" >/dev/null || exit 0
printf '%s\n' "$IP" > "$D/last-ip"
logger -t onedance-proxy-sync "Aggiornato upstream One Dance: $CURRENT -> $IP"
SYNC
chmod 0750 /usr/local/sbin/onedance-proxy-sync
cat > /etc/systemd/system/onedance-proxy-sync.service <<'UNIT'
[Unit]
Description=Aggiorna NPM quando cambia IP DHCP di One Dance
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/onedance-proxy-sync
UNIT
cat > /etc/systemd/system/onedance-proxy-sync.timer <<'UNIT'
[Unit]
Description=Controllo periodico IP One Dance
[Timer]
OnBootSec=2min
OnUnitActiveSec=2min
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload; systemctl enable --now onedance-proxy-sync.timer

CURRENT_STEP="controllo DNS e HTTPS"
DNS_IPS="$(getent ahostsv4 "$DOMAIN" | awk '{print $1}' | sort -u | paste -sd, - || true)"
WAN_IP="$(curl -4fsS --connect-timeout 8 https://api.ipify.org || true)"
DNS6_IPS="$(getent ahostsv6 "$DOMAIN" | awk '{print $1}' | sort -u | paste -sd, - || true)"
WAN6_IP="$(curl -6fsS --connect-timeout 8 https://api64.ipify.org 2>/dev/null || true)"
DNS_OK=1
[[ -n "$DNS_IPS" && -n "$WAN_IP" && "$DNS_IPS" == "$WAN_IP" ]] || DNS_OK=0
if [[ -n "$DNS6_IPS" && "$DNS6_IPS" != "$WAN6_IP" ]]; then DNS_OK=0; fi
echo "DNS IPv4: ${DNS_IPS:-non risolto}; IP pubblico IPv4: ${WAN_IP:-non rilevato}"
if [[ -n "$DNS6_IPS" ]]; then echo "DNS IPv6: $DNS6_IPS; IP pubblico IPv6: ${WAN6_IP:-non rilevato}"; fi
if ((DNS_OK==0)); then
  echo "ATTENZIONE: i record DNS non risultano allineati agli IP pubblici. Let's Encrypt e HTTPS non verranno dichiarati completati."
  echo "Verifica i record A/AAAA e le porte TCP 80 e 443 sul router (inoltro verso $NPM_IP)."
else
  echo "DNS allineato. Verifico HTTPS dopo la richiesta del certificato..."
fi

HEALTH="$(pct exec "$APP_CTID" -- curl -fsS http://127.0.0.1:8765/health 2>/dev/null || true)"
[[ "$HEALTH" == *'"version":"0.5.2"'* ]] || { echo "Health check One Dance non superato: $HEALTH"; exit 1; }
if [[ -n "$ADMIN_KEY" ]]; then
  printf 'ONEDANCE_ADMIN_KEY=%s\n' "$ADMIN_KEY" > /root/onedance-credentials.txt
  chmod 0600 /root/onedance-credentials.txt
fi

# Il certificato si richiede solo dopo una prova HTTPS raggiungibile; l'API NPM esegue la challenge HTTP.
if ((DNS_OK==1)); then
  CERTS="$(curl -fsS -H "Authorization: Bearer $TOKEN" "$NPM_API/nginx/certificates")"
  CERT_ID="$(jq -r --arg d "$DOMAIN" '[.[] | select((.domain_names // []) | index($d))][0].id // empty' <<<"$CERTS")"
  if [[ -z "$CERT_ID" ]]; then
    CERT_BODY="$(jq -n --arg d "$DOMAIN" '{provider:"letsencrypt",nice_name:("One Dance - "+$d),domain_names:[$d],meta:{dns_challenge:false,propagation_seconds:0,key_type:"rsa"}}')"
    CERT_ID="$(curl -fsS -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$CERT_BODY" "$NPM_API/nginx/certificates" | jq -r '.id // empty' || true)"
  fi
  if [[ -n "$CERT_ID" ]]; then
    HOST_NOW="$(curl -fsS -H "Authorization: Bearer $TOKEN" "$NPM_API/nginx/proxy-hosts/$HOST_ID")"
    BODY="$(jq -c --argjson cert "$CERT_ID" '. | {domain_names,forward_scheme,forward_host,forward_port,certificate_id:$cert,ssl_forced:true,hsts_enabled,hsts_subdomains,trust_forwarded_proto,http2_support:true,block_exploits,caching_enabled,allow_websocket_upgrade:true,access_list_id,advanced_config,enabled:true,meta,locations}' <<<"$HOST_NOW")"
    curl -fsS -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$BODY" "$NPM_API/nginx/proxy-hosts/$HOST_ID" >/dev/null || true
  fi
fi

PUBLIC_HEALTH=""
if ((DNS_OK==1)); then
  for _ in {1..30}; do
    PUBLIC_HEALTH="$(curl -fsS --connect-timeout 8 "https://$DOMAIN/health" 2>/dev/null || true)"
    [[ "$PUBLIC_HEALTH" == *'"version":"0.5.2"'* ]] && break
    sleep 2
  done
fi
if [[ "$PUBLIC_HEALTH" == *'"version":"0.5.2"'* ]]; then
  echo "HTTPS VERIFICATO: https://$DOMAIN/health risponde correttamente."
else
  echo "HTTPS NON ANCORA VERIFICATO. Non considero completata la pubblicazione pubblica."
  echo "Controlla router: TCP 80 -> $NPM_IP:80 e TCP 443 -> $NPM_IP:443; DNS A -> IP pubblico; poi riesegui l'installer."
fi

say "INSTALLAZIONE SERVER COMPLETATA"
echo "One Dance: CT $APP_CTID - IP attuale $APP_IP - porta 8765"
echo "Nginx Proxy Manager: CT $NPM_CTID - IP $NPM_IP - pannello http://$NPM_IP:81"
echo "IMPORTANTE: crea una prenotazione DHCP per $NPM_IP nel router, così le regole 80/443 restano valide."
echo "Dominio configurato: $DOMAIN"
echo "Health locale: $HEALTH"
echo "Admin Key One Dance (conservare in luogo sicuro): $ADMIN_KEY"
echo "Sincronizzazione IP DHCP: attiva ogni 2 minuti"
echo "Credenziali API NPM conservate con permessi root 0600 in $STATE_DIR"
echo "Log: $LOG_FILE"
if [[ "$PUBLIC_HEALTH" != *'"version":"0.5.2"'* ]]; then
  echo "STATO: server installato, ma DNS/router/HTTPS richiedono completamento."
  exit 2
fi
echo "STATO: installazione e verifica HTTPS completate."
