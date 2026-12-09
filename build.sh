#!/usr/bin/env bash
set -euo pipefail

# Build Megabot OS (Debian 12 i386) based on Debian netboot mini.iso
# Output: iso/megabot-os-bookworm-i386.iso

if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
WORK="$ROOT_DIR/workspace"
RUN_USER="${SUDO_USER:-$(id -un)}"
RUN_GROUP="$(id -gn "$RUN_USER" 2>/dev/null || echo "$RUN_USER")"
ASSETS="$WORK/assets"
CHROOT="$WORK/chroot"
MINI_DIR="$WORK/mini"
ISO_DIR="$WORK/iso"
OUT_DIR="$ROOT_DIR/iso"
MINI_URL="https://ftp.debian.org/debian/dists/bookworm/main/installer-i386/current/images/netboot/mini.iso"
MINI_ISO="$WORK/mini.iso"
SQUASHFS="$ISO_DIR/live/filesystem.squashfs"

# Rescuezilla .deb (downloaded on the host, installed inside the chroot)
RESCUE_VER="2.6.1"
RESCUE_DEB="$WORK/rescuezilla_${RESCUE_VER}-1_all.deb"
RESCUE_URL="https://github.com/rescuezilla/rescuezilla/releases/download/${RESCUE_VER}/rescuezilla_${RESCUE_VER}-1_all.deb"

log(){ echo "[$(date +'%H:%M:%S')] $*"; }

mkdir -p "$WORK" "$OUT_DIR" "$ASSETS"
# Clean stale mounts from a previous interrupted run (avoids rm errors on /proc).
for m in "$CHROOT/dev/pts" "$CHROOT/dev" "$CHROOT/sys" "$CHROOT/proc"; do
  mountpoint -q "$m" && umount -lf "$m" || true
done
rm -rf "$CHROOT" "$MINI_DIR" "$ISO_DIR"
mkdir -p "$CHROOT" "$MINI_DIR" "$ISO_DIR/live"

if [ ! -f "$MINI_ISO" ]; then
  log "Download mini.iso..."
  wget -O "$MINI_ISO" "$MINI_URL"
else
  log "Using cached mini.iso"
fi

if [ ! -f "$RESCUE_DEB" ]; then
  log "Download Rescuezilla ${RESCUE_VER}..."
  wget -O "$RESCUE_DEB" "$RESCUE_URL"
else
  log "Using cached rescuezilla deb"
fi

log "Extract mini.iso..."
xorriso -osirrox on -indev "$MINI_ISO" -extract / "$MINI_DIR" >/dev/null

log "Debootstrap (i386 bookworm)..."
KEYRING="$WORK/debian-archive-keyring.gpg"
if [ ! -f "$KEYRING" ]; then
  for src in /usr/share/keyrings/debian-archive-keyring.gpg /usr/share/keyrings/debian-archive-keyring.pgp; do
    if [ -f "$src" ]; then
      cp "$src" "$KEYRING"
      break
    fi
  done
fi
KEYRING_OPT=()
if [ -f "$KEYRING" ]; then
  KEYRING_OPT=(--keyring="$KEYRING")
else
  KEYRING_OPT=(--no-check-gpg)
fi
debootstrap --variant=minbase --arch=i386 --extractor=ar --include=gpgv "${KEYRING_OPT[@]}" bookworm "$CHROOT" http://deb.debian.org/debian

log "Configure apt..."
cat > "$CHROOT/etc/apt/sources.list" <<EOF
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
EOF

mount --bind /proc "$CHROOT/proc"
mount --bind /sys "$CHROOT/sys"
# Keep debootstrap's static /dev nodes; only mount devpts (bind-mounting /dev
# can break /dev/null in some environments).
mkdir -p "$CHROOT/dev/pts"
mount --bind /dev/pts "$CHROOT/dev/pts"
for devpair in "null c 1 3 666" "zero c 1 5 666" "random c 1 8 666" "urandom c 1 9 666" "tty c 5 0 666" "console c 5 1 600"; do
  set -- $devpair
  name=$1 type=$2 maj=$3 min=$4 mode=$5
  [ -e "$CHROOT/dev/$name" ] || mknod -m "$mode" "$CHROOT/dev/$name" "$type" "$maj" "$min" || true
