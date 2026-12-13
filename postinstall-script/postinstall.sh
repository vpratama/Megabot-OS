#!/usr/bin/env bash
# ══════════════════════════════════════════════════════════════════════════
# Megabot OS - post-installation script
#
# Dijalankan di SISTEM YANG SUDAH TERPASANG (bukan chroot installer), sebagai
# root, langsung dari HTTP yang disajikan netboot.sh:
#
#     curl -fsSL http://<server>:8080/postinstall-script/postinstall.sh | sudo bash
#
# Tidak ada user/sudo yang di-hardcode: user OS dideteksi otomatis (user
# pertama uid>=1000), dan seluruh script berjalan sebagai root.
#
# Urutan langkah:
#   1   Tools dasar        : ssh, sudo, curl, net-tools, traceroute
#   2   Desktop LXQt       : task-lxqt-desktop (sddm diganti Ly di 3.6)
#   3.1 Cockpit            : web admin + socket di-enable
#   3.2 Python 2.7         : python2 dari bullseye (i386)
#   3.3 Erlang + RabbitMQ  : bookworm i386 + semua plugin + service
#   3.4 User RabbitMQ      : peoplebot/peoplebot = administrator, guest dihapus
#   3.5 ROS Noetic         : source build lengkap (desktop)
#   3.6 Ly login manager   : Ly default, login manager lama dihapus
#   4.1 Serial debugging   : gtkterm + cutecom (GUI) + akses grup dialout
#   4.2 Arduino IDE        : arduino 1.8.x (GUI, Java, i386)
#   4.3 MQTT tools         : Megabot MQTT Client (GUI Tkinter + paho)
#   4.4 AMQP tools         : Megabot AMQP Client (GUI Tkinter + pika)
#   4.5 WebSocket tools    : Megabot WebSocket Client (GUI Tkinter + websockets)
#   4.6 Lite XL            : build source v2.1.7 (SDL2) -> lite-xl (GUI)
#   4.7 Markdown reader    : retext (fallback ghostwriter) (GUI)
#   5   Shortcut desktop   : semua tools langkah 3 & 4 di Desktop user
#
# Catatan: seluruh tools pada langkah 4 adalah APLIKASI DESKTOP (GUI),
# kompatibel i386. Untuk MQTT/AMQP/WebSocket tidak ada paket GUI i386 di
# Debian, sehingga dibuat klien GUI Tkinter ringan beserta entri menu.
#
# Semua langkah dicoba; kegagalan satu langkah TIDAK menggagalkan instalasi,
# hanya dicatat di ringkasan dan di log.
# ══════════════════════════════════════════════════════════════════════════

set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

if [ "$(id -u)" -ne 0 ]; then
  echo "Script ini harus dijalankan sebagai root (mis. curl ... | sudo bash)." >&2
  exit 1
fi

LOG=/var/log/megabot-postinstall.log
FAILED=()

# User OS utama (dipakai untuk workspace ROS & kepemilikan file).
PRIMARY_USER="$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)"
[ -n "$PRIMARY_USER" ] || PRIMARY_USER=root
PRIMARY_HOME="$(getent passwd "$PRIMARY_USER" | cut -d: -f6)"
[ -n "$PRIMARY_HOME" ] || PRIMARY_HOME=/root

section() { echo; echo "════════ $* ════════"; }

# Jalankan fungsi di subshell dengan set -e: kegagalan dicatat, tidak berhenti.
try() {
  local name="$1" fn="$2" rc=0
  section "$name"
  ( set -e; "$fn" )
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "──> OK   : $name"
  else
    echo "──> GAGAL: $name"
    FAILED+=("$name")
  fi
}

# Deteksi resolusi layar (untuk mode "cover" pada gambar boot/menu).
detect_resolution() {
  local w="" h="" m
  # mode DRM pilihan (paling andal walau tanpa X/sesi grafis)
  m="$(cat /sys/class/drm/*/modes 2>/dev/null | head -n1)"
  if [ -n "$m" ]; then w="${m%x*}"; h="${m#*x}"; fi
  # fallback: xrandr bila ada DISPLAY
  if [ -z "$w" ] && command -v xrandr >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ]; then
    m="$(xrandr 2>/dev/null | awk '/\*/{print $1; exit}')"
    if [ -n "$m" ]; then w="${m%x*}"; h="${m#*x}"; fi
  fi
  case "$w" in ''|*[!0-9]*) w=1024;; esac
  case "$h" in ''|*[!0-9]*) h=768;; esac
  echo "$w $h"
}

# Skalakan gambar mode "cover": isi penuh WxH, rasio dijaga, crop tengah,
# tanpa repeat/tile. Fallback berlapis: ImageMagick -> GraphicsMagick -> Pillow.
cover_image() {
  local src="$1" dst="$2" w="$3" h="$4"
  if command -v magick >/dev/null 2>&1; then
    magick "$src" -resize "${w}x${h}^" -gravity center -extent "${w}x${h}" "$dst" && return 0
  elif command -v convert >/dev/null 2>&1; then
    convert "$src" -resize "${w}x${h}^" -gravity center -extent "${w}x${h}" "$dst" && return 0
  elif command -v gm >/dev/null 2>&1; then
    gm convert "$src" -resize "${w}x${h}^" -gravity center -extent "${w}x${h}" "$dst" && return 0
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
    return 0
  fi
  cp -f "$src" "$dst"   # fallback: tanpa crop
}

# ── 1. Tools dasar (ssh, sudo, curl, net-tools, traceroute) ───────────────
sec_base_tools() {
  apt-get update
  apt-get install -y ssh sudo curl net-tools traceroute

  systemctl enable ssh.service 2>/dev/null \
    || systemctl enable ssh.socket 2>/dev/null \
    || true

  local c
  for c in ssh curl traceroute netstat sudo; do
    command -v "$c" >/dev/null 2>&1 || { echo "perintah hilang: $c"; return 1; }
  done
  echo "terpasang: ssh sudo curl net-tools traceroute"
}

# Pasang fastfetch. Bookworm belum menyediakan paketnya, jadi pakai .deb
# i686 resmi dari GitHub (butuh glibc >= 2.35; bookworm = 2.36). Bila gagal,
# fallback ke neofetch agar terminal tetap menampilkan info sistem.
install_fastfetch() {
  if command -v fastfetch >/dev/null 2>&1; then
    echo "fastfetch sudah terpasang"
    return 0
  fi
  if apt-get install -y fastfetch >/dev/null 2>&1; then
    echo "fastfetch terpasang dari apt"
    return 0
  fi
  local ver=2.72.0 deb=/tmp/fastfetch-i686.deb
  echo "fastfetch tidak ada di repo bookworm; unduh .deb i686 $ver ..."
  if curl -fsSL "https://github.com/fastfetch-cli/fastfetch/releases/download/${ver}/fastfetch-linux-i686.deb" -o "$deb"; then
    dpkg -i "$deb" >/dev/null 2>&1 || apt-get -f install -y >/dev/null 2>&1 || true
    rm -f "$deb"
  fi
  if command -v fastfetch >/dev/null 2>&1; then
    echo "fastfetch terpasang (i686 .deb)"
    return 0
  fi
  echo "fastfetch gagal dipasang; fallback neofetch"
  apt-get install -y neofetch || true
  return 0
}

