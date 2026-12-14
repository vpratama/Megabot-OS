#!/usr/bin/env bash
# Netboot Megabot OS (PXE BIOS)
# Menyajikan ISO yang sudah jadi (iso/os.iso) lewat TFTP (memdisk) + HTTP.
# Tidak perlu build/remaster. Aset (splash/wallpaper) diambil dari ./assets.
#
# Pemakaian:
#   sudo ./netboot.sh netboot [iface]   -> DHCP+TFTP PXE (dnsmasq)
#   sudo ./netboot.sh http [iface]      -> HTTP server saja
set -euo pipefail

# ── Sudo: popup password GUI dulu (askpass), fallback ke terminal ────────
if [ "$(id -u)" -ne 0 ]; then
  ASKPASS=""
  for c in /usr/lib/ssh/ssh-askpass /usr/libexec/openssh/ssh-askpass \
           ssh-askpass ksshaskpass lxqt-openssh-askpass x11-ssh-askpass; do
    if command -v "$c" >/dev/null 2>&1; then
      ASKPASS="$(command -v "$c")"; break
    elif [ -x "$c" ]; then
      ASKPASS="$c"; break
    fi
  done
  if [ -n "$ASKPASS" ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
    export SUDO_ASKPASS="$ASKPASS"
    exec sudo -A -E "$0" "$@"
  fi
  exec sudo "$0" "$@"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# TFTP root & HTTP root ada di dalam folder proyek (bukan /tmp)
TFTP="${TFTP_ROOT:-$ROOT_DIR/tftp}"
HTTP="${HTTP_ROOT:-$ROOT_DIR/http}"
HTTP_LOG="$ROOT_DIR/netboot-http.log"
ASSETS="$ROOT_DIR/assets"
HTTP_PORT="${HTTP_PORT:-8080}"
MENU_W="${MENU_W:-1024}"
MENU_H="${MENU_H:-768}"
MODE="${1:-netboot}"            # netboot | http
IFACE="${2:-${IFACE:-}}"
ISO="${3:-${ISO:-$ROOT_DIR/iso/os.iso}}"
CLONEDISK_ISO="${CLONEDISK_ISO:-$ROOT_DIR/iso/clonedisk.iso}"
DHCP_MODE="${DHCP_MODE:-dhcp}"  # dhcp | proxy
DHCP_RANGE_START="${DHCP_RANGE_START:-192.168.254.50}"
DHCP_RANGE_END="${DHCP_RANGE_END:-192.168.254.150}"
LAN_IP="${LAN_IP:-192.168.254.1}"
LAN_CIDR="${LAN_CIDR:-24}"
ICS_UPLINK="${ICS_UPLINK:-}"
RUN_USER="${SUDO_USER:-$(id -un)}"
RUN_GROUP="$(id -gn "$RUN_USER" 2>/dev/null || echo "$RUN_USER")"

log(){ echo "[$(date +'%H:%M:%S')] $*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }

# backward compat: sudo ./netboot.sh enp45s0
if [ "$MODE" != "netboot" ] && [ "$MODE" != "http" ]; then
  IFACE="$MODE"; MODE="netboot"
fi

kill_port(){
  local port="$1"
  if command -v fuser >/dev/null 2>&1; then
    fuser -k "${port}/tcp" >/dev/null 2>&1 || true
    fuser -k "${port}/udp" >/dev/null 2>&1 || true
  fi
  if command -v ss >/dev/null 2>&1; then
    local pids
    pids=$(ss -lntupH "sport = :${port}" 2>/dev/null | sed -n 's/.*pid=\([0-9]\+\).*/\1/p' | sort -u)
    [ -n "$pids" ] && kill -9 $pids >/dev/null 2>&1 || true
    pids=$(ss -lnupH "sport = :${port}" 2>/dev/null | sed -n 's/.*pid=\([0-9]\+\).*/\1/p' | sort -u)
    [ -n "$pids" ] && kill -9 $pids >/dev/null 2>&1 || true
  fi
}

cleanup(){
  set +e
  pkill -9 dnsmasq >/dev/null 2>&1 || true
  pkill -9 -f "http.server ${HTTP_PORT}" >/dev/null 2>&1 || true
  kill_port "$HTTP_PORT"
  # TFTP tetap disimpan (cache file boot); HTTP dibersihkan.
  rm -rf "$HTTP" "$HTTP_LOG" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# Daftar file boot yang wajib ada di folder tftp.
BOOT_FILES="pxelinux.0 ldlinux.c32 libutil.c32 libcom32.c32 menu.c32 vesamenu.c32 chain.c32 memdisk"

# Paket Debian/Ubuntu penyedia file boot di atas:
#   pxelinux        -> pxelinux.0
#   syslinux-common -> ldlinux.c32, menu/vesamenu/chain/lib*.c32, memdisk
#   syslinux        -> utilitas syslinux (opsional, tidak wajib untuk PXE)
BOOT_PKGS="pxelinux syslinux-common syslinux"

# Cari/salin file boot dari paket syslinux yang terpasang di host.
copy_boot_from_host() {
  local f d ok=0
  for f in $BOOT_FILES; do
    [ -f "$TFTP/$f" ] && continue
    for d in /usr/lib/PXELINUX /usr/lib/syslinux/bios /usr/lib/syslinux/modules/bios /usr/lib/syslinux; do
      if [ -f "$d/$f" ]; then cp -f "$d/$f" "$TFTP/$f" && break; fi
    done
    [ -f "$TFTP/$f" ] && ok=1
  done
  [ "$ok" = "1" ]
}

# Unduh paket Debian/Ubuntu yang menyediakan file boot PXE, lalu ekstrak
# file-file tersebut ke folder tftp. Dipakai bila file belum ada di host.
download_boot_files() {
  command -v apt-get >/dev/null 2>&1 || return 1
  local tmp; tmp="$(mktemp -d)"
  chmod 0755 "$tmp"   # agar apt bisa menulis sebagai user sandbox

  log "Mengunduh paket boot PXE ($BOOT_PKGS)..."
  local pkg
  for pkg in $BOOT_PKGS; do
    # Unduh per paket agar pxelinux/syslinux-common tetap didapat walau
    # salah satu paket opsional tidak tersedia.
    if ! ( cd "$tmp" && apt-get -o APT::Sandbox::User=root download "$pkg" >/dev/null 2>&1 ); then
      log "Daftar paket belum siap / $pkg gagal; apt-get update lalu coba lagi..."
      apt-get update >/dev/null 2>&1 || true
      ( cd "$tmp" && apt-get -o APT::Sandbox::User=root download "$pkg" >/dev/null 2>&1 ) || true
    fi
  done

  local note=0 deb
  for deb in "$tmp"/*.deb; do
    [ -f "$deb" ] || continue
    mkdir -p "$tmp/x"
    dpkg-deb -x "$deb" "$tmp/x" 2>/dev/null && note=1
  done

  local f p
  for f in $BOOT_FILES; do
    [ -f "$TFTP/$f" ] && continue
    if [ "$note" = "1" ]; then
      p="$(find "$tmp/x" -name "$f" 2>/dev/null | head -n1)"
      [ -n "$p" ] && cp -f "$p" "$TFTP/$f" && continue
    fi
  done

  # Bila masih gagal (tidak ada cache apt / ekstraksi gagal), pasang paket
  # lalu salin dari host.
  local missing=""
  for f in $BOOT_FILES; do [ -f "$TFTP/$f" ] || missing="$missing $f"; done
  if [ -n "$missing" ]; then
    log "Cache paket belum lengkap; memasang paket boot via apt..."
    apt-get update >/dev/null 2>&1 || true
    apt-get install -y $BOOT_PKGS >/dev/null 2>&1 || \
      apt-get install -y pxelinux syslinux-common >/dev/null 2>&1 || true
    copy_boot_from_host || true
  fi

  rm -rf "$tmp"
}

# Pastikan folder tftp ada dan semua file boot tersedia (salin/unduh).
ensure_tftp_files() {
  mkdir -p "$TFTP/pxelinux.cfg"
  copy_boot_from_host || true
  local f missing=""
  for f in $BOOT_FILES; do [ -f "$TFTP/$f" ] || missing="$missing $f"; done
  if [ -n "$missing" ]; then
    log "File boot belum lengkap:${missing}"
    download_boot_files || true
    copy_boot_from_host || true
  fi
  for f in $BOOT_FILES; do
    [ -f "$TFTP/$f" ] || die "Gagal menyediakan file boot '$f' di $TFTP"
  done
  log "File boot PXE siap di $TFTP"
}

log "Membersihkan proses lama..."
pkill -9 dnsmasq >/dev/null 2>&1 || true
pkill -9 -f "http.server ${HTTP_PORT}" >/dev/null 2>&1 || true
kill_port 67; kill_port 69; kill_port "$HTTP_PORT"
sleep 1

[ -f "$ISO" ] || die "ISO tidak ditemukan: $ISO (letakkan di iso/os.iso)"
command -v python3 >/dev/null || die "python3 belum terpasang"
if [ "$MODE" = "netboot" ]; then
  command -v dnsmasq >/dev/null || die "dnsmasq belum terpasang"
fi

# ── IP interface LAN ─────────────────────────────────────────────────────
if [ -z "$IFACE" ]; then
  IFACE=$(ip -o link show | awk -F': ' '{print $2}' | grep -E '^en|^eth' | head -n1 || true)
fi
[ -n "$IFACE" ] || die "Interface LAN tidak terdeteksi. Pakai: sudo ./netboot.sh $MODE <interface>"

if [ "$DHCP_MODE" = "dhcp" ] || [ "$MODE" = "http" ]; then
  if [ "${KEEP_IP:-0}" = "1" ]; then
    IP=$(ip -4 -o addr show dev "$IFACE" | awk '{print $4}' | cut -d/ -f1 | head -n1)
    if [ -z "$IP" ]; then
      ip addr add "$LAN_IP/$LAN_CIDR" dev "$IFACE"; IP="$LAN_IP"
    fi
    ip link set "$IFACE" up || true
    log "KEEP_IP=1: memakai IP $IP di $IFACE"
  else
    ip addr flush dev "$IFACE" || true
    ip addr add "$LAN_IP/$LAN_CIDR" dev "$IFACE"
    ip link set "$IFACE" up || true
    IP="$LAN_IP"
    log "Setup IP LAN $IP/$LAN_CIDR di $IFACE"
  fi
else
  IP=$(ip -4 -o addr show dev "$IFACE" | awk '{print $4}' | cut -d/ -f1 | head -n1)
  [ -n "$IP" ] || { ip addr add "$LAN_IP/$LAN_CIDR" dev "$IFACE"; ip link set "$IFACE" up || true; IP="$LAN_IP"; }
  log "Proxy mode: memakai IP $IP di $IFACE"
fi

# ── Internet Connection Sharing (opsional) ───────────────────────────────
if [ -z "$ICS_UPLINK" ]; then
  ICS_UPLINK=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
fi
if [ "${ICS:-1}" = "1" ] && [ -n "$ICS_UPLINK" ] && [ "$ICS_UPLINK" != "$IFACE" ]; then
  log "ICS: $ICS_UPLINK -> $IFACE"
  sysctl -w net.ipv4.ip_forward=1 >/dev/null || true
  iptables -t nat -C POSTROUTING -o "$ICS_UPLINK" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -o "$ICS_UPLINK" -j MASQUERADE
  iptables -C FORWARD -i "$ICS_UPLINK" -o "$IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -i "$ICS_UPLINK" -o "$IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT
  iptables -C FORWARD -i "$IFACE" -o "$ICS_UPLINK" -j ACCEPT 2>/dev/null || iptables -A FORWARD -i "$IFACE" -o "$ICS_UPLINK" -j ACCEPT
fi

# Auto-range DHCP bila KEEP_IP dan range default tidak cocok subnet
if [ "${KEEP_IP:-0}" = "1" ] && [ "$DHCP_RANGE_START" = "192.168.254.50" ] && [ "$DHCP_RANGE_END" = "192.168.254.150" ]; then
  PREFIX=$(echo "$IP" | awk -F. '{print $1"."$2"."$3}')
  DHCP_RANGE_START="${PREFIX}.230"; DHCP_RANGE_END="${PREFIX}.245"
  log "Auto DHCP range: ${DHCP_RANGE_START}-${DHCP_RANGE_END}"
fi

# ── Siapkan folder TFTP & HTTP (di dalam proyek) ─────────────────────────
# TFTP dipertahankan sebagai cache file boot; hanya HTTP yang dibersihkan.
rm -rf "$HTTP"
mkdir -p "$TFTP/pxelinux.cfg" "$HTTP/installer" "$HTTP/postinstall-script"

# Serve ISO langsung dari iso/
log "Menyajikan ISO: $ISO"
cp -f "$ISO" "$TFTP/os.iso"
cp -f "$ISO" "$HTTP/installer/os.iso"

# Serve postinstall script over HTTP (dipanggil client via curl)
if [ -d "$ROOT_DIR/postinstall-script" ]; then
  cp -a "$ROOT_DIR/postinstall-script/." "$HTTP/postinstall-script/" 2>/dev/null || true
fi

# Serve assets (wallpaper/bootscreen) over HTTP untuk dipakai postinstall
if [ -d "$ASSETS" ]; then
  mkdir -p "$HTTP/assets"
  cp -a "$ASSETS/." "$HTTP/assets/" 2>/dev/null || true
fi

# ── Bootloader PXE ───────────────────────────────────────────────────────
if [ "$MODE" = "netboot" ]; then
  # Pastikan folder tftp dibuat dan semua file boot tersedia (salin/unduh).
  ensure_tftp_files

  # Splash menu: pakai mode "cover" (isi penuh layar, rasio dijaga, di-crop,
  # tanpa tile/repeat) tepat pada ukuran MENU RESOLUTION.
  # Sumber dipilih sesuai orientasi target (16:9 vs 4:3).
  if [ "$MENU_W" -gt "$MENU_H" ]; then
    SPLASH_SRC="$ASSETS/bootscreen-16x9.png"
  else
    SPLASH_SRC="$ASSETS/bootscreen-4x3.png"
  fi
  [ -f "$SPLASH_SRC" ] || SPLASH_SRC="$ASSETS/bootscreen-16x9.png"
  if [ -f "$SPLASH_SRC" ]; then
    cover_image() {
      local src="$1" dst="$2" w="$3" h="$4"
      if command -v magick >/dev/null 2>&1; then
        magick "$src" -resize "${w}x${h}^" -gravity center -extent "${w}x${h}" "$dst"
      elif command -v convert >/dev/null 2>&1; then
        convert "$src" -resize "${w}x${h}^" -gravity center -extent "${w}x${h}" "$dst"
      elif command -v gm >/dev/null 2>&1; then
        gm convert "$src" -resize "${w}x${h}^" -gravity center -extent "${w}x${h}" "$dst"
      elif command -v python3 >/dev/null 2>&1 && python3 -c 'import PIL' >/dev/null 2>&1; then
        python3 - "$src" "$dst" "$w" "$h" <<'PY'
import sys
from PIL import Image
src, dst, w, h = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
im = Image.open(src).convert("RGB")
sw, sh = im.size
scale = max(w / sw, h / sh)
nw, nh = int(round(sw * scale)), int(round(sh * scale))
im = im.resize((nw, nh), Image.LANCZOS)
left, top = (nw - w) // 2, (nh - h) // 2
im.crop((left, top, left + w, top + h)).save(dst, "PNG")
PY
      else
        cp -f "$src" "$dst"   # fallback: tanpa crop (mungkin ter-tile)
      fi
    }
    cover_image "$SPLASH_SRC" "$TFTP/splash.png" "$MENU_W" "$MENU_H"
    SPLASH_LINE="MENU BACKGROUND splash.png"
  else
    SPLASH_LINE="# (splash tidak tersedia)"
  fi

  # Clone Disk (opsional, boot via memdisk)
  CLONE_MENU=""
  if [ -f "$CLONEDISK_ISO" ]; then
    cp -f "$CLONEDISK_ISO" "$TFTP/clonedisk.iso"
    CLONE_MENU=$'LABEL clone\n  MENU LABEL 2. Clone Disk\n  KERNEL memdisk\n  APPEND iso initrd=clonedisk.iso\n'
  fi

  # Boot ke HDD/SSD via chain.c32 (fallback LOCALBOOT)
  if [ -f "$TFTP/chain.c32" ]; then
    LOCAL_BOOT=$'  KERNEL chain.c32\n  APPEND hd0'
  else
    LOCAL_BOOT='  LOCALBOOT -1'
  fi

  cat > "$TFTP/pxelinux.cfg/default" <<EOF
UI vesamenu.c32
DEFAULT installbase
PROMPT 0
TIMEOUT 100
MENU TITLE Megabot OS (Network Boot)
$SPLASH_LINE
MENU RESOLUTION $MENU_W $MENU_H
MENU COLOR border       30;44   #40000000 #00000000 std
MENU COLOR title        1;36;44 #c0ffffff #00000000 std
MENU COLOR sel          7;37;40 #e0000000 #70ffffff all
MENU COLOR unsel        37;44   #e0ffffff #00000000 std
MENU COLOR help         37;40   #c0ffffff #00000000 std
MENU COLOR timeout_msg  37;40   #80ffffff #00000000 std
MENU COLOR timeout      1;37;40 #c0ffffff #00000000 std

LABEL installbase
  MENU LABEL 1. Install Base OS
  MENU DEFAULT
  KERNEL memdisk
  APPEND iso initrd=os.iso

$CLONE_MENU
LABEL local
  MENU LABEL 3. Boot to HDD/SSD
$LOCAL_BOOT
EOF

  # iPXE script -> chain ke PXELINUX
  cat > "$HTTP/boot.ipxe" <<EOF
#!ipxe
echo "Megabot OS iPXE Boot"
dhcp || true
chain --ipv4 tftp://${IP}/pxelinux.0 || {
    echo "Boot failed, trying direct ISO boot..."
    kernel memdisk
    initrd=os.iso
}
EOF
  cp -f "$HTTP/boot.ipxe" "$TFTP/boot.ipxe"
fi

chmod -R a+rX "$TFTP" "$HTTP" 2>/dev/null || true

log "Mode      : $MODE"
log "ISO       : $ISO"
log "Interface : $IFACE ($IP)"
log "HTTP URL  : http://${IP}:${HTTP_PORT}/installer/os.iso"
log "Postinstall: http://${IP}:${HTTP_PORT}/postinstall-script/<script>.sh"
log "Tekan Ctrl+C untuk stop"

if [ "$MODE" = "http" ]; then
  pkill -9 dnsmasq >/dev/null 2>&1 || true
  log "Menjalankan HTTP server (foreground)..."
  cd "$HTTP"
  exec python3 -m http.server "$HTTP_PORT" --bind "$IP"
fi

# MODE=netboot
python3 -m http.server "$HTTP_PORT" --bind "$IP" --directory "$HTTP" >>"$HTTP_LOG" 2>&1 &
HTTP_PID=$!

for i in 1 2 3; do
  pkill -9 dnsmasq >/dev/null 2>&1 || true
  kill_port 67; kill_port 69
  sleep 1
done

if [ "$DHCP_MODE" = "dhcp" ]; then
  dnsmasq \
    --conf-file= --user=root --interface="$IFACE" --bind-interfaces --except-interface=lo \
    --dhcp-range="$DHCP_RANGE_START,$DHCP_RANGE_END,12h" \
    --dhcp-option=3,$IP --dhcp-option=6,1.1.1.1,8.8.8.8 \
    --dhcp-match=set:ipxe,175 --dhcp-userclass=set:ipxe,iPXE \
    --dhcp-boot=tag:!ipxe,pxelinux.0 --dhcp-boot=tag:ipxe,pxelinux.0 \
    --dhcp-no-override --enable-tftp --tftp-root="$TFTP" \
    --log-dhcp --log-facility=- &
else
  dnsmasq \
    --conf-file= --user=root --interface="$IFACE" --bind-interfaces --except-interface=lo \
    --dhcp-range="$IP,proxy" \
    --dhcp-match=set:ipxe,175 --dhcp-userclass=set:ipxe,iPXE \
    --dhcp-boot=tag:!ipxe,pxelinux.0 --dhcp-boot=tag:ipxe,pxelinux.0 \
    --pxe-service=tag:!ipxe,x86PC,"Megabot OS (PXELINUX)",pxelinux.0 \
    --pxe-service=tag:ipxe,x86PC,"Megabot OS (iPXE->PXELINUX)",pxelinux.0 \
    --dhcp-no-override --enable-tftp --tftp-root="$TFTP" \
    --log-dhcp --log-facility=- &
fi
DNSMASQ_PID=$!

log "HTTP/DNSMASQ berjalan (foreground). Ctrl+C untuk stop."
wait $HTTP_PID $DNSMASQ_PID 2>/dev/null || true
log "Salah satu service berhenti (HTTP/DNSMASQ)."
