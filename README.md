<p align="center">
  <img src="logo.png" alt="Megabot OS" width="260" />
</p>

# Megabot OS

Megabot OS adalah ISO live berbasis **Debian 12 (bookworm) i386** yang dibangun di atas **Debian netboot mini ISO**. Proyek ini ditujukan untuk perangkat legacy BIOS (i686 / Pentium M, contoh: PeopleBot) dengan fokus pada mode live ringan untuk **backup/clone disk (Rescuezilla)**.

## Struktur Proyek
- `logo.png` — logo proyek
- `build.sh` — script build ISO
- `netboot.sh` — script netboot/HTTP server
- `README.md` — dokumentasi
- `.gitignore`
- `iso/` — hasil build ISO
- `workspace/` — file kerja build (aset, cache, ekstrak, chroot, dll)
- `postinstall-script/` — script post-install

## Kebutuhan Host (Build/Netboot)
- `debootstrap`
- `xorriso`
- `mksquashfs` (`squashfs-tools`)
- `wget`
- `syslinux` / `pxelinux` (untuk netboot PXE)
- `dnsmasq` (untuk netboot PXE)
- `python3`
- Akses `sudo` / root

Contoh instalasi paket (Debian/Ubuntu):
```bash
sudo apt update
sudo apt install -y debootstrap xorriso squashfs-tools wget syslinux pxelinux dnsmasq python3
```

## Build ISO
```bash
chmod +x build.sh
sudo ./build.sh
```

Hasil ISO:
```text
iso/megabot-os-bookworm-i386.iso
```

## Menu Boot ISO
ISO memiliki 3 menu:
1. **Backup / Clone disk (Boot Live ISO)** — Live Debian minimal (Openbox) + Rescuezilla.
2. **Install Debian (CLI, low memory mode)** — Installer CLI Debian dari netboot mini ISO (`lowmem=1`).
3. **Boot to HDD/SSD** — Boot ke OS yang sudah ada di disk.

Catatan live:
- Login otomatis sebagai `root` dan masuk ke desktop Openbox (terminal dibuka otomatis, dengan `setxkbmap -option keypad:pointerkeys`).
- User/password: `root` / `megabot` (untuk login manual/SSH).
- SSH server (`sshd`) aktif untuk debug remote.
- Shortcut desktop: `Rescuezilla` dan `Terminal`.
- Resolusi GUI default memilih resolusi maksimum monitor (dengan preferensi >= 1366x768 bila tersedia).
- Driver grafis disertakan: Intel (`xserver-xorg-video-intel`, termasuk 852/855GM), VESA, dan FBDev (fallback). Untuk PeopleBot/855GM disertakan config Xorg VESA fallback (1024x768) bila KMS/i915 tidak tersedia.

## Netboot (PXE BIOS / iPXE)
`netboot.sh` menyiapkan server netboot:
- **PXE BIOS (PXELINUX)** untuk perangkat real BIOS.
- Client **iPXE** (termasuk VirtualBox iPXE ROM) diarahkan/chain ke **PXELINUX** agar menu/boot flow sama.

Mode:
- `netboot` — DHCP+TFTP PXE + HTTP (untuk boot live dari jaringan)
- `http` — HTTP server saja

Contoh pemakaian:
```bash
chmod +x netboot.sh

# Netboot (default ISO: iso/megabot-os-bookworm-i386.iso)
sudo ./netboot.sh netboot <interface>

# Netboot dengan ISO tertentu
sudo ./netboot.sh netboot <interface> /path/ke/megabot-os-bookworm-i386.iso

# HTTP server saja
sudo ./netboot.sh http <interface>
```

Catatan netboot:
- Default mode live netboot: **tanpa `toram`** (lebih aman untuk RAM kecil/460MB), filesystem live di-fetch via HTTP.
- Jika ingin memuat filesystem live ke RAM (butuh RAM besar): `TORAM=1 sudo -E ./netboot.sh netboot <interface> [iso]`.
- Menu PXE meniru menu ISO (Live / Install Debian / Boot to HDD/SSD).
- Hentikan dengan `Ctrl+C`.

