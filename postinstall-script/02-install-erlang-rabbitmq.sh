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

echo "==> Enable plugin RabbitMQ Management..."
$SUDO rabbitmq-plugins enable rabbitmq_management
$SUDO rabbitmq-plugins enable rabbitmq_management_agent
$SUDO rabbitmq-plugins enable rabbitmq_web_dispatch
$SUDO systemctl restart rabbitmq-server

echo "==> Konfigurasi listener RabbitMQ (bind semua interface supaya bisa diakses luar)..."
cat > /etc/rabbitmq/rabbitmq.conf <<'EOF'
listeners.tcp.default = 5672
management.tcp.ip = 0.0.0.0
management.tcp.port = 15672
EOF
chown rabbitmq:rabbitmq /etc/rabbitmq/rabbitmq.conf
chmod 0644 /etc/rabbitmq/rabbitmq.conf
$SUDO systemctl restart rabbitmq-server

echo "==> Status plugin aktif:"
$SUDO rabbitmq-plugins list -E || true

echo "==> Buat user RabbitMQ (peoplebot / peoplebot) dengan akses management + semua vhost..."
if ! $SUDO rabbitmqctl list_users | grep -qw peoplebot; then
  $SUDO rabbitmqctl add_user peoplebot peoplebot
fi
$SUDO rabbitmqctl set_user_tags peoplebot management
for VHOST in $($SUDO rabbitmqctl list_vhosts | tail -n +2); do
  $SUDO rabbitmqctl set_permissions -p "$VHOST" peoplebot ".*" ".*" ".*"
done

echo "==> Status akhir RabbitMQ:"
$SUDO rabbitmqctl status || true

echo "==> Selesai"
