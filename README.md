<p align="center">
  <img src="logo.png" alt="Megabot OS" width="260" />
</p>

# Megabot OS

Megabot OS adalah proyek **network boot (PXE) + post-install** berbasis **Debian 12 (bookworm) i386**, ditujukan untuk perangkat legacy BIOS (i686 / Pentium M, mis. PeopleBot).

Kondisi proyek saat ini:
- **Tidak ada proses build/remaster lagi.** ISO installer yang sudah jadi disimpan di `iso/os.iso` dan langsung disajikan lewat **TFTP (memdisk)** + **HTTP**.
- `netboot.sh` hanya menjalankan server (dnsmasq + HTTP) dan menyajikan ISO tersebut.
- Setup OS lengkap dilakukan oleh **satu** script `postinstall-script/postinstall.sh` yang dijalankan di sistem terpasang **via `curl ... | sudo bash`**.

## Struktur Proyek
```text
megabot-os/
├── logo.png
├── README.md
├── .gitignore
├── netboot.sh                 # server PXE/TFTP + HTTP (tanpa build)
├── assets/                    # splash, wallpaper, logo (disimpan di repo)
│   ├── bootscreen-16x9.png
│   ├── bootscreen-4x3.png
│   ├── wallpaper-16x9.png
│   ├── wallpaper-4x3.png
│   └── logo.png
├── iso/                       # ISO proyek (os.iso & clonedisk.iso disimpan)
│   ├── os.iso                 # ISO installer base (di-boot via memdisk)
│   └── clonedisk.iso          # opsional, menu Clone Disk
├── postinstall-script/
│   └── postinstall.sh         # langkah 1, 2, 3.1–3.6, 4.1–4.7, 5 (self-contained)
├── tftp/                      # RUNTIME: dibuat & diisi netboot.sh (di-ignore git)
│   ├── pxelinux.0             # diunduh dari paket pxelinux
│   ├── *.c32 / memdisk        # diunduh dari paket syslinux-common
│   ├── pxelinux.cfg/default   # di-generate netboot.sh
│   ├── splash.png             # di-generate dari assets/ (mode cover)
│   ├── boot.ipxe              # di-generate netboot.sh
│   └── os.iso / clonedisk.iso # disalin dari iso/
└── http/                      # RUNTIME: dibuat & diisi netboot.sh (di-ignore git)
    ├── installer/os.iso       # disalin dari iso/os.iso
    ├── postinstall-script/    # disalin dari postinstall-script/
    ├── assets/                # disalin dari assets/
    └── boot.ipxe              # di-generate netboot.sh
```

> Folder `workspace/`, `build.sh`, dan script `postinstall-script/0*.sh` lama sudah **tidak dipakai**. Aset berada di `assets/` di root; setup OS dilakukan oleh satu `postinstall-script/postinstall.sh`.
>
> Folder **`tftp/`** dan **`http/`** adalah folder runtime yang **di-ignore git**. Keduanya dibuat dan diisi otomatis oleh `netboot.sh`; semua bahan yang dibutuhkan berasal dari repo (`assets/`, `iso/`, `postinstall-script/`) atau diunduh dari paket Debian/Ubuntu (`pxelinux`, `syslinux-common`).


## Kebutuhan Host (Server Netboot)
- **Wajib**: `dnsmasq` (DHCP + TFTP), `python3` (HTTP server), `iproute2` (`ip`), `sudo`/root.
- **File boot PXE tidak perlu disiapkan manual.** Bila belum ada di host, `netboot.sh` mengunduh paket `pxelinux`, `syslinux-common`, dan `syslinux` (opsional) lewat `apt-get download`, mengekstraknya, lalu menyalin file boot ke `tftp/`. Bila cara itu gagal, script memasang paket lewat `apt-get install` sebagai fallback.
- **Opsional**: `iptables` (Internet Connection Sharing), ImageMagick/GraphicsMagick atau `python3-pil` (splash mode *cover*; tanpa itu splash disalin apa adanya).
- Koneksi internet hanya dibutuhkan saat file boot belum ada di `tftp/` (sekali saja; setelah itu menjadi cache).

Contoh instalasi paket (Debian/Ubuntu):
```bash
sudo apt update
sudo apt install -y dnsmasq python3 iproute2 iptables
# opsional, bila ingin file boot tersedia di host tanpa unduhan saat runtime:
sudo apt install -y pxelinux syslinux-common syslinux
```

## Menyiapkan ISO
`iso/os.iso` (installer base) dan `iso/clonedisk.iso` (opsional, menu Clone Disk) **disimpan di repo** — keduanya dikecualikan dari pola ignore `iso/*.iso`. File `.iso` lain di folder `iso/` akan diabaikan git. Tidak perlu build/remaster.