## Setup & Menjalankan Post-Install Script (via curl)
Saat `netboot.sh` berjalan (mode `netboot` atau `http`), folder `postinstall-script/` disajikan lewat HTTP:

```text
http://<ip-host>:8080/postinstall-script/
```

Contoh dari mesin target (setelah boot/install OS dan punya koneksi jaringan ke host):

```bash
# 1) Unduh script
curl -fsSL -O http://<ip-host>:8080/postinstall-script/01-install-python.sh

# 2) (opsional) cek isi script
less 01-install-python.sh

# 3) Jalankan
chmod +x 01-install-python.sh
sudo ./01-install-python.sh
```

Jalankan langsung (tanpa simpan file):
```bash
curl -fsSL http://<ip-host>:8080/postinstall-script/01-install-python.sh | sudo bash
```

Script yang tersedia:
- `00-install-gui.sh` — GUI stack untuk OS terpasang (Debian 12 i386): IceWM + **Ly** sebagai login/display manager (tanpa LightDM; Ly dibangun dari source v0.6.0). Ly menyediakan pilihan session saat login (mis. `shell`/console atau IceWM/GUI). Termasuk Plymouth/bootscreen + wallpaper dari `workspace/assets`, tema IceWM IcePick, fastfetch saat **lxterminal** pertama dibuka (satu-satunya terminal GUI), shortcut desktop (Computer/Home/Terminal -> lxterminal), package manager (.deb/Flatpak), update/driver tools, `sshfs`, lalu Rescuezilla.
- `01-install-python.sh` — install Python 3.12 sebagai default (`python`/`python3`) + Python 2.7 (`python2`). Menjaga `/usr/bin/python3` sistem (Debian 3.11) agar modul `apt_pkg` tetap sehat; memasang pip untuk Python 3.12 dan `setuptools<82`.
- `02-install-erlang-rabbitmq.sh` — install Erlang + RabbitMQ (repo Debian 12 i386), enable plugin management, bind listener ke `0.0.0.0:5672` / `0.0.0.0:15672`, dan buat user `peoplebot`/`peoplebot` (tag `management`, permission penuh pada semua vhost).
- `03-install-ros.sh` — upaya install ROS Noetic dari source (catkin) untuk Debian 12 i386 (best effort, dijalankan sebagai root/tanpa `sudo`). Install `cmake` dulu, pakai pin `setuptools<81` (fix `pkg_resources`), perbaiki handler `command-not-found` (`CommandNotFound` path), siapkan workspace `$HOME/ros_catkin_ws` (perbaiki permission workspace lama), build `desktop` via catkin, lalu coba jalankan `roscore` dan sediakan cek `/usr/local/bin/check-ros`.
- `04-install-gui-tools.sh` — install GUI tools dengan pemilihan paket yang support i386. Pada i386: Arduino IDE **1.8.19** (linux32), Geany (pengganti Lite XL), `gitk`+`git-gui` (pengganti GitKraken), `mosquitto-clients` (pengganti MQTT Explorer), `python3-websocket-client` (pengganti Modern Websocket Client); Queue Peek dilewati (binary resmi hanya x86_64). Path amd64 tetap memakai paket/AppImage asli bila tersedia.
- `05-install-cockpit-ics.sh` — install Cockpit + konfigurasi Ethernet `192.168.254.1/24`, DHCP, dan ICS (WiFi -> Ethernet).

> Catatan: beberapa aplikasi upstream (terutama Electron/AppImage modern) tidak menyediakan binary i386 resmi. Script `04` sudah memilih pengganti yang support i386; script lain tetap best-effort sesuai ketersediaan paket Debian 12 i386.

## Catatan
- Target: BIOS legacy (i686 / Pentium M).
- Base: Debian netboot mini ISO (`bookworm` i386).
- Live ISO difokuskan untuk Rescuezilla; untuk setup OS lengkap jalankan script post-install sesuai kebutuhan.
