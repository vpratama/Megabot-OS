#!/usr/bin/env bash
set -euo pipefail

# Postinstall: Python 3.12 default (python/python3) + Python 2.7 (python2)
# Target: Debian 12 (bookworm) i386
#
# Catatan penting soal apt_pkg:
# Debian 12 memakai Python 3.11 sebagai python3 sistem. Modul apt_pkg
# (paket python3-apt) hanya ada untuk Python 3.11 itu. Jika /usr/bin/python3
# diarahkan ke Python 3.12 custom (source build), hook command-not-found/APT
# akan error: "No module named 'apt_pkg'".
# Solusi: python/python3 -> 3.12 lewat /usr/local/bin (PATH Debian menaruh
# /usr/local/bin sebelum /usr/bin), sedangkan /usr/bin/python3 tetap 3.11.

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

echo "==> Update apt..."
$SUDO apt-get update

echo "==> Install build deps (Python 2.7/3.12)..."
$SUDO apt-get install -y build-essential wget curl ca-certificates \
  libssl-dev zlib1g-dev libncurses5-dev libncursesw5-dev libffi-dev \
  libreadline-dev libsqlite3-dev libbz2-dev liblzma-dev tk-dev uuid-dev xz-utils

# ---------------------------------------------------------------------------
# Python 3.12
# ---------------------------------------------------------------------------
PY312=""
# Pakai instalasi yang sudah ada supaya tidak build ulang.
for c in /usr/local/bin/python3.12 python3.12; do
  if [ -x "$c" ] || command -v "$c" >/dev/null 2>&1; then
    cand="$(command -v "$c" 2>/dev/null || echo "$c")"
    if "$cand" -c 'import sys; raise SystemExit(0 if sys.version_info[:2] == (3, 12) else 1)' >/dev/null 2>&1; then
      PY312="$cand"
      break
    fi
  fi
done

# Coba paket distro/backport dulu.
if [ -z "$PY312" ]; then
  if $SUDO apt-get install -y python3.12 python3.12-venv python3.12-dev 2>/dev/null; then
    PY312="$(command -v python3.12 || true)"
  fi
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

# ---------------------------------------------------------------------------
# Python 2.7
# ---------------------------------------------------------------------------
PY27=""
for c in /usr/local/bin/python2.7 /usr/bin/python2.7 /usr/local/bin/python2 /usr/bin/python2; do
  if [ -x "$c" ] && "$c" -c 'import sys; raise SystemExit(0 if sys.version_info[:2] == (2, 7) else 1)' >/dev/null 2>&1; then
    PY27="$c"
    break
  fi
done

if [ -z "$PY27" ]; then
  echo "==> Install Python 2.7 (python2)..."
  # Debian 12 tidak menyediakan paket python2.7, jadi ini biasanya gagal.
  $SUDO apt-get install -y python2 python2.7 2>/dev/null || \
    $SUDO apt-get install -y python2.7 2>/dev/null || true
  for c in /usr/bin/python2.7 /usr/bin/python2 /usr/local/bin/python2.7; do
    if [ -x "$c" ] && "$c" -c 'import sys; raise SystemExit(0 if sys.version_info[:2] == (2, 7) else 1)' >/dev/null 2>&1; then
      PY27="$c"
      break
    fi
  done
fi

if [ -z "$PY27" ]; then
  echo "==> Paket python2 tidak tersedia, build Python 2.7 dari source..."
  cd /tmp
  PY27VER="2.7.18"
  wget -q "https://www.python.org/ftp/python/${PY27VER}/Python-${PY27VER}.tgz"
  tar -xzf "Python-${PY27VER}.tgz"
  cd "Python-${PY27VER}"
  ./configure --prefix=/usr/local --with-ensurepip=no --enable-unicode=ucs4
  make -j"$(nproc)"
  $SUDO make altinstall
  PY27="/usr/local/bin/python2.7"
  cd /
  rm -rf "/tmp/Python-${PY27VER}" "/tmp/Python-${PY27VER}.tgz"
fi

# ---------------------------------------------------------------------------
# Pasang default: python/python3 -> 3.12, python2 -> 2.7
# ---------------------------------------------------------------------------
echo "==> Set default: python/python3 -> Python 3.12, python2 -> Python 2.7..."

