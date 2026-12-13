#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$(realpath -- "$0")")/.."
source ./deviceinfo

cache=.build
output=out
build_boot=true
build_rootfs=true
build_installer_zip=true
emit_sparse=false
emit_zstd=false

usage() {
    cat >&2 <<'EOF'
Usage: ./build.sh [options]
  -b <dir>              Cache / working directory (default: .build)
  -o <dir>              Output directory (default: out)
  --boot-only           Build only kernel, out/boot.img, and device tarball
  --rootfs-only         Build only out/ubuntu.img from existing device tarball
  --installer-zip-only  Build only out/ubports-r8q-installer.zip from existing boot.img + ubuntu.img
  --installer-zip       Include TWRP flashable out/ubports-r8q-installer.zip (default on full build)
  --no-installer-zip    Skip building out/ubports-r8q-installer.zip
  --sparse              Also write Android sparse out/system.img via img2simg
  --zstd                Also write compressed out/ubuntu.img.zst via zstd
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -b|-o)
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then
                echo "Missing path for $1" >&2
                exit 1
            fi
            if [ "$1" = -b ]; then cache=$2; else output=$2; fi
            shift 2
            ;;
        --boot-only)
            build_boot=true
            build_rootfs=false
            build_installer_zip=false
            shift
            ;;
        --rootfs-only)
            build_boot=false
            build_rootfs=true
            build_installer_zip=false
            shift
            ;;
        --installer-zip-only)
            build_boot=false
            build_rootfs=false
            build_installer_zip=true
            shift
            ;;
        --installer-zip)
            build_installer_zip=true
            shift
            ;;
        --no-installer-zip)
            build_installer_zip=false
            shift
            ;;
        --sparse)
            emit_sparse=true
            shift
            ;;
        --zstd)
            emit_zstd=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage
            exit 1
            ;;
    esac
done

require_cmd() {
    local tool
    for tool in "$@"; do
        if ! command -v "$tool" >/dev/null; then
            echo "Missing build dependency: $tool (see .gitlab-ci.yml)" >&2
            exit 1
        fi
    done
}

find_e2fsprogs_tool() {
    local name=$1 candidate
    for candidate in "/sbin/$name" "/usr/sbin/$name"; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    if command -v "$name" >/dev/null; then
        command -v "$name"
        return 0
    fi
    echo "Missing e2fsprogs tool: $name (install e2fsprogs)" >&2
    exit 1
}

download_cached() {
    local url=$1 dest=$2
    if [ -s "$dest" ]; then
        return 0
    fi
    mkdir -p "$(dirname -- "$dest")"
    curl --fail --location --retry 3 "$url" --output "$dest.download"
    mv -- "$dest.download" "$dest"
}

mkdir -p "$cache" "$output"
cache=$(realpath -- "$cache")
output=$(realpath -- "$output")

device_tarball="$output/device_${deviceinfo_codename}.tar.xz"

