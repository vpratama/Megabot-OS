#!/usr/bin/env bash
set -euo pipefail

# Postinstall: GUI (IceWM + LightDM + NM GUI + File Manager + Archive Manager + Fastfetch)
# Plus: locale/helper/documentation lengkap, package manager (.deb+Flatpak), driver app, update manager
# Untuk Debian 12 (bookworm) i386

if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

export DEBIAN_FRONTEND=noninteractive
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS="$ROOT_DIR/workspace/assets"

echo "[1/7] Locale, helper, documentation lengkap..."
apt-get update
apt-get install -y locales man-db manpages manpages-dev bash-completion command-not-found \
  debconf-i18n doc-base info
sed -i 's/^# en_US.UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen || true
grep -q '^en_US.UTF-8 UTF-8' /etc/locale.gen || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
locale-gen en_US.UTF-8 || true
update-locale LANG=en_US.UTF-8 || true

echo "[2/7] Install GUI base (IceWM + LightDM + Xorg)..."
apt-get install -y \
  xserver-xorg xserver-xorg-video-all x11-xserver-utils x11-utils dbus-x11 policykit-1 \
  icewm lightdm lightdm-gtk-greeter \
  feh pcmanfm lxterminal xarchiver \
  network-manager network-manager-gnome

systemctl enable NetworkManager.service || true
systemctl enable lightdm.service || true

# allow root autologin if needed
if [ -f /etc/pam.d/lightdm-autologin ]; then
  sed -i '/pam_succeed_if.*user != root/s/^/#/' /etc/pam.d/lightdm-autologin || true
fi

echo "[3/7] Theme IceWM (IcePick) + wallpaper..."
mkdir -p /usr/share/icewm/themes /root/.icewm /usr/share/backgrounds
TMPD=$(mktemp -d)
if wget -q -O "$TMPD/icepick.tar.gz" "https://github.com/Vimux/icewm-theme-icepick/archive/refs/heads/master.tar.gz"; then
  tar -xzf "$TMPD/icepick.tar.gz" -C "$TMPD" || true
  THEME_DIR=$(find "$TMPD" -type f -name default.theme | head -n1 | xargs -r dirname)
  if [ -n "$THEME_DIR" ]; then
    rm -rf /usr/share/icewm/themes/IcePick
    cp -r "$THEME_DIR" /usr/share/icewm/themes/IcePick
  fi
fi
rm -rf "$TMPD"
cat > /root/.icewm/theme <<'EOF'
Theme="IcePick/default.theme"
EOF

# wallpaper from workspace assets if available
for f in wallpaper-16x9.png wallpaper-4x3.png; do
  [ -f "$ASSETS/$f" ] && cp "$ASSETS/$f" "/usr/share/backgrounds/$f" || true
done
cat > /usr/local/bin/megabot-wallpaper <<'SCRIPT'
#!/bin/sh
WALL16=/usr/share/backgrounds/wallpaper-16x9.png
WALL43=/usr/share/backgrounds/wallpaper-4x3.png
RES=$(xrandr 2>/dev/null | grep "*" | awk '{print $1}' | head -n1)
PICK="$WALL16"
if [ -n "$RES" ]; then
  W=$(echo "$RES" | cut -d x -f1)
  H=$(echo "$RES" | cut -d x -f2)
  if [ -n "$W" ] && [ -n "$H" ] && [ "$H" -gt 0 ] 2>/dev/null; then
    IS43=$(awk "BEGIN{r=$W/$H; d43=r-1.333; if(d43<0)d43=-d43; d169=r-1.778; if(d169<0)d169=-d169; print (d43<=d169)?1:0}")
    [ "$IS43" = "1" ] && [ -f "$WALL43" ] && PICK="$WALL43"
  fi
fi
[ -f "$PICK" ] || PICK="$WALL16"
feh --bg-fill "$PICK" 2>/dev/null || xsetroot -solid "#122030"
SCRIPT
chmod +x /usr/local/bin/megabot-wallpaper
mkdir -p /root/.icewm
cat > /root/.icewm/startup <<'EOF'
#!/bin/sh
/usr/local/bin/megabot-wallpaper || xsetroot -solid "#122030" &
(sleep 1; nm-applet) >/tmp/nm.log 2>&1 &
EOF
chmod +x /root/.icewm/startup

echo "[4/7] Package manager (.deb + Flatpak)..."
apt-get install -y gdebi synaptic flatpak gnome-software gnome-software-plugin-flatpak || \
  apt-get install -y gdebi synaptic flatpak || true
flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || true

echo "[5/7] Update manager + additional driver app..."
apt-get install -y unattended-upgrades gnome-packagekit packagekit-tools \
  software-properties-gtk isenkram-cli || apt-get install -y unattended-upgrades packagekit || true

echo "[6/7] Fastfetch..."
if ! command -v fastfetch >/dev/null 2>&1; then
  if apt-cache show fastfetch >/dev/null 2>&1; then
    apt-get install -y fastfetch || true
  else
    TMPD=$(mktemp -d)
    ARCH=$(dpkg --print-architecture)
    URL="https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-${ARCH}.deb"
    if wget -q -O "$TMPD/fastfetch.deb" "$URL"; then
      dpkg -i "$TMPD/fastfetch.deb" || apt-get -f install -y || true
    else
      echo "WARNING: fastfetch tidak bisa dipasang otomatis."
    fi
    rm -rf "$TMPD"
  fi
fi

echo "[7/7] Rescuezilla (instalasi lengkap) + nbd..."
if ! command -v rescuezilla >/dev/null 2>&1; then
  TMPD=$(mktemp -d)
  if wget -q -O "$TMPD/rescuezilla.deb" "https://github.com/rescuezilla/rescuezilla/releases/download/2.6.1/rescuezilla_2.6.1-1_all.deb"; then
    apt-get install -y python3-gi gir1.2-gtk-3.0 parted util-linux nbd-client nbd-server || true
    dpkg -i "$TMPD/rescuezilla.deb" || apt-get -f install -y || true
  else
    echo "WARNING: gagal download Rescuezilla, lewati."
  fi
  rm -rf "$TMPD"
fi
modprobe nbd 2>/dev/null || true
echo nbd >> /etc/modules 2>/dev/null || true

echo "Selesai. Reboot atau jalankan: systemctl start lightdm"