if [ -n "$PY312" ] && [ -x "$PY312" ]; then
  # Jangan buat symlink ke dirinya sendiri bila PY312 sudah di lokasi tujuan.
  if [ "$(readlink -f "$PY312" 2>/dev/null || echo "$PY312")" != "/usr/local/bin/python3.12" ]; then
    $SUDO ln -sf "$PY312" /usr/local/bin/python3.12
  fi
  $SUDO ln -sf /usr/local/bin/python3.12 /usr/local/bin/python3
  $SUDO ln -sf /usr/local/bin/python3.12 /usr/local/bin/python
  # /usr/bin/python (bukan python3) boleh ikut 3.12.
  $SUDO update-alternatives --install /usr/bin/python python /usr/local/bin/python3.12 20 || true
  $SUDO update-alternatives --set python /usr/local/bin/python3.12 2>/dev/null || true
fi

if [ -n "$PY27" ] && [ -x "$PY27" ]; then
  if [ "$(readlink -f "$PY27" 2>/dev/null || echo "$PY27")" != "/usr/local/bin/python2.7" ]; then
    $SUDO ln -sf "$PY27" /usr/local/bin/python2.7
  fi
  $SUDO ln -sf /usr/local/bin/python2.7 /usr/local/bin/python2
  $SUDO ln -sf /usr/local/bin/python2.7 /usr/bin/python2
fi

# ---------------------------------------------------------------------------
# Jaga python3 sistem (3.11) & apt_pkg tetap sehat
# ---------------------------------------------------------------------------
# Pastikan python3-apt terpasang lebih dulu agar python3.11 punya modul apt_pkg.
$SUDO apt-get install -y python3-apt command-not-found 2>/dev/null || \
  $SUDO apt-get install -y python3-apt 2>/dev/null || true

SYS_PY3=""
for c in /usr/bin/python3.11 /usr/bin/python3.10 /usr/bin/python3.9; do
  [ -x "$c" ] || continue
  if "$c" -c "import apt_pkg" >/dev/null 2>&1; then
    SYS_PY3="$c"
    break
  fi
  [ -z "$SYS_PY3" ] && SYS_PY3="$c"
done

if [ -n "$SYS_PY3" ]; then
  # Pulihkan /usr/bin/python3 bila pernah ditimpa ke Python 3.12 custom.
  CUR_PY3="$(readlink -f /usr/bin/python3 2>/dev/null || true)"
  if [ "$CUR_PY3" != "$(readlink -f "$SYS_PY3")" ]; then
    $SUDO update-alternatives --remove-all python3 2>/dev/null || true
    $SUDO rm -f /usr/bin/python3
    $SUDO ln -sf "$(basename "$SYS_PY3")" /usr/bin/python3
  fi
  # Arahkan hook command-not-found ke python3 sistem yang punya apt_pkg.
  for f in /usr/lib/command-not-found /usr/share/command-not-found/cnf-update-db /usr/sbin/update-command-not-found; do
    if [ -f "$f" ]; then
      $SUDO sed -i "1s|^#!.*python3.*|#!$SYS_PY3|" "$f" 2>/dev/null || true
    fi
  done
fi

# ---------------------------------------------------------------------------
# pip untuk Python 3.12
# ---------------------------------------------------------------------------
echo "==> Install pip untuk Python 3.12..."
if [ -n "$PY312" ] && [ -x "$PY312" ]; then
  if ! /usr/local/bin/python3.12 -m pip --version >/dev/null 2>&1; then
    curl -sS https://bootstrap.pypa.io/get-pip.py | $SUDO /usr/local/bin/python3.12 || true
  fi
fi

echo "==> Pasang setuptools untuk Python 3.12..."
if [ -n "$PY312" ] && [ -x "$PY312" ]; then
  $SUDO /usr/local/bin/python3.12 -m pip install "setuptools<82" || true
fi

echo "==> Selesai"
echo "python   : $(python --version 2>&1 || true)"
echo "python3  : $(python3 --version 2>&1 || true)"
echo "python3.12: $(python3.12 --version 2>&1 || command -v python3.12 || true)"
echo "python2  : $(python2 --version 2>&1 || python2 -c 'import sys; print(sys.version)' 2>&1 || true)"