Bila memakai ISO lain, timpa `iso/os.iso` (atau set `ISO=/path/ke/file.iso` saat menjalankan `netboot.sh`).

## Menjalankan Netboot
```bash
chmod +x netboot.sh

# Mode netboot (DHCP + TFTP PXE + HTTP), default ISO: iso/os.iso
sudo ./netboot.sh netboot <interface>

# HTTP server saja (tanpa DHCP/TFTP)
sudo ./netboot.sh http <interface>
```

Variabel lingkungan yang sering dipakai:
```bash
# Pakai IP interface yang sudah ada (tidak flush/set IP)
KEEP_IP=1 sudo -E ./netboot.sh netboot <interface>

# Tentukan IP/range LAN sendiri
LAN_IP=192.168.254.1 DHCP_RANGE_START=192.168.254.50 DHCP_RANGE_END=192.168.254.150 \
  sudo -E ./netboot.sh netboot <interface>

# Matikan Internet Connection Sharing
ICS=0 sudo -E ./netboot.sh netboot <interface>

# Resolusi & splash menu PXE
MENU_W=1280 MENU_H=720 sudo -E ./netboot.sh netboot <interface>

# Lokasi ISO / folder runtime alternatif
ISO=/path/ke/os.iso CLONEDISK_ISO=/path/ke/clonedisk.iso \
  sudo -E ./netboot.sh netboot <interface>
```

| Variabel | Default | Keterangan |
|---|---|---|
| `HTTP_PORT` | `8080` | Port HTTP server |
| `MENU_W` / `MENU_H` | `1024` / `768` | Resolusi menu PXE & splash |
| `TFTP_ROOT` / `HTTP_ROOT` | `./tftp` / `./http` | Lokasi folder runtime |
| `ISO` / `CLONEDISK_ISO` | `iso/os.iso` / `iso/clonedisk.iso` | ISO yang disajikan |
| `DHCP_MODE` | `dhcp` | `dhcp` atau `proxy` |
| `LAN_IP` / `LAN_CIDR` | `192.168.254.1` / `24` | IP server netboot |
| `DHCP_RANGE_START` / `DHCP_RANGE_END` | `.50` / `.150` | Range DHCP |
| `KEEP_IP` | `0` | `1` = jangan ubah IP interface |
| `ICS` / `ICS_UPLINK` | `1` / auto | Internet Connection Sharing |

### Isi folder runtime `tftp/` dan `http/`
Kedua folder **tidak disimpan di git** dan selalu disiapkan ulang oleh `netboot.sh`:

- **`tftp/`** (TFTP server):
  - `pxelinux.0` — diunduh dari paket **`pxelinux`**.
  - `ldlinux.c32`, `libutil.c32`, `libcom32.c32`, `menu.c32`, `vesamenu.c32`, `chain.c32`, `memdisk` — diunduh dari paket **`syslinux-common`**.
  - `pxelinux.cfg/default`, `boot.ipxe`, `splash.png` — di-generate oleh `netboot.sh`.
  - `os.iso` / `clonedisk.iso` — disalin dari `iso/`.
- **`http/`** (HTTP server):
  - `installer/os.iso` — disalin dari `iso/os.iso`.
  - `postinstall-script/` — disalin dari `postinstall-script/`.
  - `assets/` — disalin dari `assets/`.
  - `boot.ipxe` — di-generate oleh `netboot.sh`.

Menghapus kedua folder aman; jalankan ulang `netboot.sh` dan file boot akan diunduh/disalin kembali (memerlukan internet bila `tftp/` kosong).

URL yang disajikan (mis. `IP=192.168.254.1`, port `8080`):
```text
http://192.168.254.1:8080/installer/os.iso
http://192.168.254.1:8080/postinstall-script/postinstall.sh
http://192.168.254.1:8080/assets/wallpaper-16x9.png
```
Hentikan dengan `Ctrl+C`. Folder `tftp/` tetap disimpan sebagai cache file boot; `http/` dibersihkan.

## Menu PXE
Menu PXELINUX (`tftp/pxelinux.cfg/default`) berisi:
1. **Install Base OS** — boot `iso/os.iso` via memdisk (default).
2. **Clone Disk** — boot `iso/clonedisk.iso` via memdisk (hanya muncul bila file ada).
3. **Boot to HDD/SSD** — chainload disk pertama via `chain.c32` (fallback `LOCALBOOT -1`).

Splash menu PXE memakai mode **cover**: gambar `assets/bootscreen-*.png` diskalakan mengisi penuh layar (rasio dijaga, di-crop tengah, **tanpa repeat/tile**) tepat pada resolusi menu. Sumber dipilih otomatis (16:9 vs 4:3) sesuai `MENU_W`/`MENU_H`. Default `MENU_W=1024 MENU_H=768`; bisa diubah:
```bash
MENU_W=1280 MENU_H=720 sudo -E ./netboot.sh netboot <interface>
```
Konversi memakai ImageMagick/GraphicsMagick bila ada, fallback ke Pillow (`python3-pil`).

