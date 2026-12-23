#!/usr/bin/env bash
set -Eeuo pipefail

REPO="maverik80/OneDance-Downloads"
BRANCH="main"
VERSION="0.6.0"
PACKAGE="OneDance_Proxmox_LXC_Installer_${VERSION}.zip"
BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}"
WORK="$(mktemp -d /tmp/onedance-proxmox.XXXXXX)"
cleanup(){ rm -rf "$WORK"; }
trap cleanup EXIT
need(){ command -v "$1" >/dev/null 2>&1 || { echo "ERRORE: comando mancante: $1" >&2; exit 1; }; }

[[ $EUID -eq 0 ]] || { echo "ERRORE: eseguire dalla shell PVE come root." >&2; exit 1; }
for c in curl python3 bash sha256sum; do need "$c"; done

echo "======================================================"
echo " ONE DANCE - INSTALLER PROXMOX LXC $VERSION"
echo "======================================================"
echo "Download pacchetto ufficiale..."
curl --fail --location --silent --show-error --retry 3 "$BASE/downloads/$PACKAGE" -o "$WORK/package.zip"
curl --fail --location --silent --show-error --retry 3 "$BASE/downloads/$PACKAGE.sha256" -o "$WORK/package.zip.sha256"
EXPECTED="$(awk '{print $1}' "$WORK/package.zip.sha256")"
ACTUAL="$(sha256sum "$WORK/package.zip" | awk '{print $1}')"
[[ -n "$EXPECTED" && "$EXPECTED" == "$ACTUAL" ]] || { echo "ERRORE: checksum SHA-256 non valido." >&2; exit 1; }
python3 -m zipfile -t "$WORK/package.zip"
python3 -m zipfile -e "$WORK/package.zip" "$WORK"
INSTALLER="$WORK/OneDance_Proxmox_LXC_Installer/install_proxmox.sh"
[[ -s "$INSTALLER" ]] || { echo "ERRORE: installer non presente nel pacchetto." >&2; exit 1; }
[[ -x "$WORK/OneDance_Proxmox_LXC_Installer/server/onedance-server" ]] || {
  echo "ERRORE: il pacchetto non contiene il server binario verificato." >&2
  exit 1
}
echo "Pacchetto e checksum verificati. Avvio procedura guidata."
bash "$INSTALLER"