if $build_boot; then
    require_cmd clang-14 make git curl python3 bc bison flex cpio openssl \
        llvm-ar-14 llvm-strip-14 tar xz
    export PATH="$(dirname -- "$(realpath -- "$(command -v clang-14)")"):$PATH"

    kernel="$cache/kernel"
    objects="$cache/KERNEL_OBJ"
    if [ ! -d "$kernel" ]; then
        git clone --no-checkout --depth 1 --branch "$deviceinfo_kernel_source_branch" \
            "$deviceinfo_kernel_source" "$kernel"
    fi
    if ! git -C "$kernel" cat-file -e "$deviceinfo_kernel_source_revision^{commit}" 2>/dev/null; then
        git -C "$kernel" fetch --depth 1 origin "$deviceinfo_kernel_source_revision"
    fi
    git -C "$kernel" checkout --detach "$deviceinfo_kernel_source_revision"
    git -C "$kernel" submodule update --init --recursive --depth 1

    staging=$(mktemp -d "$cache/staging.XXXXXXXX")
    trap 'rm -rf "${staging:-}" "${rootfs_work:-}"' EXIT
    mkdir -p "$staging/system" "$staging/partitions"

    make_args=( -C "$kernel" "O=$objects" ARCH=arm64 LLVM=1 LLVM_IAS=1
        CROSS_COMPILE=aarch64-linux-gnu- )
    make "${make_args[@]}" "$deviceinfo_kernel_defconfig"
    make "${make_args[@]}" -j"$(nproc)" Image Image.gz dtbs modules
    make "${make_args[@]}" INSTALL_MOD_STRIP=1 \
        "INSTALL_MOD_PATH=$staging/system" modules_install

    ramdisk="$cache/halium-boot-ramdisk.img"
    download_cached \
        "https://github.com/Halium/initramfs-tools-halium/releases/download/dynparts/initrd.img-touch-arm64" \
        "$ramdisk"

    if [ ! -d "$cache/avb" ]; then
        git clone --depth 1 --branch lineage-20.0 \
            https://github.com/LineageOS/android_external_avb.git "$cache/avb"
    fi
    if [ ! -d "$cache/mkbootimg" ]; then
        git clone --depth 1 --branch lineage-20.0 \
            https://github.com/LineageOS/android_system_tools_mkbootimg.git "$cache/mkbootimg"
    fi

    boot="$staging/partitions/boot.img"
    python3 "$cache/mkbootimg/mkbootimg.py" \
        --kernel "$objects/arch/arm64/boot/$deviceinfo_kernel_image_name" \
        --ramdisk "$ramdisk" \
        --dtb "$deviceinfo_bootimg_prebuilt_dtb" \
        --header_version "$deviceinfo_bootimg_header_version" \
        --base "$deviceinfo_flash_offset_base" \
        --kernel_offset "$deviceinfo_flash_offset_kernel" \
        --ramdisk_offset "$deviceinfo_flash_offset_ramdisk" \
        --second_offset "$deviceinfo_flash_offset_second" \
        --tags_offset "$deviceinfo_flash_offset_tags" \
        --dtb_offset "$deviceinfo_flash_offset_dtb" \
        --pagesize "$deviceinfo_flash_pagesize" \
        --board "$deviceinfo_bootimg_board" \
        --cmdline "$deviceinfo_kernel_cmdline" \
        --os_version "$deviceinfo_bootimg_os_version" \
        --os_patch_level "$deviceinfo_bootimg_os_patch_level" \
        -o "$boot"

    # Samsung SM8250 bootloaders expect second_addr = base + second_offset even
    # when no second-stage payload is present.
    python3 - "$boot" "$deviceinfo_flash_offset_base" "$deviceinfo_flash_offset_second" <<'PY'
import struct, sys

boot_path, base_s, second_s = sys.argv[1:4]
expected = (int(base_s, 0) + int(second_s, 0)) & 0xffffffff
with open(boot_path, "r+b") as f:
    if f.read(8) != b"ANDROID!":
        raise SystemExit("boot.img missing ANDROID! header magic")
    f.seek(28)
    current = struct.unpack("<I", f.read(4))[0]
    if current != expected:
        f.seek(28)
        f.write(struct.pack("<I", expected))
PY

    python3 "$cache/avb/avbtool.py" add_hash_footer --image "$boot" \
        --partition_name boot --partition_size "$deviceinfo_bootimg_partition_size"
    python3 "$cache/avb/avbtool.py" verify_image --image "$boot"

    cp -a overlay/. "$staging/"

    # Merge /lib into /usr/lib for Ubuntu Touch 20.04+/24.04+ usrmerge rootfs
    if [ -d "$staging/system/lib" ]; then
        mkdir -p "$staging/system/usr"
        cp -a "$staging/system/lib" "$staging/system/usr/"
        rm -rf "$staging/system/lib"
    fi

    # Fix permissions for systemd/Android overlays and classic snaps
    chmod 755 "$staging/system"
    for init_dir in \
        "$staging/system/usr/share/halium-overlay/system/etc/init" \
        "$staging/system/usr/share/halium-overlay/vendor/etc/init"; do
        if [ -d "$init_dir" ]; then
            find "$init_dir" -type f -exec chmod 644 {} +
        fi
    done

    cp --remove-destination -- "$boot" "$output/boot.img"

    tar -cJf "$device_tarball" -C "$staging" \
        --owner=root --group=root \
        partitions/ system/
    date --utc '+%Y%m%d-%H%M%SZ' > "$output/device_${deviceinfo_codename}.tar.build"
    ln -f "$device_tarball" "$output/device_${deviceinfo_codename}_usrmerge.tar.xz"
    ln -f "$output/device_${deviceinfo_codename}.tar.build" \
        "$output/device_${deviceinfo_codename}_usrmerge.tar.build"

    printf 'Built boot image and device tarball in %s\n' "$output"
fi

