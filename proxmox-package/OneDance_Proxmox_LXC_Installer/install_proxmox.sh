#!/usr/bin/env bash
set -Eeuo pipefail

APP_VERSION="0.6.0"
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
for c in pct pveam pvesm awk grep openssl curl python3 jq ss; do need "$c"; done
[[ -x "$SCRIPT_DIR/server/onedance-server" ]] || { echo "Binario server mancante nel pacchetto."; exit 1; }

say(){ printf '\n\033[1;36m%s\033[0m\n' "$*"; }
valid_domain(){ [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }

CURRENT_STEP="rilevamento infrastruttura"
say "ONE DANCE PROXMOX INSTALLER $APP_VERSION"
echo "Questa procedura non modifica container esistenti, salvo il Proxy Host One Dance creato/aggiornato tramite API ufficiale NPM."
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

# Cerca un NPM già presente in un qualsiasi LXC senza modificare i container esaminati.
CURRENT_STEP="ricerca Nginx Proxy Manager esistente"
NPM_CANDIDATES=()
while read -r id _; do
  [[ "$id" =~ ^[0-9]+$ ]] || continue
  if pct exec "$id" -- sh -lc "docker ps -a --format '{{.Image}} {{.Names}}' 2>/dev/null | grep -Eqi 'jc21/nginx-proxy-manager|nginx-proxy-manager'"; then
    NPM_CANDIDATES+=("$id")
  fi
done < <(pct list | awk 'NR>1 {print $1, $2}')
if (("${#NPM_CANDIDATES[@]}" > 1)); then
  echo "Rilevati più Nginx Proxy Manager nei CT: ${NPM_CANDIDATES[*]}. Per sicurezza interrompo senza modificarli."
  exit 1
fi
NPM_EXISTING="${NPM_CANDIDATES[0]:-}"

# Riconosce un'installazione One Dance precedente per evitare di creare un secondo server.
APP_CANDIDATES=()
while read -r id _; do
  [[ "$id" =~ ^[0-9]+$ ]] || continue
  if pct exec "$id" -- sh -lc 'test -x /opt/onedance/server/onedance-server && test -s /etc/onedance/server.env' >/dev/null 2>&1; then
    APP_CANDIDATES+=("$id")
  fi
done < <(pct list | awk 'NR>1 {print $1, $2}')
if (("${#APP_CANDIDATES[@]}" > 1)); then
  echo "Rilevati più server One Dance: ${APP_CANDIDATES[*]}. Interrompo per evitare una scelta ambigua."
  exit 1
fi
APP_EXISTING="${APP_CANDIDATES[0]:-}"
if [[ -n "$APP_EXISTING" ]]; then
  CURRENT_PUBLIC="$(pct exec "$APP_EXISTING" -- sh -lc "sed -n 's/^ONEDANCE_PUBLIC_URL=//p' /etc/onedance/server.env" | head -n1)"
  if [[ -n "$CURRENT_PUBLIC" && "$CURRENT_PUBLIC" != "$PUBLIC_URL" ]]; then
    echo "Il server One Dance esistente usa già $CURRENT_PUBLIC. Per sicurezza non cambio dominio né OAuth in automatico."
    exit 1
  fi
fi

# Individua ID disponibili; quando servono due CT nuovi sceglie una coppia consecutiva.
CURRENT_STEP="assegnazione automatica CTID"
used(){ [[ -e "/etc/pve/lxc/$1.conf" ]]; }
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
