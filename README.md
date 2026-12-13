# Ubuntu Touch for Samsung Galaxy S20 FE (r8q)

Experimental **Ubuntu Touch 24.04-2.x** + **Halium 11** port for the Snapdragon
Samsung Galaxy S20 FE (`r8q`, SM-G780G / SM-G781B, SM8250 / kona), not the
Exynos variant (`r8s`).

Both `out/boot.img` and the complete `out/ubuntu.img` rootfs image build
end-to-end without requiring root privileges or loop devices. Hardware boot and
peripherals still require on-device testing against stock Android 11 (One UI
3.1) vendor firmware.

## Prerequisites on the Device

- Unlocked bootloader on a Snapdragon Galaxy S20 FE (`r8q`).
- Stock **Android 11 (One UI 3.1)** vendor firmware installed (matching Halium
  11).
- Custom recovery (TWRP for `r8q`) and a full backup (especially `efs`,
  `sec_efs`, `boot`, `dtbo`, `vbmeta`, and `data`).
- `vbmeta` verification disabled if required by your bootloader state.

## Building

Install the host build dependencies (tested on Ubuntu 24.04 x86_64; also works
on Ubuntu 22.04 x86_64):

```sh
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  android-sdk-libsparse-utils bc bison build-essential ca-certificates \
  clang-14 cpio curl e2fsprogs fakeroot flex git kmod libelf-dev libssl-dev \
  lld-14 llvm-14 openssl pigz python3 xz-utils zip zstd
```

Run a full build (`boot.img`, device adaptation tarball, `ubuntu.img` rootfs,
and the TWRP-flashable `ubports-r8q-installer.zip`):

```sh
./build.sh
```

### Build Outputs

- `out/ubports-r8q-installer.zip` — TWRP-flashable installer archive containing
  `META-INF/com/google/android/update-binary`, `setup.sh`, `boot.img`, and
  `data/rootfs.img.gz` (stored without ZIP64). Flashing it in TWRP extracts
  `/data/rootfs.img`, flashes `boot.img` to `boot`, runs `e2fsck -fy` and
  resizes `/data/rootfs.img` to `8G` (or full `/data` space if `.full_resize`
  is present), and creates the `/data/android-rootfs.img` symlink expected by
  the Halium `dynparts` initramfs.
- `out/boot.img` — 64 MiB Android boot image (header v2, board `SRPUB26A007`,
  `4096`-byte pages, `second_offset=0x00f00000`, `dtb_offset=0x01f00000`,
  `r8q.dtb`, Halium `dynparts` arm64 ramdisk, Linux `4.19.325` kernel, unsigned
  AVB hash footer verified with `avbtool.py`).
- `out/ubuntu.img` — 4 GiB ext4 Ubuntu Touch `24.04-2.x` rootfs (`4096`-byte
  blocks, without `metadata_csum` or `orphan_file` for Linux 4.19 and recovery
  compatibility, verified with `e2fsck -fn`) containing the `halium-11.0`
  arm64 GSI (`/var/lib/lxc/android/android-rootfs.img`), `r8q` kernel modules
  under `/usr/lib/modules/`, `r8q` systemd units/udev rules, `r8q.yaml`
  deviceinfo, and `/usr/share/halium-overlay/vendor/bin/vndservicemanager`.
- `out/device_r8q.tar.xz` (and `out/device_r8q_usrmerge.tar.xz` compatibility
  hardlink) — usrmerge device adaptation tarball.

### Build Options

```sh
./build.sh --boot-only           # Build only kernel, out/boot.img, and device tarball
./build.sh --rootfs-only         # Rebuild out/ubuntu.img from existing device tarball
./build.sh --installer-zip-only  # Package out/ubports-r8q-installer.zip from existing boot.img + ubuntu.img
./build.sh --no-installer-zip    # Skip building out/ubports-r8q-installer.zip
./build.sh --zstd                # Also emit compressed out/ubuntu.img.zst
./build.sh --sparse              # Also emit Android sparse out/system.img
./build.sh -b .build -o out      # Custom cache and output directories
./build.sh --fetch-tools-only    # Clone UBports adaptation build tools without building
```

`build.sh` fetches upstream
`ubports/porting/community-ports/halium-generic-adaptation-build-tools` (`main`
branch). `scripts/build-port.sh` compiles the pinned kernel
(`ben443/android_kernel_samsung_r8q_droidian`, branch `Halium-latest`, commit
`8f87aa3709273c6b14e8c44e20b486ae84efff1f`, defconfig
`vendor/samsung-rq8-halium_defconfig`) with Clang/LLVM 14, downloads the Halium
`dynparts` ramdisk, AVB/mkbootimg tools, Ubuntu Touch `24.04-2.x` arm64 rootfs,
and `halium-11.0` GSI, assembles `out/ubuntu.img` unprivileged via `fakeroot`
and `mke2fs -d`, and packages `out/ubports-r8q-installer.zip` via
`scripts/build-installer-zip.sh`.

