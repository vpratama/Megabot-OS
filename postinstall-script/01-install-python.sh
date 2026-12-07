#!/usr/bin/env bash
set -euo pipefail

# Postinstall: Python 3.12 default (python/python3) + Python 2.7 (python2)
# Target: Debian 12 (bookworm) i386

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

echo "==> Update apt..."
$SUDO apt-get update

echo "==> Install Python 2.7 (python2)..."
$SUDO apt-get install -y python2 python2.7 || $SUDO apt-get install -y python2.7 || true
if command -v python2.7 >/dev/null 2>&1; then
  $SUDO update-alternatives --install /usr/bin/python2 python2 "$(command -v python2.7)" 10 || true
  $SUDO ln -sf "$(command -v python2.7)" /usr/bin/python2 || true
fi

echo "==> Install build deps for Python 3.12..."
$SUDO apt-get install -y build-essential wget curl ca-certificates \
  libssl-dev zlib1g-dev libncurses5-dev libncursesw5-dev libffi-dev \
  libreadline-dev libsqlite3-dev libbz2-dev liblzma-dev tk-dev uuid-dev xz-utils

PY312=""
if $SUDO apt-get install -y python3.12 python3.12-venv python3.12-dev 2>/dev/null; then
  PY312="$(command -v python3.12 || true)"
fi

if [ -z "$PY312" ]; then
  echo "==> Paket python3.12 tidak tersedia, build dari source..."
  cd /tmp
  PYVER="3.12.7"
  wget -q "https://www.python.org/ftp/python/${PYVER}/Python-${PYVER}.tgz"
  tar -xzf "Python-${PYVER}.tgz"
  cd "Python-${PYVER}"
  ./configure --enable-optimizations --prefix=/usr/local
  make -j"$(nproc)"
  $SUDO make altinstall
  PY312="/usr/local/bin/python3.12"
  cd /
  rm -rf "/tmp/Python-${PYVER}" "/tmp/Python-${PYVER}.tgz"
fi

echo "==> Set python/python3 default ke Python 3.12..."
if [ -n "$PY312" ] && [ -x "$PY312" ]; then
  $SUDO update-alternatives --install /usr/bin/python3 python3 "$PY312" 20 || true
  $SUDO update-alternatives --install /usr/bin/python python "$PY312" 20 || true
  $SUDO ln -sf "$PY312" /usr/local/bin/python3
  $SUDO ln -sf "$PY312" /usr/local/bin/python
fi

echo "==> Install pip untuk Python 3.12..."
if ! command -v pip3 >/dev/null 2>&1; then
  curl -sS https://bootstrap.pypa.io/get-pip.py | $SUDO "$PY312"
fi

echo "==> Selesai"
echo "python  : $(python --version 2>&1 || true)"
echo "python3 : $(python3 --version 2>&1 || true)"
echo "python2 : $(python2 --version 2>&1 || true)"
