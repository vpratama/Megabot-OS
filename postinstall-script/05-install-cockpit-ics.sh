#!/usr/bin/env bash
set -euo pipefail

# Postinstall: Cockpit + Ethernet static IP + DHCP server + ICS (WiFi -> Ethernet)
# Ethernet: 192.168.254.1/24
# DHCP range: 192.168.254.2 - 192.168.254.254

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

ETH_IF="${ETH_IF:-eth0}"
WIFI_IF="${WIFI_IF:-}"
LAN_IP="192.168.254.1"
LAN_NET="192.168.254.0"
LAN_MASK="255.255.255.0"
LAN_CIDR="24"
DHCP_START="192.168.254.2"
DHCP_END="192.168.254.254"

echo "==> Install Cockpit + tools..."
$SUDO apt-get update
$SUDO apt-get install -y cockpit cockpit-networkmanager dnsmasq iptables iptables-persistent nftables || \
  $SUDO apt-get install -y cockpit dnsmasq iptables

$SUDO systemctl enable --now cockpit.socket || true

# Detect interfaces if defaults not present
if ! ip link show "$ETH_IF" >/dev/null 2>&1; then
  ETH_IF=$(ip -o link show | awk -F': ' '{print $2}' | grep -E '^en|^eth' | head -n1 || true)
fi
if [ -z "$WIFI_IF" ]; then
  WIFI_IF=$(ip -o link show | awk -F': ' '{print $2}' | grep -E '^wl' | head -n1 || true)
fi

if [ -z "$ETH_IF" ]; then
  echo "ERROR: interface ethernet tidak ditemukan. Set ETH_IF=..." >&2
  exit 1
fi
if [ -z "$WIFI_IF" ]; then
  echo "WARNING: interface wifi tidak terdeteksi otomatis. Set WIFI_IF=... jika perlu." >&2
  WIFI_IF="wlan0"
fi

echo "==> Ethernet: $ETH_IF"
echo "==> WiFi uplink: $WIFI_IF"

echo "==> Konfigurasi IP statis Ethernet ($LAN_IP/$LAN_CIDR)..."
if command -v nmcli >/dev/null 2>&1; then
  # gunakan NetworkManager jika ada
  CON_NAME="megabot-eth-share"
  if nmcli -t -f NAME con show | grep -qx "$CON_NAME"; then
    $SUDO nmcli con delete "$CON_NAME" || true
  fi
  $SUDO nmcli con add type ethernet ifname "$ETH_IF" con-name "$CON_NAME" ipv4.addresses "$LAN_IP/$LAN_CIDR" ipv4.method manual ipv6.method ignore
  $SUDO nmcli con up "$CON_NAME" || true
else
  # fallback /etc/network/interfaces.d
  $SUDO tee /etc/network/interfaces.d/$ETH_IF <<CFG
auto $ETH_IF
iface $ETH_IF inet static
    address $LAN_IP
    netmask $LAN_MASK
CFG
  $SUDO ifdown "$ETH_IF" 2>/dev/null || true
  $SUDO ifup "$ETH_IF" 2>/dev/null || true
fi

echo "==> Konfigurasi dnsmasq DHCP..."
$SUDO mkdir -p /etc/dnsmasq.d
$SUDO tee /etc/dnsmasq.d/megabot-ics.conf >/dev/null <<CFG
interface=$ETH_IF
bind-interfaces
dhcp-range=$DHCP_START,$DHCP_END,12h
dhcp-option=3,$LAN_IP
dhcp-option=6,1.1.1.1,8.8.8.8
domain-needed
bogus-priv
CFG

# Hindari konflik dengan systemd-resolved/dnsmasq default bila ada
if [ -f /etc/dnsmasq.conf ]; then
  $SUDO cp /etc/dnsmasq.conf /etc/dnsmasq.conf.bak || true
fi

$SUDO systemctl enable --now dnsmasq
$SUDO systemctl restart dnsmasq

echo "==> Enable IP forwarding..."
$SUDO tee /etc/sysctl.d/99-megabot-ics.conf >/dev/null <<CFG
net.ipv4.ip_forward=1
CFG
$SUDO sysctl -p /etc/sysctl.d/99-megabot-ics.conf

echo "==> Konfigurasi NAT/ICS (iptables)..."
$SUDO iptables -t nat -C POSTROUTING -o "$WIFI_IF" -j MASQUERADE 2>/dev/null || $SUDO iptables -t nat -A POSTROUTING -o "$WIFI_IF" -j MASQUERADE
$SUDO iptables -C FORWARD -i "$WIFI_IF" -o "$ETH_IF" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || $SUDO iptables -A FORWARD -i "$WIFI_IF" -o "$ETH_IF" -m state --state RELATED,ESTABLISHED -j ACCEPT
$SUDO iptables -C FORWARD -i "$ETH_IF" -o "$WIFI_IF" -j ACCEPT 2>/dev/null || $SUDO iptables -A FORWARD -i "$ETH_IF" -o "$WIFI_IF" -j ACCEPT

# Simpan rules
if command -v netfilter-persistent >/dev/null 2>&1; then
  $SUDO netfilter-persistent save || true
else
  $SUDO sh -c 'iptables-save > /etc/iptables/rules.v4' || true
fi

echo "==> Selesai"
echo "Cockpit: https://$(hostname -I 2>/dev/null | awk '{print $1}') :9090 (atau https://$LAN_IP:9090)"
echo "Ethernet: $ETH_IF = $LAN_IP/$LAN_CIDR"
echo "DHCP range: $DHCP_START - $DHCP_END"
echo "Internet sharing: $WIFI_IF -> $ETH_IF"