## Installing on Hardware (TWRP Flashable Zip or Manual Userdata Layout)

The kernel command line omits `systempart=` so the Halium `dynparts` initramfs
maps `super` subpartitions (`vendor`, `product`, `odm`) while mounting
`/data/rootfs.img` (or `/data/ubuntu.img`) from `userdata`, avoiding
destructive changes to Samsung's `super` partition during bring-up.

### Option 1: Flash `out/ubports-r8q-installer.zip` in TWRP (Recommended)

1. Boot into TWRP on the `r8q` and make sure `/data` is decrypted and mounted
   (format `/data` if needed to remove FBE encryption).
2. Copy `out/ubports-r8q-installer.zip` to the device (or sideload via ADB):

   ```sh
   adb push out/ubports-r8q-installer.zip /tmp/ubports-r8q-installer.zip
   ```

3. In TWRP, tap **Install**, select `ubports-r8q-installer.zip`, and swipe to
   flash. The installer extracts `/data/rootfs.img`, flashes `boot.img` to
   `boot`, runs `e2fsck -fy` and expands `/data/rootfs.img` to 8 GiB, and
   creates `/data/android-rootfs.img -> /halium-system/var/lib/lxc/android/android-rootfs.img`.
4. Reboot. Devel builds set `ADBD_SECURE=0` in `/etc/default/adbd` to simplify
   USB ADB debugging during bring-up.

### Option 2: Manual `adb push` + `boot.img` Flash

1. Boot into TWRP on the `r8q` with `/data` decrypted and mounted.
2. Push the rootfs image to `/data/ubuntu.img`:

   ```sh
   adb push out/ubuntu.img /data/ubuntu.img
   ```

3. Flash `out/boot.img` to the `boot` partition via TWRP (**Install → Install
   Image → Boot**) or in Download Mode via Heimdall:

   ```sh
   heimdall flash --BOOT out/boot.img
   ```

4. Reboot.

## Device Overlays (Ubuntu Touch 24.04 Systemd)

All legacy 16.04 Upstart jobs have been replaced with Ubuntu Touch 24.04
systemd configuration under `overlay/system/`:

- `etc/systemd/system/r8q-touchscreen.service` (enabled in
  `graphical.target.wants`) — enables `/sys/class/sec/tsp/input/enabled` after
  `lxc-android-config.service` and `lightdm.service` start.
- `etc/default/repowerd` and
  `etc/systemd/system/repowerd.service.d/r8q-power-supply.conf` — switches
  `repowerd` to the `sysfs` backlight backend and hides `max77705-fuelgauge` /
  `sec-direct-charger` nodes when present.
- `etc/systemd/system/mount-android-partitions.service.d/r8q-ufshc-symlink.conf`
  — ensures `/dev/block/platform/soc/1d84000.ufshc/by-name` exists before
  `mount-android-partitions` runs.
- `etc/deviceinfo/devices/r8q.yaml` and `etc/ubuntu-touch-session.d/android.conf`
  — phone display/orientation/grid settings (`GridUnit: 21`, `WebkitDpr: 2`,
  `panel0-backlight`).
- `etc/udev/rules.d/70-android.rules` and `80-touchscreen.rules` — SM8250 /
  S20 FE device permissions and `sec_touchscreen` tagging.
- `usr/share/halium-overlay/vendor/bin/vndservicemanager` — automatically
  bind-mounted onto `/vendor/bin/vndservicemanager` by
  `mount-halium-overlay.service`.

## Uploaded Droidian Packages

The checked-in Droidian archives from
[Mathew Dennis's S20 FE adaptation](https://github.com/mathew-dennis/adaptation-samsung-s20fe)
(BSD-3-Clause) remain untouched for reference:

| Upload | Contents |
| --- | --- |
| `adaptation-samsung-s20fe-configs_0.0.1-1_arm64.deb` | Documentation only; no device configuration payload. |
| `adaptation-samsung-s20fe_0.0.1-1_arm64.deb` | Droidian systemd services, S20 FE udev rules, and Halium 13 vendor sensor/camera overrides. |
| `adaptation-samsung-s20fe-droidian-halium-13.deb` | Source ZIP archive (despite `.deb` extension) targeting Halium 13. |

Their `sec_touchscreen` enable workaround and S20 FE udev node additions
(`ashmem*`, `binderfs`, `dma_heap/*`, `hgsl`, `btfmslim`, SPI audio, `rawdump`)
are incorporated in Ubuntu Touch 24.04 systemd/udev form. The Halium 13
VINTF/camera/sensor vendor overrides and Droidian audio wrapper are not
installed automatically because this port targets Halium 11.
