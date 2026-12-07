#!/usr/bin/env bash
set -euo pipefail

# Postinstall: Erlang + RabbitMQ terbaru yang kompatibel dengan Debian 12 i386
# dan enable semua plugin RabbitMQ

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

echo "==> Update apt..."
$SUDO apt-get update
$SUDO apt-get install -y curl gnupg apt-transport-https ca-certificates lsb-release

echo "==> Install Erlang + RabbitMQ dari repo Debian (kompatibel i386/bookworm)..."
# Catatan: repo Team RabbitMQ modern fokus amd64/arm64; untuk i386 paling aman pakai repo Debian 12.
$SUDO apt-get install -y erlang rabbitmq-server

echo "==> Enable dan start RabbitMQ..."
$SUDO systemctl enable --now rabbitmq-server
$SUDO systemctl status rabbitmq-server --no-pager || true

echo "==> Enable semua plugin RabbitMQ..."
# enable semua plugin yang tersedia
PLUGINS=$($SUDO rabbitmq-plugins list -m 2>/dev/null || true)
if [ -n "$PLUGINS" ]; then
  # shellcheck disable=SC2086
  $SUDO rabbitmq-plugins enable --all || true
else
  $SUDO rabbitmq-plugins enable rabbitmq_management || true
fi

$SUDO systemctl restart rabbitmq-server

echo "==> Status plugin aktif:"
$SUDO rabbitmq-plugins list -E || true

echo "==> Versi:"
erl -eval 'erlang:display(erlang:system_info(otp_release)), halt().' -noshell || true
$SUDO rabbitmqctl version || true

echo "==> Selesai"
