#!/usr/bin/env bash
set -euo pipefail

# Netboot Megabot OS (PXE BIOS)
# Mode:
#   sudo ./netboot.sh netboot [iface]   -> DHCP+TFTP PXE (dnsmasq)
#   sudo ./netboot.sh http [iface]      -> HTTP server saja (untuk postinstall / file live)
# Default: netboot

if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
WORK="$ROOT_DIR/workspace/netboot"
TFTP="$WORK/tftp"
HTTP="$WORK/http"
HTTP_PORT="${HTTP_PORT:-8080}"
MODE="${1:-netboot}"   # netboot | http
IFACE="${2:-${IFACE:-}}"
ISO_ARG="${3:-${ISO:-}}"
TORAM="${TORAM:-0}"    # 1 = copy live filesystem to RAM (butuh RAM besar)
# backward compat: sudo ./netboot.sh enp45s0
if [ "$MODE" != "netboot" ] && [ "$MODE" != "http" ]; then
  IFACE="$MODE"
  MODE="netboot"
fi
# allow: sudo ./netboot.sh netboot enp45s0 /path/to.iso
# or:    sudo ./netboot.sh netboot /path/to.iso
if [ -z "$ISO_ARG" ] && [ -n "$IFACE" ] && [ -f "$IFACE" ]; then
  ISO_ARG="$IFACE"
  IFACE=""
fi
ISO="${ISO_ARG:-$ROOT_DIR/iso/megabot-os-bookworm-i386.iso}"
DHCP_MODE="${DHCP_MODE:-dhcp}"   # proxy | dhcp
DHCP_RANGE_START="${DHCP_RANGE_START:-192.168.254.50}"
DHCP_RANGE_END="${DHCP_RANGE_END:-192.168.254.150}"
LAN_IP="${LAN_IP:-192.168.254.1}"
LAN_CIDR="${LAN_CIDR:-24}"
ICS_UPLINK="${ICS_UPLINK:-}"
RUN_USER="${SUDO_USER:-$(id -un)}"
RUN_GROUP="$(id -gn "$RUN_USER" 2>/dev/null || echo "$RUN_USER")"