done
ln -sf /proc/self/fd "$CHROOT/dev/fd" 2>/dev/null || true
ln -sf fd/0 "$CHROOT/dev/stdin" 2>/dev/null || true
ln -sf fd/1 "$CHROOT/dev/stdout" 2>/dev/null || true
ln -sf fd/2 "$CHROOT/dev/stderr" 2>/dev/null || true
cp /etc/resolv.conf "$CHROOT/etc/resolv.conf"

cleanup(){
  set +e
  umount -lf "$CHROOT/dev/pts" "$CHROOT/sys" "$CHROOT/proc" 2>/dev/null || true
}
trap cleanup EXIT

cp "$RESCUE_DEB" "$CHROOT/tmp/rescuezilla.deb"

log "Install minimal live packages..."
cat > "$CHROOT/tmp/setup.sh" <<'SETUP'
#!/usr/bin/env bash
set -e
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LANG=C

# apt sandbox can fail in minimal chroots; run as root inside the build chroot.
mkdir -p /etc/apt/apt.conf.d
echo 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99sandbox-root

# ---------------------------------------------------------------------------
# Lean initramfs: only target/PeopleBot + common test hardware modules.
# This cuts the initrd from ~41 MB (MODULES=most) to ~19 MB and reduces
# the RAM needed during netboot/live boot on 460 MB machines.
# ---------------------------------------------------------------------------
mkdir -p /etc/initramfs-tools/conf.d
echo 'COMPRESS=gzip' > /etc/initramfs-tools/conf.d/compress.conf
echo 'MODULES=list' > /etc/initramfs-tools/conf.d/modules.conf
cat > /etc/initramfs-tools/modules <<'MOD'
# storage: IDE/PATA (ICH4), SATA, SCSI, CD/DVD
ata_piix
ata_generic
ahci
libata
scsi_mod
sd_mod
sr_mod
cdrom
# USB storage / input
usbcore
ehci-hcd
ehci-pci
ohci-hcd
ohci-pci
uhci-hcd
usb-storage
usbhid
hid
hid-generic
i8042
atkbd
psmouse
serio_raw
evdev
# live media / overlay
isofs
squashfs
loop
overlay
ext4
jbd2
mbcache
crc16
vfat
fat
msdos
nls_cp437
nls_iso8859-1
nls_utf8
# network: PeopleBot e100, plus e1000/e1000e/virtio for VM testing
e100
mii
e1000
e1000e
virtio_net
# Rescuezilla
nbd
MOD

apt-get update
apt-get install -y --no-install-recommends --no-install-suggests \
  linux-image-686 live-boot systemd-sysv \
  firmware-linux-free firmware-linux-nonfree firmware-misc-nonfree \
  xserver-xorg-core xserver-xorg-input-all \
  xserver-xorg-video-intel xserver-xorg-video-vesa xserver-xorg-video-fbdev xserver-xorg-video-vmware \
  xinit x11-xserver-utils openbox pcmanfm lxterminal dbus-x11 policykit-1 lxpolkit \
  openssh-server \
  python3-gi gir1.2-gtk-3.0 \
  zram-tools \
  ca-certificates iproute2 iputils-ping nano

# Rescuezilla: apt resolves the .deb dependencies, but skip recommends.
apt-get install -y --no-install-recommends --no-install-suggests /tmp/rescuezilla.deb

# Rescuezilla needs the NBD kernel module. Also ensure PS/2 input modules load.
cat > /etc/modules-load.d/rescuezilla.conf <<'EOF'
nbd
i8042
atkbd
psmouse
serio_raw
EOF