if $build_rootfs; then
    require_cmd curl fakeroot tar xz
    if $emit_sparse; then require_cmd img2simg; fi
    if $emit_zstd; then require_cmd zstd; fi

    mke2fs_bin=$(find_e2fsprogs_tool mke2fs)
    dumpe2fs_bin=$(find_e2fsprogs_tool dumpe2fs)
    tune2fs_bin=$(find_e2fsprogs_tool tune2fs)
    e2fsck_bin=$(find_e2fsprogs_tool e2fsck)

    if [ ! -f "$device_tarball" ]; then
        echo "Missing device tarball: $device_tarball (run without --rootfs-only first)" >&2
        exit 1
    fi

    case "$deviceinfo_arch" in
        arm) rootfs_arch="armhf" ;;
        aarch64) rootfs_arch="arm64" ;;
        *)
            echo "Unsupported architecture: '$deviceinfo_arch'" >&2
            exit 1
            ;;
    esac

    case "${deviceinfo_ubuntu_touch_release:-24.04-2.x}" in
        focal)
            default_rootfs_url="https://ci.ubports.com/job/ubuntu-touch-rootfs/job/ubports%252Ffocal/lastSuccessfulBuild/artifact/ubuntu-touch-android9plus-rootfs-${rootfs_arch}.tar.gz"
            default_ota_channel="20.04/${rootfs_arch}/android9plus/devel"
            ;;
        24.04-1.x)
            default_rootfs_url="https://ci.ubports.com/job/ubuntu-touch-rootfs/job/ubports%252F24.04-1.x/lastSuccessfulBuild/artifact/ubuntu-touch-android9plus-rootfs-${rootfs_arch}.tar.gz"
            default_ota_channel="24.04-1.x/${rootfs_arch}/android9plus/daily"
            ;;
        24.04-2.x)
            default_rootfs_url="https://ci.ubports.com/job/ubuntu-touch-rootfs/job/ubports%252F24.04-2.x/lastSuccessfulBuild/artifact/ubuntu-touch-android9plus-rootfs-${rootfs_arch}.tar.gz"
            default_ota_channel="24.04-2.x/${rootfs_arch}/android9plus/daily"
            ;;
        26.04-1.x)
            default_rootfs_url="https://ci.ubports.com/job/ubuntu-touch-rootfs/job/main/lastSuccessfulBuild/artifact/ubuntu-touch-android9plus-rootfs-${rootfs_arch}.tar.gz"
            default_ota_channel="26.04-1.x/${rootfs_arch}/android9plus/daily"
            ;;
        *)
            if [ -z "${ROOTFS_URL:-}" ] || [ -z "${OTA_CHANNEL:-}" ]; then
                echo "Unsupported deviceinfo_ubuntu_touch_release: '${deviceinfo_ubuntu_touch_release:-}'" >&2
                exit 1
            fi
            default_rootfs_url=""
            default_ota_channel=""
            ;;
    esac

    rootfs_url="${ROOTFS_URL:-$default_rootfs_url}"
    ota_channel="${OTA_CHANNEL:-$default_ota_channel}"

    gsi_base='https://ci.ubports.com/job/UBportsCommunityPortsJenkinsCI/job/ubports%252Fporting%252Fcommunity-ports%252Fjenkins-ci%252Fgeneric_arm64/job'
    case "${deviceinfo_halium_version:-11}" in
        9)  default_gsi_url="$gsi_base/main/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz" ;;
        10) default_gsi_url="$gsi_base/halium-10.0/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz" ;;
        11) default_gsi_url="$gsi_base/halium-11.0/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz" ;;
        12) default_gsi_url="$gsi_base/halium-12.0/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz" ;;
        13) default_gsi_url="$gsi_base/halium-13.0/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz" ;;
        14) default_gsi_url="$gsi_base/halium-14.0/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz" ;;
        *)
            echo "Unsupported deviceinfo_halium_version: '${deviceinfo_halium_version:-}'" >&2
            exit 1
            ;;
    esac
    gsi_url="${DEVICE_GENERIC_URL:-$default_gsi_url}"

    ota_cache="$cache/ota"
    rootfs_tarball="$ota_cache/$(basename -- "$rootfs_url")"
    gsi_tarball="$ota_cache/halium-${deviceinfo_halium_version:-11}-$(basename -- "$gsi_url")"

    # Reuse an existing unprefixed cached GSI if present for Halium 11
    if [ "${deviceinfo_halium_version:-11}" = "11" ] && [ ! -s "$gsi_tarball" ] \
        && [ -s "$ota_cache/$(basename -- "$gsi_url")" ]; then
        gsi_tarball="$ota_cache/$(basename -- "$gsi_url")"
    fi

    download_cached "$rootfs_url" "$rootfs_tarball"
    download_cached "$gsi_url" "$gsi_tarball"

    rootfs_work=$(mktemp -d "$cache/rootfs.XXXXXXXX")
    trap 'rm -rf "${staging:-}" "${rootfs_work:-}"' EXIT
    rootfs_dir="$rootfs_work/system"
    mkdir -p "$rootfs_dir"

    rootfs_img="$output/ubuntu.img"
    rootfs_size="${deviceinfo_system_partition_size:-4096M}"
    sector_size="${deviceinfo_rootfs_image_sector_size:-4096}"
    rm -f "$rootfs_img"

    # Assemble the full Ubuntu Touch rootfs + Halium GSI + r8q adaptation inside
    # one fakeroot session so numeric ownership and permissions are preserved in
    # the ext4 image without requiring root or kernel loop devices.
    fakeroot -- bash -euo pipefail -s \
        "$rootfs_dir" "$rootfs_tarball" "$gsi_tarball" "$device_tarball" \
        "$ota_channel" "$deviceinfo_codename" \
        "$mke2fs_bin" "$rootfs_img" "$rootfs_size" "$sector_size" <<'FAKEROOT_EOF'
