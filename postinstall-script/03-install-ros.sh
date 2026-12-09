#!/usr/bin/env bash
set -euo pipefail

# Postinstall: ROS (usaha versi terbaru yang kompatibel dengan Debian 12 i386)
# Catatan penting:
# - ROS 2 resmi (binaries) umumnya amd64/arm64, bukan i386.
# - ROS Noetic (ROS 1) juga tidak resmi untuk Debian 12 i386.
# - Script ini mencoba jalur paling realistis untuk i386: build ROS 1 Noetic dari source (catkin)
#   pada Debian 12 i386. Ini berat dan bisa memakan waktu lama.


echo "==> Cek arsitektur..."
ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
echo "Arsitektur: $ARCH"

apt-get update
# Install cmake dulu (dibutuhkan untuk build ROS/catkin).
apt-get install -y cmake || true
# Semua package apt di bawah ini sudah terbukti tersedia untuk arsitektur i386 (Debian 12):
# build-essential, cmake, git, wget, curl, python3(+pip/venv), rosinstall-generator,
# libboost(-all)-dev, libtinyxml2/liblz4/libbz2(-dev), libconsole-bridge, libgpgme,
# libpoco, libeigen3.
apt-get install -y \
  build-essential cmake git wget curl python3 python3-pip python3-venv python3-rosinstall-generator \
  libboost-all-dev libtinyxml2-dev liblz4-dev libbz2-dev libconsole-bridge-dev \
  libgpgme-dev libpoco-dev libeigen3-dev || true

# Fallback jika paket rosdep generator/vcstool tidak ada di repo.
# Catatan: setuptools dipatok <81 karena vcstool memakai pkg_resources yang sudah
# dihapus pada setuptools >= 81 (menyebabkan vcs import gagal: No module named pkg_resources).
python3 -m pip install --upgrade pip 'setuptools<81' wheel || true
python3 -m pip install -U rosdep rosinstall_generator vcstool catkin_tools || true

if [ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]; then
  rosdep init || true
fi
rosdep update || true

echo "==> Membuat workspace ROS Noetic (source build, i386)..."
ROS_WS="${ROS_WS:-$HOME/ros_catkin_ws}"
mkdir -p "$ROS_WS"
# Perbaiki kepemilikan/permission bila workspace adalah sisa run sebelumnya
# (mis. root-owned) sehingga penulisan file .rosinstall tidak "Permission denied".
if [ "$(id -u)" -eq 0 ]; then
  chown -R "$(id -un)":"$(id -gn)" "$ROS_WS" 2>/dev/null || true
fi
chmod -R u+rwX "$ROS_WS" 2>/dev/null || true
cd "$ROS_WS"

# Install semua package ROS (variant desktop) lengkap:
# rosinstall_generator -> rosinstall -> vcs import -> rosdep install -> catkin build.
rm -f "$ROS_WS/noetic-desktop.rosinstall"
rosinstall_generator desktop --rosdistro noetic --deps --tar > "$ROS_WS/noetic-desktop.rosinstall"
mkdir -p src
vcs import --input "$ROS_WS/noetic-desktop.rosinstall" ./src

echo "==> Install dependencies via rosdep..."
rosdep install --from-paths ./src --ignore-packages-from-source --rosdistro noetic -y --os=debian:bookworm || true

echo "==> Build..."
catkin init || true
cd "$ROS_WS"
catkin build --cmake-args=-DCMAKE_BUILD_TYPE=Release -DPYTHON_EXECUTABLE=/usr/bin/python3 || true

echo "==> Jalankan service ROS (roscore)..."
# ROS 1 (Noetic): roscore adalah service utama ROS (master).
# Mulai roscore bila belum berjalan.
ROS_SETUP="/home/peoplebot/ros_catkin_ws/install_isolated/setup.bash"
if [ ! -f "$ROS_SETUP" ]; then
  ROS_SETUP="/home/peoplebot/ros_catkin_ws/devel/setup.bash"
fi
if [ ! -f "$ROS_SETUP" ]; then
  ROS_SETUP="/opt/ros/noetic/setup.bash"
fi
if [ -f "$ROS_SETUP" ]; then
  # shellcheck source=/dev/null
  source "$ROS_SETUP"
fi
if ! bash -c 'exec 3<>/dev/tcp/127.0.0.1/11311' 2>/dev/null; then
  roscore > /tmp/roscore.log 2>&1 &
fi
sleep 8

echo "==> Fix command-not-found (modul CommandNotFound tidak ditemukan)..."
# Handler /usr/lib/command-not-found mengimpor CommandNotFound dari
# /usr/share/command-not-found, tetapi path itu tidak ada di sys.path default.
# Akibatnya saat command (mis. rosnode) belum ada di PATH, muncul:
#   "No module named 'CommandNotFound'" (bukan pesan command-not-found yang benar).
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
cat > /usr/local/bin/check-ros <<'EOS'
#!/bin/bash
# Cek layanan ROS (roscore) dan status ketersediaannya.
ROS_SETUP="/home/peoplebot/ros_catkin_ws/install_isolated/setup.bash"
if [ ! -f "$ROS_SETUP" ]; then
  ROS_SETUP="/home/peoplebot/ros_catkin_ws/devel/setup.bash"
fi
if [ -f "$ROS_SETUP" ]; then
  # shellcheck source=/dev/null
  source "$ROS_SETUP" 2>/dev/null || true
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

echo "==> Selesai (jika build berhasil)"
echo "Tambahkan ke shell:"
echo "  source /home/peoplebot/ros_catkin_ws/install_isolated/setup.bash"
