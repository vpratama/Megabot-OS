#!/usr/bin/env bash
# ── Lite XL (GUI editor, build dari source karena tak ada binary i386) ──
# v2.1.7 = rilis terakhir yang memakai SDL2 (bookworm belum punya SDL3).
# Script ini dapat dipanggil secara mandiri maupun melalui postinstall.sh.

set -uo pipefail

sec_litexl() {
  echo "=== Memulai instalasi Lite XL (GUI editor, source build, SDL2) ==="

  # Instal dependensi compilasi
  echo "Install dependensi: build-essential meson ninja pkg-config git..."
  apt-get update
  apt-get install -y build-essential meson ninja-build pkg-config git \
    libsdl2-dev libfreetype-dev libpcre2-dev liblua5.4-dev

  # Clone lite-xl v2.1.7 (SDL2-based, kompatibel bookworm)
  local src=/usr/local/src/lite-xl
  echo "Clone lite-xl v2.1.7 dari GitHub..."
  rm -rf "$src"
  git clone --depth 1 --branch v2.1.7 https://github.com/lite-xl/lite-xl.git "$src"
  cd "$src"

  echo "Configure dengan meson (SDL2, sistem Lua)..."
  meson setup build --buildtype=release --prefix=/usr/local \
    -Duse_system_lua=true --wrap-mode=nodownload

  echo "Compile..."
  meson compile -C build

  echo "Install..."
  meson install -C build

  # Verifikasi
  if command -v lite-xl >/dev/null 2>&1; then
    echo "Lite XL terpasang berhasil."
    echo "Versi: $(lite-xl --version 2>/dev/null || echo 'unknown')"

    # Buat desktop entry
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
      # Set ownership to current user so desktop environment can read it
      if [ -n "$SUDO_USER" ]; then
        chown "$SUDO_USER:$SUDO_USER" "$file" 2>/dev/null || true
      elif [ -n "$USER" ]; then
        chown "$USER:$USER" "$file" 2>/dev/null || true
      fi
      echo "Desktop entry dibuat: $file"
    }

    write_desktop /usr/share/applications/lite-xl.desktop \
      "Lite XL" "Editor teks ringan (GUI)" \
      "/usr/local/bin/lite-xl" "text-editor" "Utility;Development;TextEditor;"

    echo "=== Lite XL selesai terpasang ==="
  else
    echo "Gagal: lite-xl tidak ditemukan setelah build."
    return 1
  fi
}

# Jalankan jika dipanggil langsung atau melalui pipe (curl | bash)
# - BASH_SOURCE[0] = $0 ketika dijalankan sebagai file script
# - BASH_SOURCE[0] = kosong ketika dipiping dari curl
# - Kita menjalankan jika bukan source (cek file vs pipe)
if [ "${BASH_SOURCE[0]:-}" = "$0" ] || [ ! -t 0 ]; then
  sec_litexl
fi