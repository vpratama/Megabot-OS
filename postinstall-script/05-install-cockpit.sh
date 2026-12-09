#!/usr/bin/env bash
set -euo pipefail

# Postinstall: Cockpit (web admin). Hanya install Cockpit.

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

echo "==> Install Cockpit..."
$SUDO apt-get update
$SUDO apt-get install -y cockpit cockpit-networkmanager || \
  $SUDO apt-get install -y cockpit || true

$SUDO systemctl enable --now cockpit.socket || true

echo "==> Selesai"
echo "Cockpit: https://$(hostname -I 2>/dev/null | awk '{print $1}'):9090"
