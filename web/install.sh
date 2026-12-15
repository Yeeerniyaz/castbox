#!/usr/bin/env bash
set -euo pipefail

echo "=== Установка Castbox Remote Desktop v1.5.3 (castbox.nrty.dev) ==="
TMP_DEB="/tmp/castbox-1.5.3-x86_64.deb"
curl -fL "https://castbox.nrty.dev/downloads/Castbox-1.5.3-Linux-x64.deb" -o "$TMP_DEB"
apt-get update -y -qq || true
DEBIAN_FRONTEND=noninteractive apt-get install -y "$TMP_DEB"
rm -f "$TMP_DEB"
echo "=== Castbox успешно установлен! Запустите командой: castbox ==="