log(){ echo "[$(date +'%H:%M:%S')] $*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }

kill_port(){
  local port="$1"
  if command -v fuser >/dev/null 2>&1; then
    fuser -k "${port}/tcp" >/dev/null 2>&1 || true
    fuser -k "${port}/udp" >/dev/null 2>&1 || true
  fi
  if command -v ss >/dev/null 2>&1; then
    local pids
    pids=$(ss -lntupH "sport = :${port}" 2>/dev/null | awk '{print $NF}' | sed -E 's/.*pid=([0-9]+).*/\1/' | sort -u)
    [ -n "$pids" ] && kill -9 $pids >/dev/null 2>&1 || true
    pids=$(ss -lnupH "sport = :${port}" 2>/dev/null | awk '{print $NF}' | sed -E 's/.*pid=([0-9]+).*/\1/' | sort -u)
    [ -n "$pids" ] && kill -9 $pids >/dev/null 2>&1 || true
  fi
}

kill_conflicts(){
  log "Membersihkan proses netboot/http lama (jika ada)..."
  pkill -9 dnsmasq >/dev/null 2>&1 || true
  pkill -9 -f "python3 -m http.server ${HTTP_PORT}" >/dev/null 2>&1 || true
  pkill -9 -f "python3 -m http.server" >/dev/null 2>&1 || true
  kill_port 67
  kill_port 69
  kill_port "$HTTP_PORT"
  sleep 1
}

cleanup(){
  set +e
  if [ "$MODE" = "http" ]; then
    pkill -9 -f "python3 -m http.server ${HTTP_PORT}" >/dev/null 2>&1 || true
  else
    pkill -9 dnsmasq >/dev/null 2>&1 || true
  fi
  chown -R "$RUN_USER:$RUN_GROUP" "$ROOT_DIR/workspace" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

kill_conflicts

[ -f "$ISO" ] || die "ISO tidak ditemukan: $ISO (jalankan ./build.sh dulu)"
command -v python3 >/dev/null || die "python3 belum terpasang"
if [ "$MODE" = "netboot" ]; then
  command -v dnsmasq >/dev/null || die "dnsmasq belum terpasang"
fi

if [ -z "$IFACE" ]; then
  IFACE=$(ip -o link show | awk -F': ' '{print $2}' | grep -E '^en|^eth' | head -n1 || true)
fi
[ -n "$IFACE" ] || die "Interface LAN tidak terdeteksi. Pakai: sudo ./netboot.sh $MODE <interface>"

# detect uplink (wifi/internet)
if [ -z "$ICS_UPLINK" ]; then
  ICS_UPLINK=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
fi
[ -n "$ICS_UPLINK" ] || log "WARNING: uplink internet tidak terdeteksi (ICS mungkin tidak aktif)"

# setup LAN IP
if [ "$DHCP_MODE" = "dhcp" ] || [ "$MODE" = "http" ]; then
  if [ "${KEEP_IP:-0}" = "1" ]; then
    # Jangan ubah IP interface (berguna untuk bridged/host-only dengan IP existing)
    IP=$(ip -4 -o addr show dev "$IFACE" | awk '{print $4}' | cut -d/ -f1 | head -n1)
    if [ -z "$IP" ]; then
      log "Setup IP LAN $LAN_IP/$LAN_CIDR di $IFACE (KEEP_IP=1, tapi belum ada IP)..."
      ip addr add "$LAN_IP/$LAN_CIDR" dev "$IFACE" || true
      IP="$LAN_IP"
    else
      log "KEEP_IP=1: memakai IP existing $IP di $IFACE (tidak flush)"
    fi
    ip link set "$IFACE" up || true
  else
    log "Setup IP LAN $LAN_IP/$LAN_CIDR di $IFACE..."
    ip addr flush dev "$IFACE" || true
    ip addr add "$LAN_IP/$LAN_CIDR" dev "$IFACE" || true
    ip link set "$IFACE" up || true
    IP="$LAN_IP"
  fi
else
  # proxy mode: pakai IP yang sudah ada, atau set LAN_IP jika belum ada
  IP=$(ip -4 -o addr show dev "$IFACE" | awk '{print $4}' | cut -d/ -f1 | head -n1)
  if [ -z "$IP" ]; then
    log "Setup IP LAN $LAN_IP/$LAN_CIDR di $IFACE (proxy mode)..."
    ip addr flush dev "$IFACE" || true
    ip addr add "$LAN_IP/$LAN_CIDR" dev "$IFACE" || true
    ip link set "$IFACE" up || true
    IP="$LAN_IP"
  else
    log "Proxy mode: memakai IP existing $IP di $IFACE"
  fi
fi

# Internet Connection Sharing (aktif di semua mode bila uplink tersedia)
if [ "${ICS:-1}" = "1" ] && [ -n "$ICS_UPLINK" ] && [ "$ICS_UPLINK" != "$IFACE" ]; then
  log "Setup ICS: $ICS_UPLINK -> $IFACE"
  sysctl -w net.ipv4.ip_forward=1 >/dev/null || true
  iptables -t nat -C POSTROUTING -o "$ICS_UPLINK" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -o "$ICS_UPLINK" -j MASQUERADE
  iptables -C FORWARD -i "$ICS_UPLINK" -o "$IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -i "$ICS_UPLINK" -o "$IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT
  iptables -C FORWARD -i "$IFACE" -o "$ICS_UPLINK" -j ACCEPT 2>/dev/null || iptables -A FORWARD -i "$IFACE" -o "$ICS_UPLINK" -j ACCEPT
elif [ "${ICS:-1}" != "1" ]; then
  log "ICS dinonaktifkan (ICS=0)"
fi

# Auto-range untuk DHCP bila KEEP_IP=1 dan range default tidak cocok dengan subnet
if [ "${KEEP_IP:-0}" = "1" ] && [ "$DHCP_RANGE_START" = "192.168.254.50" ] && [ "$DHCP_RANGE_END" = "192.168.254.150" ]; then
  PREFIX=$(echo "$IP" | awk -F. '{print $1"."$2"."$3}')
  DHCP_RANGE_START="${PREFIX}.230"
  DHCP_RANGE_END="${PREFIX}.245"
  log "Auto DHCP range (KEEP_IP): ${DHCP_RANGE_START}-${DHCP_RANGE_END}"
fi

POSTINSTALL="$ROOT_DIR/postinstall-script"
mkdir -p "$TFTP/pxelinux.cfg" "$HTTP/live" "$HTTP/postinstall-script"

# siapkan payload (selalu extract agar sinkron dengan ISO)
log "Extract payload dari ISO..."
command -v xorriso >/dev/null || die "xorriso belum terpasang"
rm -f "$TFTP/vmlinuz" "$TFTP/initrd.img" "$TFTP/linux" "$TFTP/initrd.gz" \
      "$HTTP/live/filesystem.squashfs" "$HTTP/live/vmlinuz" "$HTTP/live/initrd.img"
mkdir -p "$HTTP/installer"
xorriso -osirrox on -indev "$ISO" \
  -extract /live/vmlinuz "$TFTP/vmlinuz" \
  -extract /live/initrd.img "$TFTP/initrd.img" \
  -extract /live/filesystem.squashfs "$HTTP/live/filesystem.squashfs" \
  -extract /linux "$TFTP/linux" \
  -extract /initrd.gz "$TFTP/initrd.gz" >/dev/null
# salin juga ke HTTP untuk iPXE
cp -f "$TFTP/vmlinuz" "$HTTP/live/vmlinuz"
cp -f "$TFTP/initrd.img" "$HTTP/live/initrd.img"
cp -f "$TFTP/linux" "$HTTP/installer/linux"
cp -f "$TFTP/initrd.gz" "$HTTP/installer/initrd.gz"

# Mount/serve postinstall scripts
if [ -d "$POSTINSTALL" ]; then
  cp -a "$POSTINSTALL/." "$HTTP/postinstall-script/" 2>/dev/null || true
fi

# siapkan PXE bootloader files
PXELINUX=""
for p in /usr/lib/PXELINUX/pxelinux.0 /usr/lib/syslinux/bios/pxelinux.0 /usr/lib/syslinux/pxelinux.0; do [ -f "$p" ] && PXELINUX="$p" && break; done
if [ "$MODE" = "netboot" ]; then
  [ -n "$PXELINUX" ] || die "pxelinux.0 tidak ditemukan (pasang syslinux/pxelinux)"
  cp "$PXELINUX" "$TFTP/"
  for f in ldlinux.c32 libutil.c32 libcom32.c32 menu.c32 vesamenu.c32; do
    for d in /usr/lib/syslinux/bios /usr/lib/syslinux/modules/bios /usr/lib/syslinux; do
      [ -f "$d/$f" ] && cp "$d/$f" "$TFTP/" && break
    done
  done

  # extract splash for PXE menu (optional)
  xorriso -osirrox on -indev "$ISO" -extract /splash.png "$TFTP/splash.png" >/dev/null 2>&1 || true

  # TORAM=1 menyalin filesystem ke RAM (butuh RAM besar; 460MB bisa OOM)
  APPEND_EXTRA=""
  [ "$TORAM" = "1" ] && APPEND_EXTRA=" toram"

  # PXELINUX menu (untuk real device / PXE BIOS)
  cat > "$TFTP/pxelinux.cfg/default" <<EOF
UI vesamenu.c32
DEFAULT backup
PROMPT 0
TIMEOUT 100
MENU TITLE Megabot OS (Network Boot)
MENU BACKGROUND splash.png
MENU RESOLUTION 1024 768
MENU COLOR border       30;44   #40000000 #00000000 std
MENU COLOR title        1;36;44 #c0ffffff #00000000 std
MENU COLOR sel          7;37;40 #e0000000 #70ffffff all
MENU COLOR unsel        37;44   #e0ffffff #00000000 std
MENU COLOR help         37;40   #c0ffffff #00000000 std
MENU COLOR timeout_msg  37;40   #80ffffff #00000000 std
MENU COLOR timeout      1;37;40 #c0ffffff #00000000 std

LABEL backup
  MENU LABEL Backup / Clone disk (Boot Live ISO)
  MENU DEFAULT
  KERNEL vmlinuz
  APPEND initrd=initrd.img boot=live components ip=dhcp fetch=http://${IP}:${HTTP_PORT}/live/filesystem.squashfs${APPEND_EXTRA} quiet video=1366x768 i8042.reset=1

LABEL install
  MENU LABEL Install Debian (CLI, low memory mode)
  KERNEL linux
  APPEND initrd=initrd.gz lowmem=1 vga=791 --- quiet

LABEL local
  MENU LABEL Boot to HDD/SSD
  LOCALBOOT -1
EOF

  # iPXE script (untuk VirtualBox / client iPXE) -> chain ke PXELINUX
  cat > "$HTTP/boot.ipxe" <<EOF
#!ipxe
echo Chaining iPXE to PXELINUX...
dhcp || true
chain tftp://${IP}/pxelinux.0 || shell
EOF
  cp -f "$HTTP/boot.ipxe" "$TFTP/boot.ipxe"
fi

chmod -R a+rX "$TFTP" "$HTTP" 2>/dev/null || true

log "Mode      : $MODE"
log "ISO       : $ISO"
log "Interface : $IFACE ($IP)"
log "HTTP URL  : http://${IP}:${HTTP_PORT}/live/filesystem.squashfs"
log "Postinstall: http://${IP}:${HTTP_PORT}/postinstall-script/<script>.sh"
log "PXE BIOS  : pxelinux.0 (real device)"
log "iPXE      : chain ke pxelinux.0 (VirtualBox/iPXE)"
log "Tekan Ctrl+C untuk stop"

if [ "$MODE" = "http" ]; then
  # pastikan tidak ada dnsmasq yang bentrok (tidak dipakai di mode http)
  pkill -9 dnsmasq >/dev/null 2>&1 || true
  kill_port "$HTTP_PORT"
  sleep 1
  log "Menjalankan HTTP server di foreground (Ctrl+C untuk stop)..."
  cd "$HTTP"
  exec python3 -m http.server "$HTTP_PORT" --bind "$IP"
fi

# MODE=netboot
log "Mode DHCP : ${DHCP_MODE} (proxy=pakai DHCP eksternal/ICS; dhcp=DHCP server internal)"
if [ "$TORAM" = "1" ]; then
  log "Mode boot : live fetch via HTTP + toram (seluruh filesystem ke RAM)"
else
  log "Mode boot : live fetch via HTTP (tanpa toram, hemat RAM)"
fi

# kill lagi tepat sebelum start dnsmasq (NM/ICS bisa respawn dnsmasq)
for i in 1 2 3; do
  pkill -9 dnsmasq >/dev/null 2>&1 || true
  kill_port 67
  kill_port 69
  sleep 1
done
# jika NM shared respawn dnsmasq, hentikan sementara instance yang bind port 67
if ss -lnupH 'sport = :67' 2>/dev/null | grep -q dnsmasq; then
  PIDS=$(ss -lnupH 'sport = :67' | sed -n 's/.*pid=\([0-9]\+\).*/\1/p' | sort -u)
  [ -n "$PIDS" ] && kill -9 $PIDS >/dev/null 2>&1 || true
  sleep 1
fi

# pastikan port 67/69 bebas sebelum start
pkill -9 dnsmasq >/dev/null 2>&1 || true
kill_port 67
kill_port 69
sleep 1

# netboot butuh HTTP untuk fetch filesystem.squashfs
HTTP_LOG="$WORK/http.log"
log "HTTP log  : $HTTP_LOG"
log "Menjalankan HTTP server + dnsmasq (foreground, Ctrl+C untuk stop)..."

python3 -m http.server "$HTTP_PORT" --bind "$IP" --directory "$HTTP" >>"$HTTP_LOG" 2>&1 &
HTTP_PID=$!

if [ "$DHCP_MODE" = "dhcp" ]; then
  dnsmasq \
    --conf-file= \
    --user=root \
    --interface="$IFACE" \
    --bind-interfaces \
    --except-interface=lo \
    --dhcp-range="$DHCP_RANGE_START,$DHCP_RANGE_END,12h" \
    --dhcp-option=3,$IP \
    --dhcp-option=6,1.1.1.1,8.8.8.8 \
    --dhcp-match=set:ipxe,175 \
    --dhcp-userclass=set:ipxe,iPXE \
    --dhcp-boot=tag:!ipxe,pxelinux.0 \
    --dhcp-boot=tag:ipxe,pxelinux.0 \
    --dhcp-no-override \
    --enable-tftp \
    --tftp-root="$TFTP" \
    --log-dhcp \
    --log-facility=- &
else
  # proxy DHCP: DHCP server lain memberi IP; dnsmasq hanya memberi PXE boot.
  dnsmasq \
    --conf-file= \
    --user=root \
    --interface="$IFACE" \
    --bind-interfaces \
    --except-interface=lo \
    --dhcp-range="$IP,proxy" \
    --dhcp-match=set:ipxe,175 \
    --dhcp-userclass=set:ipxe,iPXE \
    --dhcp-boot=tag:!ipxe,pxelinux.0 \
    --dhcp-boot=tag:ipxe,pxelinux.0 \
    --pxe-service=tag:!ipxe,x86PC,"Megabot OS (PXELINUX)",pxelinux.0 \
    --pxe-service=tag:ipxe,x86PC,"Megabot OS (iPXE->PXELINUX)",pxelinux.0 \
    --dhcp-no-override \
    --enable-tftp \
    --tftp-root="$TFTP" \
    --log-dhcp \
    --log-facility=- &
fi
DNSMASQ_PID=$!

cleanup(){
  set +e
  kill "${HTTP_PID:-}" "${DNSMASQ_PID:-}" 2>/dev/null || true
  pkill -9 dnsmasq 2>/dev/null || true
  pkill -9 -f "python3 -m http.server ${HTTP_PORT}" 2>/dev/null || true
  chown -R "$RUN_USER:$RUN_GROUP" "$ROOT_DIR/workspace" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# tunggu di foreground (Ctrl+C untuk stop)
wait $HTTP_PID $DNSMASQ_PID 2>/dev/null || true
log "Salah satu service berhenti (HTTP/DNSMASQ)." 
