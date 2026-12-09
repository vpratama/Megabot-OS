#!/usr/bin/env bash
set -euo pipefail

# Postinstall: GUI tools
# arduino ide, lite xl, gitkraken, cutecom, mqtt explorer, queue peek, Modern Websocket Client
# NOTE: paket/tool dipilih agar mendukung arsitektur i386 (Debian 12).
# - Paket apt GUI + CLI (libgtk-3-0, libnss3, libasound2, libgbm1, libxss1, libfuse2, python3, python3-pip,
#   cutecom, mosquitto-clients) tersedia di Debian 12 i386.
# - Arduino IDE -> pakai Arduino IDE v1.8.19 (versi terakhir yang mendukung Linux i386) pada i386.
# - Lite XL -> diganti geany (editor) pada i386.
# - GitKraken -> diganti gitk + git-gui pada i386.
# - MQTT Explorer -> diganti mosquitto-clients (CLI MQTT) pada i386.
# - Modern Websocket Client -> diganti python websocket-client pada i386.
# - Queue Peek -> dilewati (binary x86_64 tidak support i386).

if [ "$(id -u)" -ne 0 ]; then
  SUDO=sudo
else
  SUDO=
fi

mkdir -p "$HOME/Apps" "$HOME/.local/bin"
$SUDO apt-get update

# Paket apt GUI + CLI yang tersedia di Debian 12 i386.
$SUDO apt-get install -y wget curl ca-certificates libgtk-3-0 libxss1 libnss3 libasound2 \
  libgbm1 libfuse2 python3 python3-pip cutecom mosquitto-clients || true

ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
echo "Arsitektur: $ARCH"

IS_AMD64=false
if [ "$ARCH" = "amd64" ] || [ "$ARCH" = "x86_64" ]; then
  IS_AMD64=true
fi

if [ "$IS_AMD64" = "true" ]; then
  # Arduino IDE (AppImage; x86_64)
  echo "==> Arduino IDE..."
  ARDUINO_URL="https://downloads.arduino.cc/arduino-ide/arduino-ide_latest_Linux_64bit.AppImage"
  wget -q -O "$HOME/Apps/arduino-ide.AppImage" "$ARDUINO_URL" || true
  chmod +x "$HOME/Apps/arduino-ide.AppImage" || true

  # Lite XL (ambil release linux-x86_64)
  echo "==> Lite XL..."
  LITEXL_URL=$(curl -fsSL https://api.github.com/repos/lite-xl/lite-xl/releases/latest | grep browser_download_url | grep 'x86_64-linux' | grep '.tar.gz' | head -n1 | cut -d '"' -f4 || true)
  if [ -n "$LITEXL_URL" ]; then
    wget -q -O /tmp/litexl.tar.gz "$LITEXL_URL"
    mkdir -p "$HOME/Apps/lite-xl"
    tar -xzf /tmp/litexl.tar.gz -C "$HOME/Apps/lite-xl" --strip-components=1 || true
  fi

  # GitKraken (Electron, amd64)
  echo "==> GitKraken..."
  wget -q -O /tmp/gitkraken.deb "https://release.gitkraken.com/linux/gitkraken-amd64.deb" || true
  $SUDO apt-get install -y /tmp/gitkraken.deb || $SUDO dpkg -i /tmp/gitkraken.deb || $SUDO apt-get -f install -y || true

  # MQTT Explorer (Electron, biasanya amd64)
  echo "==> MQTT Explorer..."
  MQTTXPL_URL=$(curl -fsSL https://api.github.com/repos/thomasnordquist/MQTT-Explorer/releases/latest | grep browser_download_url | grep AppImage | head -n1 | cut -d '"' -f4 || true)
  if [ -n "$MQTTXPL_URL" ]; then
    wget -q -O "$HOME/Apps/MQTT-Explorer.AppImage" "$MQTTXPL_URL"
    chmod +x "$HOME/Apps/MQTT-Explorer.AppImage"
  fi

  # Modern Websocket Client (Electron/AppImage)
  echo "==> Modern Websocket Client..."
  MWC_URL=$(curl -fsSL https://api.github.com/repos/Haschtl/ModernWebsocketClient/releases/latest | grep browser_download_url | grep AppImage | head -n1 | cut -d '"' -f4 || true)
  if [ -n "$MWC_URL" ]; then
    wget -q -O "$HOME/Apps/ModernWebsocketClient.AppImage" "$MWC_URL"
    chmod +x "$HOME/Apps/ModernWebsocketClient.AppImage"
  fi
else
  # Arsitektur i386: ganti tool yang tidak punya build i386 dengan yang mendukung i386.

  # Arduino IDE: pakai Arduino IDE v1.8.19 (binary linux32, support i386).
  echo "==> Arduino IDE... (pakai Arduino IDE v1.8.19 linux32/i386)"
  ARDUINO_URL="https://downloads.arduino.cc/arduino-1.8.19-linux32.tar.xz"
  wget -q -O /tmp/arduino-1.8.19-linux32.tar.xz "$ARDUINO_URL"
  mkdir -p "$HOME/Apps/arduino-ide"
  tar -xJf /tmp/arduino-1.8.19-linux32.tar.xz -C "$HOME/Apps/arduino-ide" --strip-components=1
  if [ -x "$HOME/Apps/arduino-ide/install.sh" ]; then
    (cd "$HOME/Apps/arduino-ide" && ./install.sh) || true
  fi
  ARDUINO_BIN="$HOME/Apps/arduino-ide/arduino"
  chmod +x "$ARDUINO_BIN" 2>/dev/null || true

  # Lite XL: binary Linux hanya x86_64 -> geany (editor) sebagai ganti.
  echo "==> Lite XL... (ganti dengan geany editor)"
  $SUDO apt-get install -y geany

  # GitKraken: Electron, tidak ada i386 -> gitk + git-gui sebagai ganti.
  echo "==> GitKraken... (ganti dengan gitk + git-gui)"
  $SUDO apt-get install -y gitk git-gui

  # MQTT Explorer: Electron, tidak ada i386 -> mosquitto-clients (CLI MQTT) sebagai ganti.
  echo "==> MQTT Explorer... (ganti dengan mosquitto-clients CLI MQTT)"
  $SUDO apt-get install -y mosquitto-clients || true

  # Modern Websocket Client: tidak ada build i386 -> python websocket-client sebagai ganti.
  echo "==> Modern Websocket Client... (ganti dengan python websocket-client)"
  $SUDO python3 -m pip install websocket-client || true
fi

echo "==> Selesai (tool x86_64/Electron tertentu dilewati pada arsitektur i386; diganti tool i386-supporting di atas)."
