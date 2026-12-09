#!/usr/bin/env bash
set -euo pipefail

# Postinstall: GUI (IceWM + Ly + Plymouth + NM GUI + File Manager + Archive Manager + Fastfetch)
# Plus: bootscreen/login/wallpaper dari workspace/assets, tema IceWM IcePick, fastfetch saat lxterminal pertama kali dibuka
# Plus: locale/helper/documentation lengkap, package manager (.deb+Flatpak), driver app, update manager
# Untuk Debian 12 (bookworm) i386

if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

export DEBIAN_FRONTEND=noninteractive
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS="${MEGABOT_ASSETS:-$ROOT_DIR/workspace/assets}"
ASSET_URL="${MEGABOT_ASSET_URL:-https://raw.githubusercontent.com/vpratama/Megabot-OS/main/workspace/assets}"

echo "[1/7] Locale, helper, documentation lengkap..."
apt-get update
apt-get install -y locales man-db manpages manpages-dev bash-completion command-not-found \
  debconf-i18n doc-base info wget ca-certificates
sed -i 's/^# en_US.UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen || true
grep -q '^en_US.UTF-8 UTF-8' /etc/locale.gen || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
locale-gen en_US.UTF-8 || true
update-locale LANG=en_US.UTF-8 || true

echo "[2/7] Install GUI base (IceWM + Ly + Xorg)..."
apt-get install -y \
  xserver-xorg xserver-xorg-video-all x11-xserver-utils x11-utils dbus-x11 policykit-1 \
  icewm plymouth plymouth-themes \
  feh pcmanfm lxterminal xarchiver htop \
  lxde-icon-theme adwaita-icon-theme \
  network-manager network-manager-gnome

systemctl enable NetworkManager.service || true

# Terminal GUI default: lxterminal (satu-satunya).
if command -v lxterminal >/dev/null 2>&1; then
  update-alternatives --install /usr/bin/x-terminal-emulator x-terminal-emulator /usr/bin/lxterminal 50 2>/dev/null || true
  update-alternatives --set x-terminal-emulator /usr/bin/lxterminal 2>/dev/null || true
fi