# Jalankan fastfetch otomatis saat user membuka terminal GUI. Dipasang di rc
# shell user (bash/zsh/fish) dan hanya aktif untuk shell interaktif + DISPLAY.
setup_fastfetch_on_terminal() {
  local user="$PRIMARY_USER" home="$PRIMARY_HOME" shell rc
  if [ "$user" = "root" ] || [ ! -d "$home" ]; then
    echo "lewati auto-fastfetch (user utama tidak valid)"
    return 0
  fi
  shell="$(getent passwd "$user" | cut -d: -f7)"
  case "$(basename "${shell:-bash}")" in
    zsh)  rc="$home/.zshrc" ;;
    fish) rc="$home/.config/fish/config.fish" ;;
    *)    rc="$home/.bashrc" ;;
  esac
  mkdir -p "$(dirname "$rc")"
  touch "$rc"
  if grep -q 'megabot-fastfetch' "$rc" 2>/dev/null; then
    echo "auto-fastfetch sudah ada di $rc"
    return 0
  fi
  if [ "$(basename "${shell:-bash}")" = "fish" ]; then
    cat >> "$rc" <<'EOF'

# >>> megabot-fastfetch >>>
if status is-interactive; and not set -q MEGABOT_FASTFETCH_DONE; and test -n "$DISPLAY$WAYLAND_DISPLAY"
    set -gx MEGABOT_FASTFETCH_DONE 1
    if command -v fastfetch >/dev/null 2>&1
        fastfetch
    else if command -v neofetch >/dev/null 2>&1
        neofetch
    end
end
# <<< megabot-fastfetch <<<
EOF
  else
    cat >> "$rc" <<'EOF'

# >>> megabot-fastfetch >>>
# Tampilkan fastfetch saat membuka terminal GUI (shell interaktif).
if [ -t 1 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && [ -z "${MEGABOT_FASTFETCH_DONE:-}" ]; then
  case $- in
    *i*)
      export MEGABOT_FASTFETCH_DONE=1
      if command -v fastfetch >/dev/null 2>&1; then
        fastfetch
      elif command -v neofetch >/dev/null 2>&1; then
        neofetch
      fi
      ;;
  esac
fi
# <<< megabot-fastfetch <<<
EOF
  fi
  chown "$user:" "$rc" 2>/dev/null || true
  echo "auto-fastfetch dipasang untuk $user ($rc)"
}