# zram swap: helps avoid OOM when partclone/Rescuezilla buffers blocks.
cat > /etc/default/zramswap <<'EOF'
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF
systemctl enable zramswap.service >/dev/null 2>&1 || true

# Keep journald in RAM and small on the live image.
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/99-live.conf <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=16M
ForwardToSyslog=no
EOF

# Disable services that are not needed on a live backup/restore system.
for svc in rsyslog cron bluetooth cups cups-browsed avahi-daemon \
           ModemManager NetworkManager wpa_supplicant nbd-server; do
  systemctl disable "$svc" >/dev/null 2>&1 || true
done

# SSH server for live debugging (root password: megabot; empty password also allowed).
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-live.conf <<'EOF'
PermitRootLogin yes
PasswordAuthentication yes
PermitEmptyPasswords yes
UsePAM yes
EOF
printf 'megabot\nmegabot\n' | passwd root >/dev/null 2>&1 || true
passwd -u root >/dev/null 2>&1 || true
systemctl enable ssh.service >/dev/null 2>&1 || true

# English-only live system.
echo 'LANG=en_US.UTF-8' > /etc/default/locale

# live-boot/nbd initramfs hooks call "auto_add_modules net" which drags in
# every wired network driver. Drop that line so only the modules listed above
# are included.
for h in /usr/share/initramfs-tools/hooks/live \
         /usr/share/initramfs-tools/hooks/nbd \
         /usr/share/initramfs-tools/hooks/nbd-client; do
  if [ -f "$h" ]; then
    sed -i '/^auto_add_modules net$/d' "$h"
  fi
done

# Rebuild the lean initramfs with the target hardware drivers.
update-initramfs -u -k all

command -v rescuezilla >/dev/null 2>&1 || echo "WARNING: rescuezilla binary not found"

