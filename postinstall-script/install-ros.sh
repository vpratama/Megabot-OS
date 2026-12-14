#!/usr/bin/env bash
# ── install-ros.sh ──────────────────────────────────────────────────────
# Lengkap installer ROS Noetic (ROS 1) untuk Debian 12 (bookworm) i386.
# Membangun dari source menggunakan Catkin, termasuk:
#   - metapackage ros-noetic-desktop (melalui rosinstall_generator)
#   - Catkin tools
#   - Semua dependency (boost, tinyxml2, lua, dll.)
#   - rosdep konfigurasi
#   - roscore service
#   - check-ros skrip bantu
#
# Catatan: ROS 2 binaries umumnya amd64/arm64. untuk i386, jalur ini:
# build ROS 1 Noetic dari source. Proses ini memakan waktu (beberapa menit
# hingga puluhan menit tergantung hardware).
set -uo pipefail

# Deteksi user utama & home (mirip postinstall.sh)
PRIMARY_USER="$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)"
[ -n "$PRIMARY_USER" ] || PRIMARY_USER=root
PRIMARY_HOME="$(getent passwd "$PRIMARY_USER" | cut -d: -f6)"
[ -n "$PRIMARY_HOME" ] || PRIMARY_HOME=/root

# Helper: write .desktop file jika belum ada
write_desktop() {
  local file="$1" name="$2" comment="$3" exec="$4" icon="$5" cat="$6"
  if [ -f "$file" ]; then
    echo "Desktop entry sudah ada: $file"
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
  echo "Desktop entry dibuat: $file"
}

# Main installation function
install_ros() {
  echo "=== Memulai instalasi ROS Noetic (source build, i386) ==="

  local ros_ws="$PRIMARY_HOME/ros_catkin_ws"
  echo "User OS      : $PRIMARY_USER ($PRIMARY_HOME)"
  echo "ROS workspace: $ros_ws"

  # Cek arsitektur
  local arch
  arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  echo "Arsitektur: $arch"

  # Pastikan kita root atau bisa write ke home user
  if [ "$(id -u)" -eq 0 ] && [ -n "$PRIMARY_HOME" ] && [ "$PRIMARY_HOME" != "/root" ]; then
    chown -R "$(id -un)":"$(id -gn)" "$PRIMARY_HOME" 2>/dev/null || true
  fi

  # Update dan instal dependensi sistem
  echo "=== Update apt dan instal dependensi sistem ==="
  apt-get clean
  apt-get update
  apt-get install -y cmake || true

  echo "Install build-essential dan tools utama..."
  apt-get install -y \
    build-essential cmake git wget curl python3 python3-pip python3-venv python3-rosinstall-generator \
    libboost-all-dev libtinyxml2-dev liblz4-dev libbz2-dev libconsole-bridge-dev \
    libgpgme-dev libpoco-dev libeigen3-dev || true

  # Setuptools < 81 (vcstool pakai pkg_resources yang dihapus di >= 81)
  echo "Upgrade pip dan instal setuptools < 81..."
  python3 -m pip install --upgrade pip 'setuptools<81' wheel --no-cache-dir --break-system-packages || true
  if python3 -m pip --version >/dev/null 2>&1; then
    python3 -m pip install -U rosdep rosinstall_generator vcstool catkin_tools --no-cache-dir --break-system-packages || true
  else
    echo "Pip tidak terinstall, melewati upgrade pip"
  fi

  # Init rosdep
  echo "Init rosdep..."
  if [ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]; then
    rosdep init || true
  fi
  rosdep update || true

  # Membuat workspace ROS Noetic
  echo "=== Membuat workspace ROS Noetic ==="
  mkdir -p "$ros_ws"
  cd "$ros_ws"

  rm -f "$ros_ws/noetic-desktop.rosinstall"
  rosinstall_generator desktop --rosdistro noetic --deps --tar > "$ros_ws/noetic-desktop.rosinstall"
  mkdir -p src
  vcs import --input "$ros_ws/noetic-desktop.rosinstall" ./src

  # Install dependency melalui rosdep
  echo "=== Install dependency via rosdep ==="
  rosdep install --from-paths ./src --ignore-packages-from-source --rosdistro noetic -y --os=debian:bookworm || true

  # Build dengan catkin
  echo "=== Build dengan catkin ==="
  catkin init || true
  catkin build --cmake-args=-DCMAKE_BUILD_TYPE=Release -DPYTHON_EXECUTABLE=/usr/bin/python3 || true

  # Siapkan roscore
  echo "=== Siapkan roservice (roscore) ==="
  local ros_setup="$ros_ws/install_isolated/setup.bash"
  [ -f "$ros_setup" ] || ros_setup="$ros_ws/devel/setup.bash"
  [ -f "$ros_setup" ] || ros_setup="/opt/ros/noetic/setup.bash"

  if [ -f "$ros_setup" ]; then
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

  # Tunggu roready
  sleep 8

  # Fix command-not-found
  echo "=== Fix command-not-found ==="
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

  # Buat skrip cek layanan ROS
  echo "=== Buat skrip cek ROS ==="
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

  # Jalankan cek layanan ROS
  echo "=== Jalankan cek ROS ==="
  /usr/local/bin/check-ros && echo "ROS SERVICE OK" || echo "ROS SERVICE NOT RUNNING YET"

  # Pastikan kepemilikan workspace benar
  if [ "$PRIMARY_USER" != "root" ]; then
    chown -R "$PRIMARY_USER:$PRIMARY_USER" "$ros_ws" 2>/dev/null || true
  fi

  # Buat desktop entry
  write_desktop /usr/share/applications/megabot-ros.desktop \
    "ROS Noetic Shell" "Shell dengan environment ROS Noetic" \
    "/usr/local/bin/megabot-ros-shell" "applications-development" "Development;Science;"

  echo "=== Selesai (jika build berhasil) ==="
  echo "Tambahkan ke shell:"
  echo "  source $ros_ws/install_isolated/setup.bash"
  echo "atau"
  echo "  source $ros_ws/devel/setup.bash"
}

# Jalankan jika dipanggil langsung atau melalui pipe (curl | bash)
# - BASH_SOURCE[0] = $0 ketika dijalankan sebagai file script
# - BASH_SOURCE[0] = kosong ketika dipiping dari curl
# - Kita menjalankan jika bukan source (cek file vs pipe)
if [ "${BASH_SOURCE[0]:-}" = "$0" ] || [ ! -t 0 ]; then
  install_ros
fi