## Post-Install (via curl)
Saat `netboot.sh` berjalan, `postinstall-script/` disajikan lewat HTTP. Jalankan di sistem target yang sudah terpasang dan terhubung ke jaringan host:

```bash
# Jalankan langsung sebagai root, tanpa menyimpan file
curl -fsSL http://<ip-host>:8080/postinstall-script/postinstall.sh | sudo bash

# (opsional) agar wallpaper/bootscreen ikut diambil dari server
MEGABOT_HTTP=http://<ip-host>:8080 \
  curl -fsSL http://<ip-host>:8080/postinstall-script/postinstall.sh | sudo bash
```

Karakteristik script:
- **Tidak ada user/sudo yang di-hardcode.** User OS dideteksi otomatis (user pertama `uid>=1000`), seluruh script berjalan sebagai root.
- Setiap langkah dibungkus `try()`; kegagalan satu langkah **tidak** menghentikan instalasi, hanya dicatat di ringkasan.
- Log: `/var/log/megabot-postinstall.log`.

Langkah yang dijalankan:
- **1 — Tools dasar**: `ssh`, `sudo`, `curl`, `net-tools`, `traceroute`.
- **2 — Desktop LXQt**: `task-lxqt-desktop` (fallback `lxqt` + `xserver-xorg`) + `htop` + `fastfetch`; `fastfetch` otomatis dijalankan saat user membuka terminal GUI (bash/zsh/fish). sddm diganti Ly di langkah 3.6.
- **3.1 — Cockpit**: web admin, socket di-enable.
- **3.2 — Python 2.7**: `python2` dari repo bullseye (i386).
- **3.3 — Erlang + RabbitMQ**: paket Debian bookworm i386, SEMUA plugin di-enable, service di-enable dan dijalankan; listener `0.0.0.0:5672` / `0.0.0.0:15672`.
- **3.4 — User RabbitMQ**: `peoplebot`/`peoplebot` = administrator (akses penuh semua vhost), user `guest` dihapus.
- **3.5 — ROS Noetic**: build dari source (catkin, varian desktop) untuk i386; menyiapkan `check-ros`.
- **3.6 — Ly login manager**: build Ly v0.6.0 dari source, jadikan DM default, hapus login manager lama. Wallpaper, bootscreen Plymouth, dan background **menu boot GRUB** memakai mode **cover** (isi penuh layar pada resolusi layar terdeteksi, rasio dijaga, crop tengah, tanpa repeat) — diambil dari `assets/` bila `MEGABOT_HTTP` di-set.
- **4.1 — Serial debugging**: `gtkterm` + `cutecom` (GUI), user utama ditambahkan ke grup `dialout`.
- **4.2 — Arduino IDE**: `arduino` 1.8.x (GUI, Java, i386), akses `dialout`.
- **4.3 — MQTT**: **Megabot MQTT Client** (GUI Tkinter + `paho-mqtt`) + `mosquitto-clients`.
- **4.4 — AMQP**: **Megabot AMQP Client** (GUI Tkinter + `pika`) + `amqp-tools`.
- **4.5 — WebSocket**: **Megabot WebSocket Client** (GUI Tkinter + `websockets`).
- **4.6 — Lite XL**: build source v2.1.7 (rilis terakhir berbasis SDL2) → `lite-xl` (GUI editor).
- **4.7 — Markdown reader**: `retext` (fallback `ghostwriter`), GUI.
- **5 — Shortcut desktop**: setelah semua langkah selesai, shortcut `.desktop` dibuat **satu per aplikasi** untuk seluruh tools langkah 3 & 4 di folder Desktop user utama (mengikuti `xdg-user-dirs`): Cockpit, Python 2.7, Erlang Shell, RabbitMQ Management, ROS Noetic Shell, GTKTerm, CuteCom, Arduino IDE, Megabot MQTT/AMQP/WebSocket Client, Lite XL, dan Markdown Reader. Ly dan konfigurasi user RabbitMQ bukan aplikasi desktop, jadi tidak dibuatkan shortcut.

## Catatan
- Target: BIOS legacy (i686 / Pentium M).
- Base: Debian 12 (bookworm) i386, ISO installer sudah jadi di `iso/os.iso`.
- `iso/*.iso` (kecuali `os.iso`/`clonedisk.iso`), folder `tftp/`, dan `http/` di-ignore oleh git (lihat `.gitignore`).
- Untuk VirtualBox pastikan NIC VM terhubung ke host-only/adapter yang sama dengan `netboot.sh`; bila iPXE menampilkan “Link status: Down”, cek kabel/NIC host-only (`vboxnet0`).
