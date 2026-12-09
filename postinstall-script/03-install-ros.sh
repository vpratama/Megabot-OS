#!/usr/bin/env bash
set -euo pipefail

# Postinstall: ROS (usaha versi terbaru yang kompatibel dengan Debian 12 i386)
# Catatan penting:
# - ROS 2 resmi (binaries) umumnya amd64/arm64, bukan i386.
# - ROS Noetic (ROS 1) juga tidak resmi untuk Debian 12 i386.
# Script ini mencoba jalur paling realistis untuk i386: build ROS 1 Noetic dari source (catkin)
# pada Debian 12 i386. Ini berat dan bisa memakan waktu lama.

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

echo "==> Cek arsitektur..."
ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
echo "Arsitektur: $ARCH"

$SUDO apt-get update
$SUDO apt-get install -y \
  build-essential cmake git wget curl python3 python3-pip python3-venv python3-rosinstall-generator \
  libboost-all-dev libtinyxml2-dev liblz4-dev libbz2-dev libconsole-bridge-dev \
  libgpgme-dev libpoco-dev libeigen3-dev || true

# Fallback jika paket rosdep generator/vcstool tidak ada di repo.
# Catatan: setuptools dipatok <81 karena vcstool memakai pkg_resources yang sudah
# dihapus pada setuptools >= 81 (menyebabkan vcs import gagal: No module named pkg_resources).
$SUDO python3 -m pip install --upgrade pip 'setuptools<81' wheel || true
$SUDO python3 -m pip install -U rosdep rosinstall_generator vcstool catkin_tools || true

if [ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]; then
  $SUDO rosdep init || true
fi
rosdep update || true

echo "==> Membuat workspace ROS Noetic (source build, i386)..."
mkdir -p ~/ros_catkin_ws
cd ~/ros_catkin_ws

# Desktop-full sering gagal di i386/Debian 12; gunakan desktop (lebih realistis) lalu bisa tambah paket.
rosinstall_generator desktop --rosdistro noetic --deps --tar > noetic-desktop.rosinstall
mkdir -p src
vcs import --input noetic-desktop.rosinstall ./src || true

echo "==> Install dependencies via rosdep..."
rosdep install --from-paths ./src --ignore-packages-from-source --rosdistro noetic -y --os=debian:bookworm || true

echo "==> Build..."
$SUDO catkin init || true
cd ~/ros_catkin_ws
$SUDO catkin build --cmake-args=-DCMAKE_BUILD_TYPE=Release -DPYTHON_EXECUTABLE=/usr/bin/python3 || true

echo "==> Selesai (jika build berhasil)"
echo "Tambahkan ke shell:"
echo "  source ~/ros_catkin_ws/install_isolated/setup.bash"