# Trim apt caches/docs/locales. Keeps the squashfs small.
apt-get autoremove -y --purge || true
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* \
  /usr/share/doc/* /usr/share/man/* /usr/share/info/* \
  /usr/share/help/* /usr/share/gnome/help/* /usr/share/gtk-doc/* \
  /usr/share/doc-base/* /var/cache/man/* /var/log/*
find /usr/share/locale -mindepth 1 -maxdepth 1 -type d ! -name 'en*' -exec rm -rf {} + 2>/dev/null || true
SETUP
chmod +x "$CHROOT/tmp/setup.sh"
chroot "$CHROOT" /tmp/setup.sh

log "Configure live desktop (autologin + Openbox + Rescuezilla)..."
mkdir -p "$CHROOT/etc/systemd/system/getty@tty1.service.d" "$CHROOT/root/Desktop"

# Autologin as root on tty1 (Rescuezilla needs raw block-device access).
cat > "$CHROOT/etc/systemd/system/getty@tty1.service.d/autologin.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear %I $TERM
EOF

# Start X automatically on tty1.
cat > "$CHROOT/root/.profile" <<'EOF'
if [ -n "$BASH_VERSION" ] && [ -f "$HOME/.bashrc" ]; then
  . "$HOME/.bashrc"
fi
if [ -z "${DISPLAY:-}" ] && [ "$(tty)" = "/dev/tty1" ]; then
  # Enable VESA-only Xorg config for Intel 82852/855GM (i915 broken on this target).
  ENABLE_VESA_855GM=0
  for d in /sys/bus/pci/devices/*; do
    [ "$(cat "$d/vendor" 2>/dev/null)" = "0x8086" ] || continue
    case "$(cat "$d/device" 2>/dev/null)" in
      0x3582|0x358e|0x2572) ENABLE_VESA_855GM=1; break ;;
    esac
  done
  if [ "$ENABLE_VESA_855GM" = "1" ]; then
    cp -f /root/10-vesa-855gm.conf /etc/X11/xorg.conf.d/10-vesa-855gm.conf 2>/dev/null || true
  else
    rm -f /etc/X11/xorg.conf.d/10-vesa-855gm.conf 2>/dev/null || true
  fi
  exec startx
fi
EOF
rm -f "$CHROOT/root/.bash_profile"
cat > "$CHROOT/root/.bashrc" <<'EOF'
if [ -f /etc/bash.bashrc ]; then
  . /etc/bash.bashrc
fi
EOF

# Minimal X session: Openbox + desktop shortcuts + Rescuezilla autostart.
cat > "$CHROOT/root/.xinitrc" <<'EOF'
#!/bin/sh
export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=Openbox

export XDG_RUNTIME_DIR=/run/user/0
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

# Disable screen blanking during long disk clones.
xset s off -dpms 2>/dev/null || true
xsetroot -solid "#122030" 2>/dev/null || true

# Load PS/2 mouse/keyboard modules if needed.
modprobe psmouse 2>/dev/null || true
modprobe serio_raw 2>/dev/null || true

# Resolution: default = maximum supported by monitor, minimum = 1366x768.
if command -v xrandr >/dev/null 2>&1; then
  XR=$(xrandr 2>/dev/null || true)
  OUT=$(printf '%s\n' "$XR" | awk '/ connected/{print $1; exit}')
  if [ -n "$OUT" ] && [ "$OUT" != "default" ]; then
    MAX_MODE=$(printf '%s\n' "$XR" | awk -v out="$OUT" '
      $1==out {found=1; next}
      found && /^[A-Za-z0-9-]+ connected/ {found=0}
      found && $1 ~ /^[0-9]+x[0-9]+$/ {
        split($1,a,"x"); area=a[1]*a[2];
        if (area>max) {max=area; mode=$1}
      }
      END{print mode}')
    if [ -n "$MAX_MODE" ]; then
      xrandr --output "$OUT" --mode "$MAX_MODE" >/dev/null 2>&1 || true
    fi
  fi
fi

# Session D-Bus (needed by some GTK/libnotify paths).
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-launch >/dev/null 2>&1; then
  eval "$(dbus-launch --sh-syntax --exit-with-session)"
fi

openbox >/tmp/openbox.log 2>&1 &
sleep 1
if command -v pcmanfm >/dev/null 2>&1; then
  pcmanfm --desktop >/tmp/pcmanfm.log 2>&1 &
fi

# Enable keypad mouse keys and start terminal by default.
setxkbmap -option keypad:pointerkeys >/tmp/setxkbmap.log 2>&1 || true
lxterminal >/tmp/lxterminal.log 2>&1 &

# Keep session alive.
wait
EOF
chmod +x "$CHROOT/root/.xinitrc"

# Xorg fallback for old Intel 855GM / VESA (BIOS modes limited).
# Disimpan sebagai template; diaktifkan hanya saat 855GM terdeteksi (lihat .bash_profile).
mkdir -p "$CHROOT/etc/X11/xorg.conf.d" "$CHROOT/root"
cat > "$CHROOT/root/10-vesa-855gm.conf" <<'EOF'
Section "Device"
  Identifier "Card0"
  Driver "vesa"
EndSection

Section "Monitor"
  Identifier "Monitor0"
  HorizSync 30-80
  VertRefresh 50-75
EndSection

Section "Screen"
  Identifier "Screen0"
  Device "Card0"
  Monitor "Monitor0"
  DefaultDepth 16
  SubSection "Display"
    Depth 16
    Modes "1024x768" "800x600" "640x480"
  EndSubSection
  SubSection "Display"
    Depth 24
    Modes "1024x768" "800x600" "640x480"
  EndSubSection
EndSection
EOF
# jangan paksa global (merusak VirtualBox/VMSVGA)
rm -f "$CHROOT/etc/X11/xorg.conf.d/10-vesa-855gm.conf"

# Desktop shortcuts
cat > "$CHROOT/root/Desktop/rescuezilla.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Rescuezilla
Comment=Backup / Clone Disk
Exec=/usr/sbin/rescuezilla
Icon=drive-harddisk
Terminal=false
Categories=System;
EOF

cat > "$CHROOT/root/Desktop/terminal.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Terminal
Comment=Terminal
Exec=lxterminal
Icon=utilities-terminal
Terminal=false
Categories=System;
EOF
chmod +x "$CHROOT/root/Desktop/"*.desktop

chroot "$CHROOT" systemctl enable getty@tty1.service >/dev/null 2>&1 || true
chroot "$CHROOT" systemctl enable zramswap.service >/dev/null 2>&1 || true

log "Prune heavy non-essential files..."
KVER="$(ls -1 "$CHROOT/lib/modules" 2>/dev/null | head -n1 || true)"
if [ -n "$KVER" ]; then
  MODDIR="$CHROOT/lib/modules/$KVER/kernel"
  # Rescue/backup does not need sound, webcam/TV, InfiniBand, staging,
  # data-acquisition, sensors, MTD or iSCSI-target modules.
  rm -rf "$MODDIR/sound" "$MODDIR/drivers/infiniband" \
         "$MODDIR/drivers/staging" "$MODDIR/drivers/comedi" "$MODDIR/drivers/iio" \
         "$MODDIR/drivers/mtd" "$MODDIR/drivers/target" 2>/dev/null || true
  # Keep drivers/media/cec (i915/drm dependency) but prune the rest of media.
  if [ -d "$MODDIR/drivers/media" ]; then
    find "$MODDIR/drivers/media" -mindepth 1 -maxdepth 1 -type d ! -name 'cec' -exec rm -rf {} + 2>/dev/null || true
  fi
fi

# Mesa DRI + LLVM + Z3 are only needed for hardware 3D. GTK/Openbox use
# software rendering; removing them saves ~170 MB of installed files.
rm -rf "$CHROOT/usr/lib/i386-linux-gnu/dri" 2>/dev/null || true
rm -f "$CHROOT/usr/lib/i386-linux-gnu/libLLVM-"* \
      "$CHROOT/usr/lib/i386-linux-gnu/libz3.so"* 2>/dev/null || true

# x11-xserver-utils pulls cpp (35 MB). xrdb is not used in this kiosk.
rm -rf "$CHROOT/usr/lib/gcc/i686-linux-gnu" 2>/dev/null || true
rm -f "$CHROOT/usr/bin/cpp" "$CHROOT/usr/bin/cpp-"* 2>/dev/null || true

# Fonts not needed for GTK/Xft (DejaVu remains).
rm -rf "$CHROOT/usr/share/fonts/X11" "$CHROOT/usr/share/fonts/type1" \
       "$CHROOT/usr/share/fonts/opentype/urw-base35" 2>/dev/null || true

# nmap data is only used by Rescuezilla's network scan feature.
rm -rf "$CHROOT/usr/share/nmap" 2>/dev/null || true

# Python Babel locale data is huge; Rescuezilla only needs English on this live image.
if [ -d "$CHROOT/usr/share/python-babel-localedata/locale-data" ]; then
  find "$CHROOT/usr/share/python-babel-localedata/locale-data" -type f \
    ! -name 'en*.dat' ! -name 'root*.dat' -delete 2>/dev/null || true
fi

# Tablet/PDF/PostScript helpers pulled by the old desktop GUI.
rm -rf "$CHROOT/usr/share/libwacom" "$CHROOT/usr/share/poppler" \
       "$CHROOT/usr/share/ghostscript" "$CHROOT/usr/share/yudit" 2>/dev/null || true
find "$CHROOT/usr/lib/i386-linux-gnu" -maxdepth 1 \
  \( -name 'libgs.so*' -o -name 'libspectre.so*' -o -name 'libpoppler*.so*' \) \
  -delete 2>/dev/null || true

# Keep only firmware needed by the target NIC.
if [ -d "$CHROOT/lib/firmware" ]; then
  find "$CHROOT/lib/firmware" -mindepth 1 -maxdepth 1 \
    ! -name 'e100' ! -name 'cis' -exec rm -rf {} + 2>/dev/null || true
fi
rm -rf "$CHROOT/tmp/"* "$CHROOT/var/tmp/"* 2>/dev/null || true

log "Unmount chroot..."
cleanup
trap - EXIT

log "Prepare ISO tree..."
cp -a "$MINI_DIR/." "$ISO_DIR/"
mkdir -p "$ISO_DIR/live"
cp "$CHROOT/boot/vmlinuz-"* "$ISO_DIR/live/vmlinuz"
cp "$CHROOT/boot/initrd.img-"* "$ISO_DIR/live/initrd.img"

log "Build squashfs..."
mksquashfs "$CHROOT" "$SQUASHFS" -e boot -comp xz -b 1M -Xdict-size 100% -Xbcj x86 -noappend -no-recovery

# Boot menu (3 entries)
cp "$ASSETS/bootscreen-4x3.png" "$ISO_DIR/splash.png"
cp "$ASSETS/bootscreen-4x3.png" "$ISO_DIR/splash-4x3.png"
cp "$ASSETS/bootscreen-16x9.png" "$ISO_DIR/splash-16x9.png"

cat > "$ISO_DIR/isolinux.cfg" <<'EOF'
UI vesamenu.c32
DEFAULT backup
PROMPT 0
TIMEOUT 100
MENU TITLE Megabot OS
MENU BACKGROUND /splash.png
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
  KERNEL /live/vmlinuz
  APPEND initrd=/live/initrd.img boot=live components quiet video=1366x768 i8042.reset=1

LABEL install
  MENU LABEL Install Debian (CLI, low memory mode)
  KERNEL /linux
  APPEND initrd=/initrd.gz lowmem=1 vga=791 --- quiet

LABEL local
  MENU LABEL Boot to HDD/SSD
  LOCALBOOT -1
EOF
cp "$ISO_DIR/isolinux.cfg" "$ISO_DIR/syslinux.cfg" || true

cat > "$ISO_DIR/boot/grub/grub.cfg" <<'EOF'
set default=0
set timeout=10
insmod png
insmod gfxterm
insmod efi_gop
insmod efi_uga
insmod vbe
if loadfont $prefix/font.pf2 ; then
  set gfxmode=1366x768,1024x768,auto
  terminal_output gfxterm
fi
if background_image /splash-16x9.png; then
  true
elif background_image /splash.png; then
  true
fi
set color_normal=light-gray/black
set color_highlight=white/black

menuentry "Backup / Clone disk (Boot Live ISO)" {
    linux /live/vmlinuz boot=live components quiet video=1366x768 i8042.reset=1
    initrd /live/initrd.img
}
menuentry "Install Debian (CLI, low memory mode)" {
    linux /linux lowmem=1 vga=791 --- quiet
    initrd /initrd.gz
}
menuentry "Boot to HDD/SSD" {
    exit
}
EOF
cp "$ISO_DIR/boot/grub/grub.cfg" "$ISO_DIR/EFI/debian/grub.cfg" || true

log "Build ISO..."
xorriso -as mkisofs \
  -iso-level 3 -r -V "MEGABOT" -J -joliet-long \
  -b isolinux.bin -c boot.cat \
  -no-emul-boot -boot-load-size 4 -boot-info-table \
  -isohybrid-mbr /usr/lib/syslinux/bios/isohdpfx.bin \
  -eltorito-alt-boot \
  -e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat \
  -o "$OUT_DIR/megabot-os-bookworm-i386.iso" "$ISO_DIR"

chown -R "$RUN_USER:$RUN_GROUP" "$WORK" "$OUT_DIR" 2>/dev/null || true
log "Done: $OUT_DIR/megabot-os-bookworm-i386.iso"
ls -lh "$OUT_DIR/megabot-os-bookworm-i386.iso"