# --- Ly (TUI display manager) ---
# Ly tidak ada di repo Debian 12, jadi dibangun dari source (versi C v0.6.0,
# ringan untuk i386). Ly selalu menyediakan entri "shell" (console) di samping
# sesi X (IceWM), sehingga user bisa memilih console atau GUI saat login.
install_ly() {
  if command -v ly >/dev/null 2>&1 && [ -f /usr/lib/systemd/system/ly.service ]; then
    echo "Ly sudah terpasang; build dilewati."
    return 0
  fi

  echo "Membangun Ly v0.6.0 dari source..."
  apt-get install -y git build-essential libpam0g-dev libxcb1-dev || return 1

  local tmp
  tmp="$(mktemp -d)"
  if ! git clone --depth 1 --branch v0.6.0 --recurse-submodules --shallow-submodules \
      https://github.com/fairyglade/ly.git "$tmp/ly"; then
    echo "WARNING: gagal mengunduh source Ly."
    rm -rf "$tmp"
    return 1
  fi

  if ! make -C "$tmp/ly" -j1; then
    echo "WARNING: gagal membangun Ly."
    rm -rf "$tmp"
    return 1
  fi

  install -D -m 0755 "$tmp/ly/bin/ly" /usr/bin/ly
  install -d /etc/ly /etc/ly/lang /etc/pam.d
  # Jangan timpa config yang sudah ada (mis. saat script dijalankan ulang).
  if [ ! -f /etc/ly/config.ini ]; then
    install -m 0644 "$tmp/ly/res/config.ini" /etc/ly/config.ini
  fi
  install -m 0755 "$tmp/ly/res/xsetup.sh" /etc/ly/xsetup.sh
  install -m 0755 "$tmp/ly/res/wsetup.sh" /etc/ly/wsetup.sh
  install -m 0644 "$tmp/ly"/res/lang/*.ini /etc/ly/lang/
  install -m 0644 "$tmp/ly/res/pam.d/ly" /etc/pam.d/ly
  install -m 0644 "$tmp/ly/res/ly.service" /usr/lib/systemd/system/ly.service
  rm -rf "$tmp"
  return 0
}

# Pasang/aktifkan Ly (TUI display manager).
if install_ly; then
  # Konfigurasi Ly: TTY 2, jam, dan perintah shutdown yang benar.
  if [ -f /etc/ly/config.ini ]; then
    sed -i 's|^#\?tty *=.*|tty = 2|' /etc/ly/config.ini
    sed -i 's|^#\?clock *=.*|clock = %H:%M|' /etc/ly/config.ini
    sed -i 's|^#\?shutdown_cmd *=.*|shutdown_cmd = /sbin/shutdown -h now|' /etc/ly/config.ini
  fi

  # Ly memakai tty2; getty di tty itu harus dimatikan agar tidak menumpuk.
  systemctl disable getty@tty2.service >/dev/null 2>&1 || true
  systemctl daemon-reload
  systemctl enable ly.service || true
  # Pastikan login screen (display manager) adalah Ly, bukan lightdm.
  ln -sf /usr/lib/systemd/system/ly.service /etc/systemd/system/display-manager.service
else
  echo "WARNING: Ly tidak tersedia; display manager tidak diubah."
fi

echo "[3/7] Bootscreen (Plymouth/GRUB), wallpaper + ikon desktop + tema IceWM (IcePick)..."

# Assets bisa tidak ada jika script dijalankan via curl; fallback ke GitHub.
ASSETS_FETCHED=0
if [ ! -f "$ASSETS/bootscreen-16x9.png" ]; then
  echo "Assets lokal tidak ditemukan, mengunduh dari GitHub..."
  ASSETS="$(mktemp -d)"
  ASSETS_FETCHED=1
  for f in bootscreen-16x9.png bootscreen-4x3.png wallpaper-16x9.png wallpaper-4x3.png; do
    wget -q -O "$ASSETS/$f" "$ASSET_URL/$f" || rm -f "$ASSETS/$f"
  done
fi

install -d /usr/share/backgrounds /usr/share/icewm/themes /usr/share/plymouth/themes \
  /root/.icewm /etc/skel/.icewm
for f in bootscreen-16x9.png bootscreen-4x3.png wallpaper-16x9.png wallpaper-4x3.png; do
  [ -f "$ASSETS/$f" ] && install -m 0644 "$ASSETS/$f" "/usr/share/backgrounds/$f" || true
done
if [ "$ASSETS_FETCHED" = "1" ]; then
  rm -rf "$ASSETS"
fi

if [ ! -f /usr/share/backgrounds/bootscreen-16x9.png ]; then
  echo "WARNING: bootscreen/wallpaper dari assets tidak ditemukan; tahap ini dilewati."
else
  # --- Boot splash (Plymouth), pilih 16:9 atau 4:3 sesuai layar ---
  THEME_PLY=/usr/share/plymouth/themes/megabot
  install -d "$THEME_PLY"
  for f in bootscreen-16x9.png bootscreen-4x3.png; do
    [ -f "/usr/share/backgrounds/$f" ] && cp "/usr/share/backgrounds/$f" "$THEME_PLY/$f" || true
  done
  cat > "$THEME_PLY/megabot.plymouth" <<'EOF'
[Plymouth Theme]
Name=Megabot
Description=Megabot boot screen
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/megabot
ScriptFile=/usr/share/plymouth/themes/megabot/megabot.script
EOF
  cat > "$THEME_PLY/megabot.script" <<'EOF'
screen_w = Window.GetWidth();
screen_h = Window.GetHeight();
image = Image("bootscreen-16x9.png");
if (screen_w > 0 && screen_h > 0) {
  if (screen_w * 100 < screen_h * 155) {
    image = Image("bootscreen-4x3.png");
  }
  image = image.Scale(screen_w, screen_h);
}
sprite = Sprite(image);
sprite.SetX(0);
sprite.SetY(0);
sprite.SetZ(-100);
EOF
  plymouth-set-default-theme megabot >/dev/null 2>&1 || true
  update-initramfs -u -k all >/dev/null 2>&1 || true

  # Login sekarang memakai Ly (TUI display manager): user memilih session
  # (mis. "shell" untuk console, atau "IceWM" untuk GUI) saat login. Bootscreen
  # Plymouth/GRUB tetap dipakai terlebih dahulu.

  # --- Bootscreen GRUB ---
  if [ -f /etc/default/grub ]; then
    if grep -q '^GRUB_BACKGROUND=' /etc/default/grub; then
      sed -i 's|^GRUB_BACKGROUND=.*|GRUB_BACKGROUND="/usr/share/backgrounds/bootscreen-16x9.png"|' /etc/default/grub
    else
      echo 'GRUB_BACKGROUND="/usr/share/backgrounds/bootscreen-16x9.png"' >> /etc/default/grub
    fi
    add_grub_arg() {
      local arg="$1" cur
      cur="$(sed -n 's/^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"$/\1/p' /etc/default/grub | head -n1)"
      case " $cur " in
        *" $arg "*) ;;
        *) cur="${cur:+$cur }$arg" ;;
      esac
      if grep -q '^GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub; then
        sed -i "s|^GRUB_CMDLINE_LINUX_DEFAULT=.*|GRUB_CMDLINE_LINUX_DEFAULT=\"$cur\"|" /etc/default/grub
      else
        printf 'GRUB_CMDLINE_LINUX_DEFAULT="%s"\n' "$cur" >> /etc/default/grub
      fi
    }
    add_grub_arg quiet
    add_grub_arg splash
    update-grub >/dev/null 2>&1 || true
  fi
fi

# --- Tema default IceWM: IcePick ---
if [ ! -f /usr/share/icewm/themes/IcePick/default.theme ]; then
  TMPD=$(mktemp -d)
  if wget -q -O "$TMPD/icepick.tar.gz" "https://github.com/Vimux/icewm-theme-icepick/archive/refs/heads/master.tar.gz"; then
    tar -xzf "$TMPD/icepick.tar.gz" -C "$TMPD" || true
    THEME_DIR=$(find "$TMPD" -type f -name default.theme | head -n1 | xargs -r dirname)
    if [ -n "$THEME_DIR" ]; then
      rm -rf /usr/share/icewm/themes/IcePick
      cp -r "$THEME_DIR" /usr/share/icewm/themes/IcePick
    fi
  else
    echo "WARNING: gagal download tema IcePick."
  fi
  rm -rf "$TMPD"
fi

if [ -f /usr/share/icewm/themes/IcePick/default.theme ]; then
  for d in /etc/X11/icewm /etc/icewm /root/.icewm /etc/skel/.icewm; do
    install -d "$d"
    printf 'Theme="IcePick/default.theme"\n' > "$d/theme"
  done
else
  echo "WARNING: tema IcePick tidak tersedia; IceWM memakai tema default."
fi

# --- Wallpaper default (otomatis 16:9 atau 4:3) ---
# pcmanfm dipakai sebagai desktop manager: sekaligus menampilkan wallpaper dan
# ikon desktop. feh/xsetroot hanya fallback bila pcmanfm tidak berjalan.
cat > /usr/local/bin/megabot-wallpaper <<'SCRIPT'
#!/bin/sh
WALL16=/usr/share/backgrounds/wallpaper-16x9.png
WALL43=/usr/share/backgrounds/wallpaper-4x3.png
RES=$(xrandr 2>/dev/null | grep '*' | awk '{print $1}' | head -n1)
PICK="$WALL16"
if [ -n "$RES" ]; then
  W=$(echo "$RES" | cut -dx -f1)
  H=$(echo "$RES" | cut -dx -f2)
  case "$W" in ''|*[!0-9]*) W=0;; esac
  case "$H" in ''|*[!0-9]*) H=0;; esac
  if [ "$H" -gt 0 ] 2>/dev/null; then
    IS43=$(awk "BEGIN{r=$W/$H; d43=r-1.333; if(d43<0)d43=-d43; d169=r-1.778; if(d169<0)d169=-d169; print (d43<=d169)?1:0}")
    [ "$IS43" = "1" ] && [ -f "$WALL43" ] && PICK="$WALL43"
  fi
fi
[ -f "$PICK" ] || PICK="$WALL16"
if command -v pcmanfm >/dev/null 2>&1 && pgrep -x pcmanfm >/dev/null 2>&1; then
  pcmanfm --set-wallpaper="$PICK" --wallpaper-mode=crop >/dev/null 2>&1 && exit 0
fi
feh --bg-fill "$PICK" 2>/dev/null || xsetroot -solid "#122030"
SCRIPT
chmod 0755 /usr/local/bin/megabot-wallpaper

# Pilih ikon absolut (pasti tampil) bila file tersedia; kalau tidak pakai nama ikon.
pick_icon() {
  local name="$1" p
  shift
  for p in "$@"; do
    [ -f "$p" ] && { printf '%s\n' "$p"; return 0; }
  done
  printf '%s\n' "$name"
}
ICON_COMPUTER="$(pick_icon computer \
  /usr/share/icons/nuoveXT2/96x96/devices/computer.png \
  /usr/share/icons/Adwaita/48x48/devices/computer.png \
  /usr/share/pixmaps/computer.png)"
ICON_HOME="$(pick_icon user-home \
  /usr/share/icons/nuoveXT2/96x96/places/user-home.png \
  /usr/share/icons/Adwaita/48x48/places/user-home.png \
  /usr/share/pixmaps/user-home.png)"
ICON_TERM="$(pick_icon utilities-terminal \
  /usr/share/icons/nuoveXT2/96x96/apps/utilities-terminal.png \
  /usr/share/icons/hicolor/128x128/apps/lxterminal.png \
  /usr/share/icons/Adwaita/48x48/legacy/utilities-terminal.png \
  /usr/share/pixmaps/utilities-terminal.png)"

# Terapkan tema, startup, ikon desktop, dan wallpaper ke satu home user.
configure_user_desktop() {
  local home="$1" user="$2" uid gid
  [ -d "$home" ] || return 0
  uid="$(id -u "$user" 2>/dev/null || echo 0)"
  gid="$(id -g "$user" 2>/dev/null || echo 0)"

  install -d -m 0755 "$home/.icewm" "$home/Desktop" \
    "$home/.config/pcmanfm/default" "$home/.config/autostart"

  if [ -f /usr/share/icewm/themes/IcePick/default.theme ]; then
    printf 'Theme="IcePick/default.theme"\n' > "$home/.icewm/theme"
  fi

  # icewm-session menjalankan file ini saat login.
  cat > "$home/.icewm/startup" <<'EOF'
#!/bin/sh
# Desktop manager: wallpaper + ikon desktop (Computer/Home/Terminal).
if command -v pcmanfm >/dev/null 2>&1; then
  pgrep -x pcmanfm >/dev/null 2>&1 || pcmanfm --desktop >/tmp/pcmanfm.log 2>&1 &
  sleep 1
fi
/usr/local/bin/megabot-wallpaper >/tmp/megabot-wallpaper.log 2>&1 &
if command -v nm-applet >/dev/null 2>&1; then
  (sleep 1; nm-applet) >/tmp/nm.log 2>&1 &
fi
exit 0
EOF
  chmod 0755 "$home/.icewm/startup"

  cat > "$home/Desktop/computer.desktop" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Computer
Comment=Browse the file system
Exec=pcmanfm /
Icon=$ICON_COMPUTER
Terminal=false
Categories=System;FileManager;
EOF
  cat > "$home/Desktop/home.desktop" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Home
Comment=Open your home folder
Exec=pcmanfm
Icon=$ICON_HOME
Terminal=false
Categories=System;FileManager;
EOF
  cat > "$home/Desktop/terminal.desktop" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Terminal
Comment=Terminal
TryExec=lxterminal
Exec=lxterminal
Icon=$ICON_TERM
Terminal=false
Categories=System;TerminalEmulator;
EOF
  chmod 0755 "$home/Desktop/"*.desktop

  # Pengaturan desktop pcmanfm (wallpaper + ikon).
  cat > "$home/.config/pcmanfm/default/desktop-items-0.conf" <<'EOF'
[*]
wallpaper_mode=crop
wallpaper_common=1
wallpaper=/usr/share/backgrounds/wallpaper-16x9.png
desktop_bg=#122030
desktop_fg=#ffffff
desktop_shadow=#000000
desktop_font=Sans 12
show_wm_menu=0
sort=name;ascending;
show_documents=0
show_trash=1
show_mounts=1
EOF

  chown -R "$uid:$gid" "$home/.icewm" "$home/Desktop" \
    "$home/.config/pcmanfm" "$home/.config/autostart" 2>/dev/null || true
}

configure_user_desktop /root root
configure_user_desktop /etc/skel root
# Terapkan juga ke user yang sudah ada (mis. user hasil instalasi yang dibuat
# sebelum skel diperbarui).
while IFS=: read -r _u _p _uid _gid _gecos _home _shell; do
  [ "$_uid" -ge 1000 ] 2>/dev/null || continue
  [ "$_uid" -lt 60000 ] 2>/dev/null || continue
  [ -d "$_home" ] || continue
  configure_user_desktop "$_home" "$_u"
done < <(getent passwd)

echo "[4/7] Package manager (.deb + Flatpak)..."
apt-get install -y gdebi synaptic flatpak gnome-software gnome-software-plugin-flatpak || \
  apt-get install -y gdebi synaptic flatpak || true
flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || true

echo "[5/7] Update manager + additional driver app..."
apt-get install -y unattended-upgrades gnome-packagekit packagekit-tools \
  software-properties-gtk isenkram-cli || apt-get install -y unattended-upgrades packagekit || true

echo "[6/7] Fastfetch + jalankan fastfetch saat lxterminal pertama kali dibuka..."
if ! command -v fastfetch >/dev/null 2>&1; then
  if apt-cache show fastfetch >/dev/null 2>&1; then
    apt-get install -y fastfetch || true
  fi
  if ! command -v fastfetch >/dev/null 2>&1; then
    TMPD="$(mktemp -d)"
    # Rilis fastfetch memakai nama arsitektur i686 (bukan i386).
    FF_ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
    case "$FF_ARCH" in
      i386|i686) FF_ARCH="i686" ;;
      amd64|x86_64) FF_ARCH="amd64" ;;
      arm64|aarch64) FF_ARCH="aarch64" ;;
    esac
    URL="https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-${FF_ARCH}.deb"
    if wget -q -O "$TMPD/fastfetch.deb" "$URL"; then
      dpkg -i "$TMPD/fastfetch.deb" || apt-get -f install -y || true
    else
      echo "WARNING: fastfetch tidak bisa dipasang otomatis."
    fi
    rm -rf "$TMPD"
  fi
fi

# Tampilkan fastfetch saat lxterminal (GUI terminal) pertama kali dibuka.
# Dihook lewat /etc/profile.d + /etc/bash.bashrc agar aktif untuk shell interaktif.
cat > /etc/profile.d/megabot-fastfetch-lxterminal.sh <<'EOF'
# fastfetch saat lxterminal pertama kali dibuka (bukan SSH/tmux/shell bersarang).
case $- in *i*) ;; *) return 0 ;; esac
[ -n "${MEGABOT_FASTFETCH_DONE:-}" ] && return 0
__mb_parent="$(ps -o comm= -p "$PPID" 2>/dev/null | tr -d '[:space:]')"
case "$__mb_parent" in
  lxterminal|lxterminal-*)
    if command -v fastfetch >/dev/null 2>&1; then
      export MEGABOT_FASTFETCH_DONE=1
      fastfetch
    fi
    ;;
esac
unset __mb_parent
EOF
chmod 644 /etc/profile.d/megabot-fastfetch-lxterminal.sh
# /etc/bash.bashrc dipakai shell interaktif non-login (cara lxterminal menjalankan bash).
if ! grep -q 'megabot-fastfetch-lxterminal.sh' /etc/bash.bashrc; then
  printf '\n# fastfetch saat lxterminal pertama kali dibuka\n[ -r /etc/profile.d/megabot-fastfetch-lxterminal.sh ] && . /etc/profile.d/megabot-fastfetch-lxterminal.sh\n' >> /etc/bash.bashrc
fi

echo "[7/7] Rescuezilla (instalasi lengkap) + nbd..."
# Pasang sshfs dulu (sebelum Rescuezilla) agar mount remote via SSH tersedia.
if ! command -v sshfs >/dev/null 2>&1; then
  apt-get install -y sshfs || true
fi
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

echo "Selesai. Reboot (atau: systemctl start ly). Setelah boot, pilih session di Ly:"