rootfs_dir=$1
rootfs_tarball=$2
gsi_tarball=$3
device_tarball=$4
ota_channel=$5
codename=$6
mke2fs_bin=$7
rootfs_img=$8
rootfs_size=$9
sector_size=${10}

echo "Extracting Ubuntu Touch rootfs..."
tar --numeric-owner --no-delay-directory-restore -xpzf "$rootfs_tarball" -C "$rootfs_dir"

echo "Extracting Halium generic system image..."
tar --numeric-owner --no-delay-directory-restore --keep-directory-symlink -xpJf "$gsi_tarball" \
    --strip-components=1 -C "$rootfs_dir" system/

if [ -e "$rootfs_dir/var/lib/lxc/android/system.img" ] \
    && [ ! -e "$rootfs_dir/var/lib/lxc/android/android-rootfs.img" ]; then
    mv "$rootfs_dir/var/lib/lxc/android/system.img" \
        "$rootfs_dir/var/lib/lxc/android/android-rootfs.img"
fi

echo "Applying r8q device adaptation..."
tar --numeric-owner --no-delay-directory-restore --keep-directory-symlink -xpJf "$device_tarball" \
    --strip-components=1 -C "$rootfs_dir" system/

# Configure system-image channel metadata
mkdir -p "$rootfs_dir/etc/system-image/config.d"
cat > "$rootfs_dir/etc/system-image/channel.ini" <<EOF
[service]
base: system-image.ubports.com
http_port: 80
https_port: 443
channel: $ota_channel
device: $codename
EOF
ln -snf ../client.ini "$rootfs_dir/etc/system-image/config.d/00_default.ini"
ln -snf ../channel.ini "$rootfs_dir/etc/system-image/config.d/01_channel.ini"

# Disable host-key verification on ADBD by default for bring-up debugging
mkdir -p "$rootfs_dir/etc/default"
cat > "$rootfs_dir/etc/default/adbd" <<'EOF'
# Disabled by r8q devel rootfs build to simplify USB ADB bring-up debugging.
ADBD_SECURE=0
EOF

chmod 755 "$rootfs_dir"

echo "Building ext4 rootfs image ($rootfs_size, block size $sector_size)..."
"$mke2fs_bin" -t ext4 -L rootfs -O '^metadata_csum' \
    -b "$sector_size" -d "$rootfs_dir" "$rootfs_img" "$rootfs_size"
FAKEROOT_EOF

    # Disable orphan_file if host e2fsprogs 1.47+ enabled it, preserving Linux 4.19
    # and UBports/TWRP recovery e2fsck compatibility.
    if "$dumpe2fs_bin" -h "$rootfs_img" 2>/dev/null | grep -q 'orphan_file'; then
        "$tune2fs_bin" -O '^orphan_file' "$rootfs_img"
    fi

    "$e2fsck_bin" -fn "$rootfs_img"

    if $emit_sparse; then
        img2simg "$rootfs_img" "$output/system.img"
    fi
    if $emit_zstd; then
        zstd --force -T0 -19 "$rootfs_img" -o "$output/ubuntu.img.zst"
    fi

    printf 'Built Ubuntu Touch rootfs image at %s\n' "$rootfs_img"
fi

if $build_installer_zip; then
    bash ./scripts/build-installer-zip.sh \
        "$output/boot.img" \
        "$output/ubuntu.img" \
        "$output/ubports-${deviceinfo_codename}-installer.zip"
fi
