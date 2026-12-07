#!/usr/bin/env bash
set -euo pipefail

# Postinstall: GUI tools
# arduino ide, lite xl, gitkraken, cutecom, mqtt explorer, queue peek, Modern Websocket Client

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

mkdir -p "$HOME/Apps" "$HOME/.local/bin"
$SUDO apt-get update
$SUDO apt-get install -y wget curl ca-certificates libgtk-3-0 libxss1 libnss3 libasound2 libgbm1 fuse libfuse2 python3 \
  cutecom || true

ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
echo "Arsitektur: $ARCH"

# Arduino IDE (coba AppImage; i386 mungkin butuh versi legacy)
echo "==> Arduino IDE..."
if [ "$ARCH" = "amd64" ] || [ "$ARCH" = "x86_64" ]; then
  ARDUINO_URL="https://downloads.arduino.cc/arduino-ide/arduino-ide_latest_Linux_64bit.AppImage"
  wget -q -O "$HOME/Apps/arduino-ide.AppImage" "$ARDUINO_URL" || true
  chmod +x "$HOME/Apps/arduino-ide.AppImage" || true
else
  echo "Arduino IDE terbaru umumnya tidak menyediakan i386. Coba Arduino IDE 1.8.x (legacy 32-bit) manual jika diperlukan."
  echo "Referensi: https://www.arduino.cc/en/software"
fi

# Lite XL (ambil release linux-x86_64; untuk i386 fallback build/source/repo tidak resmi)
echo "==> Lite XL..."
if [ "$ARCH" = "amd64" ] || [ "$ARCH" = "x86_64" ]; then
  LITEXL_URL=$(curl -fsSL https://api.github.com/repos/lite-xl/lite-xl/releases/latest | grep browser_download_url | grep 'x86_64-linux' | grep '.tar.gz' | head -n1 | cut -d '"' -f4 || true)
  if [ -n "$LITEXL_URL" ]; then
    wget -q -O /tmp/litexl.tar.gz "$LITEXL_URL"
    mkdir -p "$HOME/Apps/lite-xl"
    tar -xzf /tmp/litexl.tar.gz -C "$HOME/Apps/lite-xl" --strip-components=1 || true
  fi
else
  echo "Lite XL: binary i386 mungkin tidak tersedia di release resmi. Coba build source atau paket distro jika ada."
  echo "Referensi: https://github.com/lite-xl/lite-xl"
fi

# GitKraken (Electron, umumnya tidak ada i386)
echo "==> GitKraken..."
if [ "$ARCH" = "amd64" ] || [ "$ARCH" = "x86_64" ]; then
  wget -q -O /tmp/gitkraken.deb "https://release.gitkraken.com/linux/gitkraken-amd64.deb" || true
  $SUDO apt-get install -y /tmp/gitkraken.deb || $SUDO dpkg -i /tmp/gitkraken.deb || $SUDO apt-get -f install -y || true
else
  echo "GitKraken tidak mendukung i386 secara resmi."
fi

# CuteCom (tersedia di repo Debian)
echo "==> CuteCom..."
$SUDO apt-get install -y cutecom || true

# MQTT Explorer (Electron, biasanya amd64)
echo "==> MQTT Explorer..."
if [ "$ARCH" = "amd64" ] || [ "$ARCH" = "x86_64" ]; then
  MQTTXPL_URL=$(curl -fsSL https://api.github.com/repos/thomasnordquist/MQTT-Explorer/releases/latest | grep browser_download_url | grep AppImage | head -n1 | cut -d '"' -f4 || true)
  if [ -n "$MQTTXPL_URL" ]; then
    wget -q -O "$HOME/Apps/MQTT-Explorer.AppImage" "$MQTTXPL_URL"
    chmod +x "$HOME/Apps/MQTT-Explorer.AppImage"
  fi
else
  echo "MQTT Explorer umumnya tidak menyediakan build i386."
fi

# Queue Peek
echo "==> Queue Peek..."
echo "Queue Peek: rilis biner i386 tidak umum. Jika tersedia tarball/appimage untuk arsitektur ini, tambahkan URL ke script."
echo "Referensi: https://www.queuepeek.com/"

# Modern Websocket Client
echo "==> Modern Websocket Client..."
if [ "$ARCH" = "amd64" ] || [ "$ARCH" = "x86_64" ]; then
  MWC_URL=$(curl -fsSL https://api.github.com/repos/Haschtl/ModernWebsocketClient/releases/latest | grep browser_download_url | grep AppImage | head -n1 | cut -d '"' -f4 || true)
  if [ -n "$MWC_URL" ]; then
    wget -q -O "$HOME/Apps/ModernWebsocketClient.AppImage" "$MWC_URL"
    chmod +x "$HOME/Apps/ModernWebsocketClient.AppImage"
  fi
else
  echo "ModernWebsocketClient: build i386 mungkin tidak tersedia. Cek rilis GitHub."
  echo "Referensi: https://github.com/Haschtl/ModernWebsocketClient/releases"
fi

echo "==> Selesai (sebagian tool mungkin tidak tersedia untuk i386)."