# ── 2. Desktop lengkap LXQt ───────────────────────────────────────────────
sec_lxqt() {
  if ! apt-get install -y task-lxqt-desktop; then
    echo "task-lxqt-desktop gagal; fallback: lxqt + xserver-xorg"
    apt-get install -y lxqt xserver-xorg
  fi

  # Utilitas tambahan desktop: htop + fastfetch (auto-run di terminal GUI),
  # serta xdg-utils/xdg-user-dirs untuk shortcut dan folder Desktop.
  apt-get install -y htop xdg-utils xdg-user-dirs
  install_fastfetch
  setup_fastfetch_on_terminal

  if ! ls /usr/share/xsessions/*.desktop >/dev/null 2>&1; then
    echo "TIDAK ADA sesi X di /usr/share/xsessions"
    return 1
  fi
  echo "sesi X tersedia: $(ls /usr/share/xsessions/ | tr '\n' ' ')"
  echo "LXQt core: $(dpkg-query -W -f='${Version}' lxqt-core 2>/dev/null || echo '?')"
  echo "htop: $(htop --version 2>/dev/null | head -n1)"
  echo "fastfetch: $(fastfetch --version 2>/dev/null | head -n1 || echo '?')"
  apt-get clean
}

# ── 3.1 Cockpit ───────────────────────────────────────────────────────────
sec_cockpit() {
  apt-get update
  apt-get install -y cockpit
  systemctl enable --now cockpit.socket 2>/dev/null || systemctl enable cockpit.socket
  systemctl is-enabled cockpit.socket 2>/dev/null || true
  echo "cockpit terpasang: $(dpkg-query -W -f='${Version}' cockpit)"
  echo "akses: http://<ip>:9090"
}

# ── 3.2 Python 2.7 (perintah python2) ────────────────────────────────────
sec_python2() {
  echo "deb http://deb.debian.org/debian bullseye main" > /etc/apt/sources.list.d/bullseye.list
  apt-get update
  apt-get install -y python2 python2.7
  rm -f /etc/apt/sources.list.d/bullseye.list
  apt-get update
  if ! command -v python2 >/dev/null 2>&1; then
    ln -sf /usr/bin/python2.7 /usr/bin/python2
  fi
  python2 --version
}

# ── 3.3 Erlang + RabbitMQ (bookworm i386) + semua plugin + service ───────
sec_rabbitmq() {
  echo "==> Update apt..."
  apt-get update
  apt-get install -y curl gnupg apt-transport-https ca-certificates lsb-release

  echo "==> Install Erlang + RabbitMQ dari repo Debian (kompatibel i386/bookworm)..."
  apt-get install -y erlang rabbitmq-server

  echo "==> Konfigurasi listener RabbitMQ (bind semua interface)..."
  cat > /etc/rabbitmq/rabbitmq.conf <<'EOF'
listeners.tcp.default = 5672
management.tcp.ip = 0.0.0.0
management.tcp.port = 15672
EOF
  chown rabbitmq:rabbitmq /etc/rabbitmq/rabbitmq.conf
  chmod 0644 /etc/rabbitmq/rabbitmq.conf

  echo "==> Enable + start service RabbitMQ..."
  systemctl enable rabbitmq-server
  # Sistem live punya systemd; start normal. Fallback ke start manual bila gagal.
  if ! systemctl start rabbitmq-server 2>/dev/null; then
    echo "systemctl start gagal; start langsung sebagai user rabbitmq..."
    mkdir -p /var/run/rabbitmq
    chown rabbitmq:rabbitmq /var/run/rabbitmq
    su -s /bin/sh rabbitmq -c \
      'HOME=/var/lib/rabbitmq RABBITMQ_PID_FILE=/var/run/rabbitmq/pid nohup /usr/sbin/rabbitmq-server >>/var/log/rabbitmq/manual_start.log 2>&1 &'
  fi

  echo "==> Enable SEMUA plugin RabbitMQ..."
  rabbitmq-plugins enable --all
  echo "==> Status plugin aktif:"
  rabbitmq-plugins list -E || true

  echo "==> Tunggu RabbitMQ siap..."
  local i
  for i in $(seq 1 30); do
    rabbitmq-diagnostics -q ping >/dev/null 2>&1 && break
    sleep 2
  done
  rabbitmq-diagnostics -q ping
  echo "==> Selesai (Erlang + RabbitMQ)"
}

# ── 3.4 User RabbitMQ: peoplebot administrator, guest dihapus ────────────
sec_rabbitmq_users() {
  # Cookie Erlang ada di /var/lib/rabbitmq; arahkan HOME agar rabbitmqctl
  # membaca cookie milik node.
  export HOME=/var/lib/rabbitmq

  echo "==> Buat user peoplebot/peoplebot (administrator, akses penuh semua vhost)..."
  if rabbitmqctl list_users | grep -qw peoplebot; then
    rabbitmqctl change_password peoplebot peoplebot
  else
    rabbitmqctl add_user peoplebot peoplebot
  fi
  rabbitmqctl set_user_tags peoplebot administrator
  local vhost
  for vhost in $(rabbitmqctl list_vhosts | tail -n +2); do
    rabbitmqctl set_permissions -p "$vhost" peoplebot ".*" ".*" ".*"
  done

  echo "==> Hapus user guest..."
  rabbitmqctl delete_user guest || true

  echo "==> Users akhir:"
  rabbitmqctl list_users
  echo "==> Selesai (peoplebot administrator, guest dihapus)"
}

# ── 3.5 ROS Noetic (source build; bisa memakan waktu sangat lama) ────────
# - ROS 2 resmi (binaries) umumnya amd64/arm64, bukan i386.
# - ROS Noetic (ROS 1) juga tidak resmi untuk Debian 12 i386.
# - Jalur paling realistis i386: build ROS 1 Noetic dari source (catkin).
sec_ros() {
  local ros_ws="$PRIMARY_HOME/ros_catkin_ws"
  echo "User OS      : $PRIMARY_USER ($PRIMARY_HOME)"
  echo "ROS workspace: $ros_ws"

  echo "==> Cek arsitektur..."
  local arch
  arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  echo "Arsitektur: $arch"

  apt-get clean
  apt-get update
  apt-get install -y cmake || true
  apt-get install -y \
    build-essential cmake git wget curl python3 python3-pip python3-venv python3-rosinstall-generator \
    libboost-all-dev libtinyxml2-dev liblz4-dev libbz2-dev libconsole-bridge-dev \
    libgpgme-dev libpoco-dev libeigen3-dev || true

  # setuptools <81 karena vcstool memakai pkg_resources (dihapus di >=81).
  python3 -m pip install --upgrade pip 'setuptools<81' wheel --no-cache-dir || true
  python3 -m pip install -U rosdep rosinstall_generator vcstool catkin_tools --no-cache-dir || true

  if [ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]; then
    rosdep init || true
  fi
  rosdep update || true

  echo "==> Membuat workspace ROS Noetic (source build, i386)..."
  mkdir -p "$ros_ws"
  if [ "$(id -u)" -eq 0 ]; then
    chown -R "$(id -un)":"$(id -gn)" "$ros_ws" 2>/dev/null || true
  fi
  chmod -R u+rwX "$ros_ws" 2>/dev/null || true
  cd "$ros_ws"

  rm -f "$ros_ws/noetic-desktop.rosinstall"
  rosinstall_generator desktop --rosdistro noetic --deps --tar > "$ros_ws/noetic-desktop.rosinstall"
  mkdir -p src
  vcs import --input "$ros_ws/noetic-desktop.rosinstall" ./src

  echo "==> Install dependencies via rosdep..."
  rosdep install --from-paths ./src --ignore-packages-from-source --rosdistro noetic -y --os=debian:bookworm || true

  echo "==> Build..."
  catkin init || true
  catkin build --cmake-args=-DCMAKE_BUILD_TYPE=Release -DPYTHON_EXECUTABLE=/usr/bin/python3 || true

  echo "==> Siapkan service ROS (roscore)..."
  local ros_setup="$ros_ws/install_isolated/setup.bash"
  [ -f "$ros_setup" ] || ros_setup="$ros_ws/devel/setup.bash"
  [ -f "$ros_setup" ] || ros_setup="/opt/ros/noetic/setup.bash"
  if [ -f "$ros_setup" ]; then
    # shellcheck source=/dev/null
    source "$ros_setup"
  fi
  if ! bash -c 'exec 3<>/dev/tcp/127.0.0.1/11311' 2>/dev/null; then
    if [ "$PRIMARY_USER" != "root" ]; then
      su -s /bin/bash "$PRIMARY_USER" -c "source '$ros_setup' 2>/dev/null; nohup roscore >/tmp/roscore.log 2>&1 &" 2>/dev/null \
        || roscore > /tmp/roscore.log 2>&1 &
    else
      roscore > /tmp/roscore.log 2>&1 &
    fi
  fi
  sleep 8

  echo "==> Fix command-not-found (modul CommandNotFound tidak ditemukan)..."
  if [ -f /usr/lib/command-not-found ]; then
    python3 - <<'PYFIX'
path = '/usr/lib/command-not-found'
s = open(path).read()
old = "    from CommandNotFound.util import crash_guard"
new = (
    "    if '/usr/share/command-not-found' not in sys.path:\n"
    "        sys.path.insert(0, '/usr/share/command-not-found')\n"
    "    from CommandNotFound.util import crash_guard"
)
marker = "/usr/share/command-not-found' not in sys.path"
if marker not in s and old in s:
    open(path, 'w').write(s.replace(old, new, 1))
    print('patched /usr/lib/command-not-found')
else:
    print('skip (sudah ok / format berbeda)')
PYFIX
  fi

  echo "==> Buat skrip cek layanan ROS..."
  cat > /usr/local/bin/check-ros <<EOS
#!/bin/bash
# Cek layanan ROS (roscore) dan status ketersediaannya.
ROS_SETUP="$ros_ws/install_isolated/setup.bash"
if [ ! -f "\$ROS_SETUP" ]; then
  ROS_SETUP="$ros_ws/devel/setup.bash"
fi
if [ -f "\$ROS_SETUP" ]; then
  # shellcheck source=/dev/null
  source "\$ROS_SETUP" 2>/dev/null || true
elif [ -f /opt/ros/noetic/setup.bash ]; then
  source /opt/ros/noetic/setup.bash
fi
if bash -c 'exec 3<>/dev/tcp/127.0.0.1/11311'; then
  echo "ROS service (roscore) is running."
  rosnode list 2>/dev/null | head -5 || true
  exit 0
fi
echo "ROS service (roscore) is NOT running."
exit 1
EOS
  chmod +x /usr/local/bin/check-ros

  echo "==> Jalankan cek layanan ROS..."
  /usr/local/bin/check-ros && echo "ROS SERVICE OK" || echo "ROS SERVICE NOT RUNNING YET"

  if [ "$PRIMARY_USER" != "root" ]; then
    chown -R "$PRIMARY_USER:$PRIMARY_USER" "$ros_ws" 2>/dev/null || true
  fi

  echo "==> Selesai (jika build berhasil)"
  echo "Tambahkan ke shell:"
  echo "  source $ros_ws/install_isolated/setup.bash"
}

# ── 3.6 Ly sebagai login manager default ─────────────────────────────────
sec_ly() {
  apt-get clean
  apt-get install -y build-essential libpam0g-dev libxcb-xkb-dev libxcb1-dev git

  # Wallpaper, bootscreen Plymouth, dan background menu boot (GRUB) memakai
  # mode "cover": gambar diskalakan mengisi penuh layar pada resolusi layar
  # (rasio dijaga, crop tengah, tanpa repeat). Diambil dari server HTTP.
  # Tidak ada path user yang di-hardcode.
  if [ -n "${MEGABOT_HTTP:-}" ]; then
    local base tmp w h wp_src boot_src
    base="${MEGABOT_HTTP%/}"
    read -r w h <<<"$(detect_resolution)"
    echo "Resolusi layar: ${w}x${h} (mode cover)"
    # pilih sumber sesuai orientasi layar
    if [ "$w" -gt "$h" ]; then
      wp_src="wallpaper-16x9.png"; boot_src="bootscreen-16x9.png"
    else
      wp_src="wallpaper-4x3.png"; boot_src="bootscreen-4x3.png"
    fi
    tmp="$(mktemp -d)"

    # Wallpaper desktop (cover)
    if curl -fsSL "$base/assets/$wp_src" -o "$tmp/wp.png" 2>/dev/null; then
      mkdir -p /usr/share/backgrounds
      cover_image "$tmp/wp.png" /usr/share/backgrounds/megabot-wallpaper.png "$w" "$h"
      echo "wallpaper terpasang (cover ${w}x${h})"
    else
      echo "lewati wallpaper: $wp_src (tidak tersedia)"
    fi

    # Bootscreen Plymouth + background menu boot GRUB (cover)
    if curl -fsSL "$base/assets/$boot_src" -o "$tmp/boot.png" 2>/dev/null; then
      mkdir -p /usr/share/plymouth/themes
      cover_image "$tmp/boot.png" /usr/share/plymouth/themes/megabot-bootscreen.png "$w" "$h"
      echo "bootscreen terpasang (cover ${w}x${h})"

      if [ -f /etc/default/grub ]; then
        cp -f /usr/share/plymouth/themes/megabot-bootscreen.png /boot/grub/megabot-boot.png 2>/dev/null || true
        if grep -q '^GRUB_BACKGROUND=' /etc/default/grub; then
          sed -i 's|^GRUB_BACKGROUND=.*|GRUB_BACKGROUND="/boot/grub/megabot-boot.png"|' /etc/default/grub
        else
          printf '\nGRUB_BACKGROUND="/boot/grub/megabot-boot.png"\n' >> /etc/default/grub
        fi
        if grep -q '^GRUB_GFXMODE=' /etc/default/grub; then
          sed -i "s|^GRUB_GFXMODE=.*|GRUB_GFXMODE=${w}x${h}|" /etc/default/grub
        else
          printf 'GRUB_GFXMODE=%sx%s\n' "$w" "$h" >> /etc/default/grub
        fi
        command -v update-grub >/dev/null 2>&1 && update-grub >/dev/null 2>&1 || true
        echo "menu boot GRUB: background cover ${w}x${h}"
      fi
    else
      echo "lewati bootscreen: $boot_src (tidak tersedia)"
    fi

    rm -rf "$tmp"
  fi

  # hapus login manager sebelumnya (jika ada)
  local dm
  for dm in gdm3 gdm lightdm sddm lxdm xdm kdm slim nodm; do
    if dpkg-query -W -f='${Status}' "$dm" 2>/dev/null | grep -q "install ok installed"; then
      echo "Menghapus login manager lama: $dm"
      apt-get purge -y "$dm"
    fi
    systemctl disable "$dm.service" 2>/dev/null || true
  done
  rm -f /etc/systemd/system/display-manager.service
  # Ly berjalan di tty2 -> getty tty2 dimatikan
  systemctl disable getty@tty2.service 2>/dev/null || true

  # build Ly v0.6.0 (versi C terakhir; master butuh compiler Zig)
  local src=/usr/local/src/ly
  rm -rf "$src"
  git clone --recurse-submodules https://github.com/fairyglade/ly.git "$src"
  git -C "$src" checkout v0.6.0
  git -C "$src" submodule update --init --recursive
  make -C "$src"
  make -C "$src" install
  make -C "$src" installsystemd

  systemctl enable ly.service
  systemctl set-default graphical.target
  systemctl is-enabled ly.service
}

# ══════════════════════════════════════════════════════════════════════════
# 4. Tools GUI (semua berupa aplikasi desktop, kompatibel i386)
# ══════════════════════════════════════════════════════════════════════════

# Tambahkan user utama ke grup sistem (mis. dialout untuk perangkat serial).
add_user_group() {
  local grp="$1"
  getent group "$grp" >/dev/null 2>&1 || groupadd "$grp" 2>/dev/null || true
  if [ "$PRIMARY_USER" != "root" ] && getent passwd "$PRIMARY_USER" >/dev/null 2>&1; then
    usermod -aG "$grp" "$PRIMARY_USER" 2>/dev/null || true
  fi
}

# Tulis entri menu .desktop bila paket tidak menyediakannya sendiri.
write_desktop() {
  local file="$1" name="$2" comment="$3" exec="$4" icon="$5" cat="$6"
  if [ -f "$file" ]; then
    return 0
  fi
  cat > "$file" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Comment=$comment
Exec=$exec
Icon=$icon
Terminal=false
Categories=$cat
EOF
  chmod 0644 "$file"
}

# ── 4.1 Serial debugging: gtkterm + cutecom (GUI) ────────────────────────
sec_serial_tools() {
  apt-get update
  apt-get install -y gtkterm cutecom usbutils
  add_user_group dialout
  write_desktop /usr/share/applications/gtkterm.desktop \
    "GTKTerm (Serial Debug)" "Terminal serial berbasis GTK" \
    "gtkterm" "utilities-terminal" "Development;Utility;"
  write_desktop /usr/share/applications/cutecom.desktop \
    "CuteCom (Serial Debug)" "Terminal serial berbasis Qt" \
    "cutecom" "utilities-terminal" "Development;Utility;"
  command -v gtkterm >/dev/null 2>&1
  command -v cutecom >/dev/null 2>&1
  echo "terpasang: gtkterm + cutecom (GUI serial); $PRIMARY_USER -> grup dialout"
}

# ── 4.2 Arduino IDE (GUI, Java, i386) ────────────────────────────────────
sec_arduino() {
  apt-get update
  apt-get install -y arduino
  add_user_group dialout
  command -v arduino >/dev/null 2>&1 || { echo "Arduino IDE tidak ditemukan"; return 1; }
  write_desktop /usr/share/applications/arduino.desktop \
    "Arduino IDE" "Arduino IDE 1.8.x (i386, Java)" \
    "arduino" "applications-development" "Development;Electronics;"
  echo "terpasang: Arduino IDE ($(dpkg-query -W -f='${Version}' arduino 2>/dev/null || echo '?'))"
}

# ── 4.3 MQTT tools GUI (Tkinter + paho-mqtt) ─────────────────────────────
# Klien desktop: publish/subscribe MQTT. Secara default mengarah ke broker
# MQTT lokal (RabbitMQ plugin MQTT di port 1883) dengan user peoplebot.
sec_mqtt_tools() {
  apt-get update
  apt-get install -y python3 python3-tk python3-paho-mqtt mosquitto-clients

  cat > /usr/local/bin/megabot-mqtt <<'PY_MQTT'
#!/usr/bin/env python3
"""Megabot MQTT Client - klien MQTT GUI (desktop app, i386 friendly)."""
import queue
import sys
import tkinter as tk
from tkinter import ttk

try:
    import paho.mqtt.client as mqtt
except Exception as exc:  # pragma: no cover
    sys.stderr.write("paho-mqtt tidak tersedia: %s\n" % exc)
    sys.exit(1)


class MqttApp:
    def __init__(self, root):
        self.root = root
        self.q = queue.Queue()
        self.client = None
        self.connected = False

        root.title("Megabot MQTT Client")
        root.geometry("720x520")
        root.minsize(560, 400)

        conn = ttk.LabelFrame(root, text="Broker", padding=8)
        conn.pack(fill="x", padx=8, pady=6)
        self.host = tk.StringVar(value="localhost")
        self.port = tk.StringVar(value="1883")
        self.user = tk.StringVar(value="peoplebot")
        self.pw = tk.StringVar(value="peoplebot")
        fields = [("Host", self.host, 18, ""), ("Port", self.port, 7, ""),
                  ("User", self.user, 14, ""), ("Password", self.pw, 14, "*")]
        for i, (lbl, var, width, show) in enumerate(fields):
            ttk.Label(conn, text=lbl).grid(row=0, column=i * 2, sticky="w", padx=(6, 2))
            ttk.Entry(conn, textvariable=var, width=width, show=show).grid(
                row=0, column=i * 2 + 1, sticky="w")

        bar = ttk.Frame(root, padding=(8, 0))
        bar.pack(fill="x")
        ttk.Button(bar, text="Connect", command=self.connect).pack(side="left")
        ttk.Button(bar, text="Disconnect", command=self.disconnect).pack(side="left", padx=4)
        self.status = tk.StringVar(value="disconnected")
        ttk.Label(bar, textvariable=self.status).pack(side="right")

        op = ttk.LabelFrame(root, text="Topic / Payload", padding=8)
        op.pack(fill="x", padx=8, pady=6)
        self.topic = tk.StringVar(value="megabot/test")
        ttk.Label(op, text="Topic").grid(row=0, column=0, sticky="w")
        ttk.Entry(op, textvariable=self.topic).grid(row=0, column=1, sticky="ew")
        op.columnconfigure(1, weight=1)
        ttk.Button(op, text="Subscribe", command=self.subscribe).grid(row=0, column=2, padx=4)
        ttk.Button(op, text="Unsubscribe", command=self.unsubscribe).grid(row=0, column=3, padx=4)
        self.msg = tk.StringVar(value="hello from megabot")
        ttk.Label(op, text="Payload").grid(row=1, column=0, sticky="w", pady=(6, 0))
        ttk.Entry(op, textvariable=self.msg).grid(
            row=1, column=1, columnspan=3, sticky="ew", pady=(6, 0))
        ttk.Button(op, text="Publish", command=self.publish).grid(
            row=2, column=3, sticky="e", pady=(6, 0))

        logf = ttk.LabelFrame(root, text="Log", padding=4)
        logf.pack(fill="both", expand=True, padx=8, pady=6)
        self.text = tk.Text(logf, height=12, wrap="word")
        sb = ttk.Scrollbar(logf, command=self.text.yview)
        self.text.configure(yscrollcommand=sb.set)
        self.text.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")

        root.protocol("WM_DELETE_WINDOW", self.on_close)
        root.after(100, self.drain)

    def log(self, s):
        self.q.put(("log", str(s)))

    def status_async(self, s):
        self.q.put(("status", str(s)))

    def drain(self):
        try:
            while True:
                kind, val = self.q.get_nowait()
                if kind == "log":
                    self.text.insert("end", val + "\n")
                    self.text.see("end")
                else:
                    self.status.set(val)
        except queue.Empty:
            pass
        self.root.after(100, self.drain)

    @staticmethod
    def make_client():
        try:
            return mqtt.Client(mqtt.CallbackAPIVersion.VERSION1)
        except AttributeError:
            return mqtt.Client()

    def connect(self):
        if self.connected:
            return
        try:
            c = self.make_client()
            if self.user.get():
                c.username_pw_set(self.user.get(), self.pw.get())
            c.on_connect = self.on_connect
            c.on_disconnect = self.on_disconnect
            c.on_message = self.on_message
            c.connect(self.host.get(), int(self.port.get()), keepalive=30)
            c.loop_start()
            self.client = c
            self.status_async("connecting...")
        except Exception as exc:
            self.log("connect error: %s" % exc)

    def on_connect(self, client, userdata, flags, rc, *args):
        if rc == 0:
            self.connected = True
            self.status_async("connected")
            self.log("connected to %s:%s" % (self.host.get(), self.port.get()))
        else:
            self.status_async("connect failed rc=%s" % rc)
            self.log("connect refused rc=%s" % rc)

    def on_disconnect(self, client, userdata, rc, *args):
        self.connected = False
        self.status_async("disconnected")
        self.log("disconnected (rc=%s)" % rc)

    def on_message(self, client, userdata, msg):
        try:
            payload = msg.payload.decode("utf-8", "replace")
        except Exception:
            payload = repr(msg.payload)
        self.log("[%s] %s" % (msg.topic, payload))

    def subscribe(self):
        if not self.client:
            self.log("not connected")
            return
        self.client.subscribe(self.topic.get())
        self.log("subscribe: %s" % self.topic.get())

    def unsubscribe(self):
        if not self.client:
            self.log("not connected")
            return
        self.client.unsubscribe(self.topic.get())
        self.log("unsubscribe: %s" % self.topic.get())

    def publish(self):
        if not self.client:
            self.log("not connected")
            return
        self.client.publish(self.topic.get(), self.msg.get())
        self.log("publish: %s <- %s" % (self.topic.get(), self.msg.get()))

    def disconnect(self):
        if self.client:
            try:
                self.client.loop_stop()
                self.client.disconnect()
            except Exception as exc:
                self.log("disconnect error: %s" % exc)
            self.client = None
        self.connected = False
        self.status_async("disconnected")

    def on_close(self):
        self.disconnect()
        self.root.destroy()


if __name__ == "__main__":
    root = tk.Tk()
    MqttApp(root)
    root.mainloop()
PY_MQTT
  chmod 0755 /usr/local/bin/megabot-mqtt

  write_desktop /usr/share/applications/megabot-mqtt.desktop \
    "Megabot MQTT Client" "Klien MQTT GUI (publish/subscribe)" \
    "/usr/local/bin/megabot-mqtt" "applications-internet" "Development;Network;"

  python3 -c 'import paho.mqtt.client'
  python3 -c 'import ast; ast.parse(open("/usr/local/bin/megabot-mqtt").read())'
  echo "terpasang: Megabot MQTT Client (GUI) + mosquitto-clients"
}

# ── 4.4 AMQP tools GUI (Tkinter + pika) ──────────────────────────────────
# Klien desktop RabbitMQ/AMQP: declare queue, publish, consume. Default ke
# RabbitMQ lokal user peoplebot/peoplebot (lihat langkah 3.4).
sec_amqp_tools() {
  apt-get update
  apt-get install -y python3 python3-tk python3-pika amqp-tools

  cat > /usr/local/bin/megabot-amqp <<'PY_AMQP'
#!/usr/bin/env python3
"""Megabot AMQP Client - klien RabbitMQ/AMQP GUI (desktop app, i386)."""
import queue
import sys
import threading
import tkinter as tk
from tkinter import ttk

try:
    import pika
except Exception as exc:  # pragma: no cover
    sys.stderr.write("pika tidak tersedia: %s\n" % exc)
    sys.exit(1)


class AmqpApp:
    def __init__(self, root):
        self.root = root
        self.q = queue.Queue()
        self.stop_evt = threading.Event()
        self.worker = None

        root.title("Megabot AMQP Client")
        root.geometry("760x540")
        root.minsize(600, 420)

        conn = ttk.LabelFrame(root, text="RabbitMQ / AMQP", padding=8)
        conn.pack(fill="x", padx=8, pady=6)
        self.host = tk.StringVar(value="localhost")
        self.port = tk.StringVar(value="5672")
        self.vhost = tk.StringVar(value="/")
        self.user = tk.StringVar(value="peoplebot")
        self.pw = tk.StringVar(value="peoplebot")
        fields = [("Host", self.host, 16, ""), ("Port", self.port, 7, ""),
                  ("VHost", self.vhost, 8, ""), ("User", self.user, 12, ""),
                  ("Password", self.pw, 12, "*")]
        for i, (lbl, var, width, show) in enumerate(fields):
            ttk.Label(conn, text=lbl).grid(row=0, column=i, sticky="w", padx=(4, 2))
            ttk.Entry(conn, textvariable=var, width=width, show=show).grid(
                row=1, column=i, sticky="w", padx=(4, 2))

        qf = ttk.LabelFrame(root, text="Queue / Payload", padding=8)
        qf.pack(fill="x", padx=8, pady=6)
        self.queue_name = tk.StringVar(value="megabot")
        ttk.Label(qf, text="Queue").grid(row=0, column=0, sticky="w")
        ttk.Entry(qf, textvariable=self.queue_name).grid(row=0, column=1, sticky="ew")
        qf.columnconfigure(1, weight=1)
        ttk.Button(qf, text="Declare", command=self.declare).grid(row=0, column=2, padx=4)
        self.msg = tk.StringVar(value="hello from megabot")
        ttk.Label(qf, text="Payload").grid(row=1, column=0, sticky="w", pady=(6, 0))
        ttk.Entry(qf, textvariable=self.msg).grid(
            row=1, column=1, columnspan=2, sticky="ew", pady=(6, 0))
        ttk.Button(qf, text="Publish", command=self.publish).grid(
            row=2, column=2, sticky="e", pady=(6, 0))

        bar = ttk.Frame(root, padding=(8, 0))
        bar.pack(fill="x")
        ttk.Button(bar, text="Consume", command=self.consume).pack(side="left")
        ttk.Button(bar, text="Stop", command=self.stop).pack(side="left", padx=4)
        self.status = tk.StringVar(value="idle")
        ttk.Label(bar, textvariable=self.status).pack(side="right")

        logf = ttk.LabelFrame(root, text="Log", padding=4)
        logf.pack(fill="both", expand=True, padx=8, pady=6)
        self.text = tk.Text(logf, height=12, wrap="word")
        sb = ttk.Scrollbar(logf, command=self.text.yview)
        self.text.configure(yscrollcommand=sb.set)
        self.text.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")

        root.protocol("WM_DELETE_WINDOW", self.on_close)
        root.after(100, self.drain)

    def log(self, s):
        self.q.put(("log", str(s)))

    def status_async(self, s):
        self.q.put(("status", str(s)))

    def drain(self):
        try:
            while True:
                kind, val = self.q.get_nowait()
                if kind == "log":
                    self.text.insert("end", val + "\n")
                    self.text.see("end")
                else:
                    self.status.set(val)
        except queue.Empty:
            pass
        self.root.after(100, self.drain)

    def params(self):
        return pika.ConnectionParameters(
            host=self.host.get(),
            port=int(self.port.get()),
            virtual_host=self.vhost.get(),
            heartbeat=0,
            credentials=pika.PlainCredentials(self.user.get(), self.pw.get()))

    def declare(self):
        try:
            c = pika.BlockingConnection(self.params())
            ch = c.channel()
            ch.queue_declare(queue=self.queue_name.get(), durable=True)
            c.close()
            self.log("queue declared: %s" % self.queue_name.get())
        except Exception as exc:
            self.log("declare error: %s" % exc)

    def publish(self):
        try:
            c = pika.BlockingConnection(self.params())
            ch = c.channel()
            ch.queue_declare(queue=self.queue_name.get(), durable=True)
            ch.basic_publish(
                exchange="",
                routing_key=self.queue_name.get(),
                body=self.msg.get().encode("utf-8"),
                properties=pika.BasicProperties(content_type="text/plain"))
            c.close()
            self.log("publish: %s <- %s" % (self.queue_name.get(), self.msg.get()))
        except Exception as exc:
            self.log("publish error: %s" % exc)

    def consume(self):
        if self.worker and self.worker.is_alive():
            self.log("already consuming")
            return
        self.stop_evt.clear()
        self.status_async("consuming...")
        self.worker = threading.Thread(target=self._consume, daemon=True)
        self.worker.start()

    def _consume(self):
        qname = self.queue_name.get()
        try:
            c = pika.BlockingConnection(self.params())
            ch = c.channel()
            ch.queue_declare(queue=qname, durable=True)
            self.log("consuming %s ..." % qname)
            for method, props, body in ch.consume(
                    qname, inactivity_timeout=1, auto_ack=False):
                if self.stop_evt.is_set():
                    break
                if method is None:
                    continue
                self.log("[%s] %s" % (qname, body.decode("utf-8", "replace")))
                ch.basic_ack(method.delivery_tag)
            c.close()
        except Exception as exc:
            self.log("consume error: %s" % exc)
        finally:
            self.status_async("idle")
            self.log("consume stopped")

    def stop(self):
        self.stop_evt.set()
        self.log("stop requested")

    def on_close(self):
        self.stop_evt.set()
        self.root.destroy()


if __name__ == "__main__":
    root = tk.Tk()
    AmqpApp(root)
    root.mainloop()
PY_AMQP
  chmod 0755 /usr/local/bin/megabot-amqp

  write_desktop /usr/share/applications/megabot-amqp.desktop \
    "Megabot AMQP Client" "Klien RabbitMQ/AMQP GUI (publish/consume)" \
    "/usr/local/bin/megabot-amqp" "network-server" "Development;Network;"

  python3 -c 'import pika'
  python3 -c 'import ast; ast.parse(open("/usr/local/bin/megabot-amqp").read())'
  echo "terpasang: Megabot AMQP Client (GUI) + amqp-tools"
}

# ── 4.5 WebSocket tools GUI (Tkinter + websockets) ───────────────────────
# Klien desktop WebSocket (ws:// dan wss://) untuk kirim/terima pesan.
sec_websocket_tools() {
  apt-get update
  apt-get install -y python3 python3-tk python3-websockets

  cat > /usr/local/bin/megabot-websocket <<'PY_WS'
#!/usr/bin/env python3
"""Megabot WebSocket Client - klien WebSocket GUI (desktop app, i386)."""
import asyncio
import queue
import sys
import threading
import tkinter as tk
from tkinter import ttk

try:
    import websockets
except Exception as exc:  # pragma: no cover
    sys.stderr.write("python3-websockets tidak tersedia: %s\n" % exc)
    sys.exit(1)


class WsApp:
    def __init__(self, root):
        self.root = root
        self.q = queue.Queue()
        self.ws = None
        self.loop = asyncio.new_event_loop()
        self.thread = threading.Thread(target=self._run_loop, daemon=True)
        self.thread.start()

        root.title("Megabot WebSocket Client")
        root.geometry("720x520")
        root.minsize(560, 400)

        frm = ttk.LabelFrame(root, text="WebSocket", padding=8)
        frm.pack(fill="x", padx=8, pady=6)
        self.url = tk.StringVar(value="ws://localhost:9001")
        ttk.Label(frm, text="URL").grid(row=0, column=0, sticky="w")
        ttk.Entry(frm, textvariable=self.url).grid(row=0, column=1, sticky="ew")
        frm.columnconfigure(1, weight=1)

        bar = ttk.Frame(root, padding=(8, 0))
        bar.pack(fill="x")
        ttk.Button(bar, text="Connect", command=self.connect).pack(side="left")
        ttk.Button(bar, text="Disconnect", command=self.disconnect).pack(side="left", padx=4)
        self.status = tk.StringVar(value="disconnected")
        ttk.Label(bar, textvariable=self.status).pack(side="right")

        mf = ttk.LabelFrame(root, text="Message", padding=8)
        mf.pack(fill="x", padx=8, pady=6)
        self.msg = tk.StringVar(value="hello from megabot")
        ttk.Entry(mf, textvariable=self.msg).grid(row=0, column=0, sticky="ew")
        mf.columnconfigure(0, weight=1)
        ttk.Button(mf, text="Send", command=self.send).grid(row=0, column=1, padx=4)

        logf = ttk.LabelFrame(root, text="Log", padding=4)
        logf.pack(fill="both", expand=True, padx=8, pady=6)
        self.text = tk.Text(logf, height=12, wrap="word")
        sb = ttk.Scrollbar(logf, command=self.text.yview)
        self.text.configure(yscrollcommand=sb.set)
        self.text.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")

        root.protocol("WM_DELETE_WINDOW", self.on_close)
        root.after(100, self.drain)

    def _run_loop(self):
        asyncio.set_event_loop(self.loop)
        self.loop.run_forever()

    def submit(self, coro):
        return asyncio.run_coroutine_threadsafe(coro, self.loop)

    def log(self, s):
        self.q.put(("log", str(s)))

    def status_async(self, s):
        self.q.put(("status", str(s)))

    def drain(self):
        try:
            while True:
                kind, val = self.q.get_nowait()
                if kind == "log":
                    self.text.insert("end", val + "\n")
                    self.text.see("end")
                else:
                    self.status.set(val)
        except queue.Empty:
            pass
        self.root.after(100, self.drain)

    def connect(self):
        if self.ws is not None:
            return
        url = self.url.get().strip()
        self.status_async("connecting...")
        fut = self.submit(websockets.connect(url))
        fut.add_done_callback(self._connected)

    def _connected(self, fut):
        try:
            self.ws = fut.result()
            self.log("connected: %s" % self.url.get())
            self.status_async("connected")
            asyncio.run_coroutine_threadsafe(self._recv(), self.loop)
        except Exception as exc:
            self.ws = None
            self.log("connect error: %s" % exc)
            self.status_async("disconnected")

    async def _recv(self):
        try:
            async for message in self.ws:
                self.log("<- %s" % message)
        except Exception as exc:
            self.log("recv closed: %s" % exc)
        finally:
            self.ws = None
            self.status_async("disconnected")

    def send(self):
        if self.ws is None:
            self.log("not connected")
            return
        msg = self.msg.get()
        try:
            self.submit(self.ws.send(msg))
            self.log("-> %s" % msg)
        except Exception as exc:
            self.log("send error: %s" % exc)

    def disconnect(self):
        if self.ws is None:
            return
        try:
            self.submit(self.ws.close())
        except Exception as exc:
            self.log("disconnect error: %s" % exc)
        self.ws = None
        self.status_async("disconnected")

    def on_close(self):
        try:
            if self.ws is not None:
                self.submit(self.ws.close())
        except Exception:
            pass
        self.root.destroy()


if __name__ == "__main__":
    root = tk.Tk()
    WsApp(root)
    root.mainloop()
PY_WS
  chmod 0755 /usr/local/bin/megabot-websocket

  write_desktop /usr/share/applications/megabot-websocket.desktop \
    "Megabot WebSocket Client" "Klien WebSocket GUI (ws/wss)" \
    "/usr/local/bin/megabot-websocket" "network-transmit-receive" "Development;Network;"

  python3 -c 'import websockets'
  python3 -c 'import ast; ast.parse(open("/usr/local/bin/megabot-websocket").read())'
  echo "terpasang: Megabot WebSocket Client (GUI)"
}

# ── 4.6 Lite XL (GUI editor, build dari source karena tak ada binary i386) ─
# v2.1.7 = rilis terakhir yang memakai SDL2 (bookworm belum punya SDL3).
sec_litexl() {
  apt-get update
  apt-get install -y build-essential meson ninja-build pkg-config git \
    libsdl2-dev libfreetype-dev libpcre2-dev liblua5.4-dev

  local src=/usr/local/src/lite-xl
  rm -rf "$src"
  git clone --depth 1 --branch v2.1.7 https://github.com/lite-xl/lite-xl.git "$src"
  (
    cd "$src"
    meson setup build --buildtype=release --prefix=/usr/local \
      -Duse_system_lua=true --wrap-mode=nodownload
    meson compile -C build
    meson install -C build
  )

  command -v lite-xl >/dev/null 2>&1 || { echo "lite-xl tidak terpasang"; return 1; }
  write_desktop /usr/share/applications/lite-xl.desktop \
    "Lite XL" "Editor teks ringan (GUI)" \
    "/usr/local/bin/lite-xl" "accessories-text-editor" "Utility;Development;TextEditor;"
  echo "terpasang: Lite XL $(lite-xl --version 2>/dev/null || echo '')"
}

# ── 4.7 Markdown reader (GUI: retext, fallback ghostwriter) ───────────────
sec_markdown_reader() {
  apt-get update
  if ! apt-get install -y retext; then
    echo "retext gagal; fallback: ghostwriter"
    apt-get install -y ghostwriter
  fi
  if command -v retext >/dev/null 2>&1; then
    write_desktop /usr/share/applications/megabot-markdown.desktop \
      "Markdown Reader" "Baca/tulis Markdown (retext)" \
      "retext %f" "accessories-text-editor" "Office;Utility;"
    echo "terpasang: retext (Markdown reader GUI)"
  elif command -v ghostwriter >/dev/null 2>&1; then
    write_desktop /usr/share/applications/megabot-markdown.desktop \
      "Markdown Reader" "Baca/tulis Markdown (ghostwriter)" \
      "ghostwriter %f" "accessories-text-editor" "Office;Utility;"
    echo "terpasang: ghostwriter (Markdown reader GUI)"
  else
    echo "Markdown reader tidak terpasang"
    return 1
  fi
}

# ══════════════════════════════════════════════════════════════════════════
# 5. Shortcut desktop untuk semua tools langkah 3 & 4
# ══════════════════════════════════════════════════════════════════════════
# Dijalankan paling akhir setelah seluruh instalasi selesai. Entri .desktop
# dari /usr/share/applications disalin ke folder Desktop user utama.

# Folder Desktop user (mengikuti xdg-user-dirs / locale).
user_desktop_dir() {
  local user="$1" home="$2" dir=""
  if command -v xdg-user-dirs-update >/dev/null 2>&1; then
    su -s /bin/sh "$user" -c 'xdg-user-dirs-update' >/dev/null 2>&1 || true
  fi
  if command -v xdg-user-dir >/dev/null 2>&1; then
    dir="$(su -s /bin/sh "$user" -c 'xdg-user-dir DESKTOP' 2>/dev/null || true)"
  fi
  case "$dir" in
    ''|"$home") dir="$home/Desktop" ;;
  esac
  printf '%s\n' "$dir"
}

# Salin satu entri .desktop ke Desktop dan tandai agar bisa dijalankan.
install_shortcut() {
  local src="$1" dir="$2" user="$3" base
  [ -f "$src" ] || { echo "lewati shortcut (tidak ada): $src"; return 0; }
  base="$(basename "$src")"
  install -m 0755 "$src" "$dir/$base"
  chown "$user:" "$dir/$base" 2>/dev/null || true
  if command -v gio >/dev/null 2>&1; then
    gio set "$dir/$base" metadata::trusted true >/dev/null 2>&1 || true
  fi
  echo "shortcut: $base"
}

# Buat shortcut untuk satu aplikasi (dipanggil satu per satu).
# Argumen: <label> <file.desktop> <folder-desktop>
shortcut_app() {
  local label="$1" src="$2" dir="$3"
  if [ ! -f "$src" ]; then
    echo "shortcut $label: dilewati (entri .desktop tidak ada)"
    return 0
  fi
  echo "shortcut $label:"
  install_shortcut "$src" "$dir" "$PRIMARY_USER"
}

sec_desktop_shortcuts() {
  local user="$PRIMARY_USER" home="$PRIMARY_HOME" dir f ros_setup=""

  if [ "$user" = "root" ] || [ ! -d "$home" ]; then
    echo "tidak ada user desktop (user=$user); shortcut dilewati"
    return 0
  fi

  dir="$(user_desktop_dir "$user" "$home")"
  mkdir -p "$dir"
  chown "$user:" "$dir" 2>/dev/null || true

  # Helper: buka URL di browser GUI default.
  cat > /usr/local/bin/megabot-open-url <<'EOS'
#!/bin/sh
# Buka URL di browser GUI default.
[ -n "${1:-}" ] || { echo "usage: megabot-open-url URL" >&2; exit 2; }
for b in xdg-open sensible-browser x-www-browser firefox-esr firefox chromium chromium-browser; do
  if command -v "$b" >/dev/null 2>&1; then
    exec "$b" "$1"
  fi
done
echo "Tidak ada browser GUI terpasang untuk membuka: $1" >&2
exit 1
EOS
  chmod 0755 /usr/local/bin/megabot-open-url

  # Helper: jalankan perintah di terminal GUI baru.
  cat > /usr/local/bin/megabot-run-in-terminal <<'EOS'
#!/bin/sh
# Jalankan perintah di terminal emulator GUI.
[ "$#" -gt 0 ] || set -- bash
for t in x-terminal-emulator qterminal lxterminal xfce4-terminal mate-terminal konsole gnome-terminal xterm; do
  command -v "$t" >/dev/null 2>&1 || continue
  case "$t" in
    gnome-terminal) exec "$t" -- "$@" ;;
    *)              exec "$t" -e "$@" ;;
  esac
done
echo "Tidak ada terminal emulator GUI terpasang" >&2
exit 1
EOS
  chmod 0755 /usr/local/bin/megabot-run-in-terminal

  # 3.1 Cockpit (konsol admin web)
  if dpkg-query -W -f='${Status}' cockpit 2>/dev/null | grep -q 'install ok installed'; then
    write_desktop /usr/share/applications/megabot-cockpit.desktop \
      "Cockpit (Web Admin)" "Konsol admin web Cockpit" \
      "/usr/local/bin/megabot-open-url http://localhost:9090" \
      "applications-system" "System;Network;"
  fi

  # 3.2 Python 2.7 (shell interaktif di terminal)
  if command -v python2 >/dev/null 2>&1; then
    write_desktop /usr/share/applications/megabot-python2.desktop \
      "Python 2.7" "Shell interaktif Python 2.7" \
      "/usr/local/bin/megabot-run-in-terminal python2" \
      "applications-development" "Development;Utility;"
  fi

  # 3.3 Erlang (shell interaktif di terminal)
  if command -v erl >/dev/null 2>&1; then
    write_desktop /usr/share/applications/megabot-erlang.desktop \
      "Erlang Shell" "Shell interaktif Erlang" \
      "/usr/local/bin/megabot-run-in-terminal erl" \
      "applications-development" "Development;"
  fi

  # 3.3 RabbitMQ Management (konsol web)
  if command -v rabbitmqctl >/dev/null 2>&1; then
    write_desktop /usr/share/applications/megabot-rabbitmq.desktop \
      "RabbitMQ Management" "Konsol web RabbitMQ" \
      "/usr/local/bin/megabot-open-url http://localhost:15672" \
      "network-server" "Development;Network;"
  fi

  # 3.5 ROS Noetic (shell dengan environment ROS)
  for f in "$home/ros_catkin_ws/install_isolated/setup.bash" \
           "$home/ros_catkin_ws/devel/setup.bash" \
           /opt/ros/noetic/setup.bash; do
    if [ -f "$f" ]; then ros_setup="$f"; break; fi
  done
  if [ -n "$ros_setup" ]; then
    cat > /usr/local/bin/megabot-ros-shell <<EOS
#!/bin/sh
# Buka shell dengan environment ROS Noetic.
exec /usr/local/bin/megabot-run-in-terminal bash -c 'source "$ros_setup" && exec bash'
EOS
    chmod 0755 /usr/local/bin/megabot-ros-shell
    write_desktop /usr/share/applications/megabot-ros.desktop \
      "ROS Noetic Shell" "Shell dengan environment ROS Noetic" \
      "/usr/local/bin/megabot-ros-shell" "applications-development" "Development;Science;"
  fi

  # Salin shortcut semua tools ke Desktop user, satu per aplikasi.
  echo "==> Shortcut aplikasi langkah 3 (satu per satu):"
  shortcut_app "Cockpit (Web Admin)"      /usr/share/applications/megabot-cockpit.desktop  "$dir"
  shortcut_app "Python 2.7"               /usr/share/applications/megabot-python2.desktop  "$dir"
  shortcut_app "Erlang Shell"             /usr/share/applications/megabot-erlang.desktop   "$dir"
  shortcut_app "RabbitMQ Management"      /usr/share/applications/megabot-rabbitmq.desktop "$dir"
  shortcut_app "ROS Noetic Shell"         /usr/share/applications/megabot-ros.desktop      "$dir"

  echo "==> Shortcut aplikasi langkah 4 (satu per satu):"
  shortcut_app "GTKTerm (Serial)"         /usr/share/applications/gtkterm.desktop         "$dir"
  shortcut_app "CuteCom (Serial)"         /usr/share/applications/cutecom.desktop         "$dir"
  shortcut_app "Arduino IDE"              /usr/share/applications/arduino.desktop         "$dir"
  shortcut_app "Megabot MQTT Client"      /usr/share/applications/megabot-mqtt.desktop    "$dir"
  shortcut_app "Megabot AMQP Client"      /usr/share/applications/megabot-amqp.desktop    "$dir"
  shortcut_app "Megabot WebSocket Client" /usr/share/applications/megabot-websocket.desktop "$dir"
  shortcut_app "Lite XL"                  /usr/share/applications/lite-xl.desktop        "$dir"
  shortcut_app "Markdown Reader"          /usr/share/applications/megabot-markdown.desktop "$dir"

  # Ly (3.6) dan konfigurasi user RabbitMQ (3.4) bukan aplikasi desktop,
  # jadi tidak dibuatkan shortcut.
  echo "shortcut desktop dibuat di: $dir"
  ls -1 "$dir"/*.desktop 2>/dev/null || true
}

main() {
  echo "Megabot OS post-install dimulai: $(date)"
  echo "Sistem     : $(cat /etc/debian_version 2>/dev/null || echo '?')"
  echo "Arsitektur : $(dpkg --print-architecture 2>/dev/null || echo '?')"
  echo "User utama : $PRIMARY_USER ($PRIMARY_HOME)"

  try "1. Tools dasar (ssh, sudo, curl, net-tools, traceroute)" sec_base_tools
  try "2. Desktop LXQt"                                       sec_lxqt
  try "3.1 Cockpit"                                          sec_cockpit
  try "3.2 Python 2.7 (python2)"                             sec_python2
  try "3.3 Erlang + RabbitMQ + semua plugin"                 sec_rabbitmq
  try "3.4 User RabbitMQ (peoplebot admin, guest dihapus)"   sec_rabbitmq_users
  try "3.5 ROS Noetic (source build, bisa lama)"             sec_ros
  try "3.6 Ly login manager"                                 sec_ly
  try "4.1 Serial debugging (gtkterm + cutecom)"             sec_serial_tools
  try "4.2 Arduino IDE (GUI)"                                sec_arduino
  try "4.3 MQTT tools (GUI client)"                          sec_mqtt_tools
  try "4.4 AMQP tools (GUI client)"                          sec_amqp_tools
  try "4.5 WebSocket tools (GUI client)"                     sec_websocket_tools
  try "4.6 Lite XL (build source, SDL2)"                     sec_litexl
  try "4.7 Markdown reader (retext/ghostwriter)"             sec_markdown_reader
  try "5. Shortcut desktop (semua tools 3 & 4)"              sec_desktop_shortcuts

  echo
  echo "════════ Ringkasan post-install ════════"
  if [ "${#FAILED[@]}" -eq 0 ]; then
    echo "Semua langkah selesai OK."
  else
    echo "Langkah yang GAGAL: ${FAILED[*]:-tidak ada}"
    echo "Cek log di $LOG"
  fi
  echo "Log lengkap: $LOG"
  echo "Selesai: $(date)"
}

main 2>&1 | tee -a "$LOG"
