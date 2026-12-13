#!/sbin/sh
# Ubuntu Touch (r8q) rootfs + boot.img TWRP setup script
# Modeled on Droidian's rootfs installer script and adapted for Samsung r8q + Halium 11

OUTFD="/proc/self/fd/$1"
ZIP="$2"
WORKDIR="$3"

ui_print() {
    echo "ui_print $1" > "$OUTFD"
    echo "ui_print" > "$OUTFD"
}

error() {
    ui_print "ERROR: $1"
    umount /r 2>/dev/null || true
    rmdir /r 2>/dev/null || true
    exit 1
}

VENDOR_DEVICE_PROP=""
if [ -r /vendor/build.prop ]; then
    VENDOR_DEVICE_PROP=$(grep -m1 '^ro\.product\.vendor\.device=' /vendor/build.prop | cut -d "=" -f 2 | tr 'A-Z' 'a-z')
fi
if [ -z "$VENDOR_DEVICE_PROP" ] && command -v getprop >/dev/null 2>&1; then
    VENDOR_DEVICE_PROP=$(getprop ro.product.vendor.device 2>/dev/null | tr 'A-Z' 'a-z')
    [ -z "$VENDOR_DEVICE_PROP" ] && VENDOR_DEVICE_PROP=$(getprop ro.product.device 2>/dev/null | tr 'A-Z' 'a-z')
fi
if [ -n "$VENDOR_DEVICE_PROP" ]; then
    ui_print "Detected device: $VENDOR_DEVICE_PROP"
    case "$VENDOR_DEVICE_PROP" in
        r8q*) ;;
        *) ui_print "WARNING: Expected r8q (Galaxy S20 FE Snapdragon), continuing anyway." ;;
    esac
fi

# Resolve current slot and partition names (r8q is non-A/B: boot, dtbo, vbmeta)
get_partitions() {
    current_slot=""
    if [ -f /proc/bootconfig ]; then
        current_slot=$(grep -oE 'androidboot\.slot_suffix[[:space:]]*=[[:space:]]*"_[ab]"' /proc/bootconfig | sed -E 's/[[:space:]]*=[[:space:]]*"/=/' | tr -d '"' | head -n 1)
    fi
    if [ -z "$current_slot" ]; then
        current_slot=$(grep -o 'androidboot\.slot_suffix=_[ab]' /proc/cmdline | head -n 1)
    fi
    case "$current_slot" in
        "androidboot.slot_suffix=_a")
            target_boot_partition="boot_a"
            target_dtbo_partition="dtbo_a"
            target_vbmeta_partition="vbmeta_a"
            ;;
        "androidboot.slot_suffix=_b")
            target_boot_partition="boot_b"
            target_dtbo_partition="dtbo_b"
            target_vbmeta_partition="vbmeta_b"
            ;;
        "")
            # Non-A/B (Samsung Galaxy S20 FE r8q)
            target_boot_partition="boot"
            target_dtbo_partition="dtbo"
            target_vbmeta_partition="vbmeta"
            ;;
        *)
            error "Unknown slot suffix: $current_slot"
            ;;
    esac
}

find_block_partition() {
    local name="$1" candidate
    for candidate in \
        "/dev/block/by-name/$name" \
        "/dev/block/bootdevice/by-name/$name" \
        "/dev/block/platform/soc/1d84000.ufshc/by-name/$name"
    do
        if [ -e "$candidate" ]; then
            echo "$candidate"
            return 0
        fi
    done
    candidate=$(find /dev/block -name "$name" 2>/dev/null | head -n 1)
    if [ -n "$candidate" ]; then
        echo "$candidate"
        return 0
    fi
    return 1
}

## Extract rootfs.img to /data/rootfs.img
ui_print "Installing Ubuntu Touch rootfs to /data/rootfs.img..."
rm -f /data/rootfs.img

if unzip -l "$ZIP" data/rootfs.img.gz >/dev/null 2>&1; then
    ui_print "Decompressing data/rootfs.img.gz -> /data/rootfs.img (this may take a few minutes)..."
    if ! (unzip -p "$ZIP" data/rootfs.img.gz | gzip -dc > /data/rootfs.img) || [ ! -s /data/rootfs.img ]; then
        rm -f /data/rootfs.img
        ui_print "Streaming unzip failed, trying staged extraction..."
        mkdir -p /data/ubports-tmp
        unzip -o "$ZIP" data/rootfs.img.gz -d /data/ubports-tmp >/dev/null 2>&1 \
            || error "Failed to extract data/rootfs.img.gz"
        gzip -dc /data/ubports-tmp/data/rootfs.img.gz > /data/rootfs.img \
            || { rm -rf /data/ubports-tmp /data/rootfs.img; error "Failed to decompress rootfs.img.gz"; }
        rm -rf /data/ubports-tmp
    fi
elif unzip -l "$ZIP" data/rootfs.img >/dev/null 2>&1; then
    ui_print "Extracting data/rootfs.img -> /data/rootfs.img..."
    mkdir -p /data/ubports-tmp
    unzip -o "$ZIP" data/rootfs.img -d /data/ubports-tmp >/dev/null 2>&1 \
        || { rm -rf /data/ubports-tmp; error "Failed to extract data/rootfs.img"; }
    mv /data/ubports-tmp/data/rootfs.img /data/rootfs.img \
        || { rm -rf /data/ubports-tmp; error "Failed to move rootfs.img to /data"; }
    rm -rf /data/ubports-tmp
else
    error "Installer zip does not contain data/rootfs.img.gz or data/rootfs.img"
fi

[ -s /data/rootfs.img ] || error "/data/rootfs.img is missing or empty after extraction"
ui_print "Rootfs extracted to /data/rootfs.img."

# Mount rootfs briefly to inspect optional /r/boot overrides and .full_resize flag
mkdir -p /r
rootfs_mounted="no"
full_resize="no"
if mount -o loop /data/rootfs.img /r 2>/dev/null || mount /data/rootfs.img /r 2>/dev/null; then
    rootfs_mounted="yes"
    [ -f /r/.full_resize ] && full_resize="yes"
else
    ui_print "Note: Could not loop-mount /data/rootfs.img in recovery; continuing with bundled boot images."
fi

get_partitions

# Locate boot image (prefer /r/boot/boot.img* if present, otherwise bundled boot.img)
BOOT_IMG=""
if [ "$rootfs_mounted" = "yes" ]; then
    BOOT_IMG=$(find /r/boot -maxdepth 1 -name 'boot.img*' 2>/dev/null | head -n 1)
fi
if [ -z "$BOOT_IMG" ] && [ -f "$WORKDIR/boot.img" ]; then
    BOOT_IMG="$WORKDIR/boot.img"
fi

if [ -n "$BOOT_IMG" ] && [ -f "$BOOT_IMG" ]; then
    ui_print "Boot image found, flashing $target_boot_partition..."
    partition=$(find_block_partition "$target_boot_partition")
    if [ -n "$partition" ]; then
        ui_print "Flashing $BOOT_IMG -> $partition"
        dd if="$BOOT_IMG" of="$partition" bs=4096 || error "Unable to flash boot image"
        sync
        ui_print "Boot image flashed."
    else
        error "Could not find block device for $target_boot_partition"
    fi
fi

# Optional DTBO
DTBO_IMG=""
if [ "$rootfs_mounted" = "yes" ]; then
    DTBO_IMG=$(find /r/boot -maxdepth 1 -name 'dtbo.img*' 2>/dev/null | head -n 1)
fi
if [ -z "$DTBO_IMG" ] && [ -f "$WORKDIR/dtbo.img" ]; then
    DTBO_IMG="$WORKDIR/dtbo.img"
fi
if [ -n "$DTBO_IMG" ] && [ -f "$DTBO_IMG" ]; then
    ui_print "DTBO found, flashing $target_dtbo_partition..."
    partition=$(find_block_partition "$target_dtbo_partition")
    if [ -n "$partition" ]; then
        dd if="$DTBO_IMG" of="$partition" bs=4096 || error "Unable to flash DTBO"
        sync
        ui_print "DTBO flashed."
    fi
fi

# Optional VBMETA
VBMETA_IMG=""
if [ "$rootfs_mounted" = "yes" ]; then
    VBMETA_IMG=$(find /r/boot -maxdepth 1 -name 'vbmeta.img*' 2>/dev/null | head -n 1)
fi
if [ -z "$VBMETA_IMG" ] && [ -f "$WORKDIR/vbmeta.img" ]; then
    VBMETA_IMG="$WORKDIR/vbmeta.img"
fi
if [ -n "$VBMETA_IMG" ] && [ -f "$VBMETA_IMG" ]; then
    ui_print "VBMETA found, flashing $target_vbmeta_partition..."
    partition=$(find_block_partition "$target_vbmeta_partition")
    if [ -n "$partition" ]; then
        dd if="$VBMETA_IMG" of="$partition" bs=4096 || error "Unable to flash VBMETA"
        sync
        ui_print "VBMETA flashed."
    fi
fi

if [ "$rootfs_mounted" = "yes" ]; then
    umount /r || error "Failed to unmount /r"
fi
rmdir /r 2>/dev/null || true

# Check and resize /data/rootfs.img
ui_print "Checking rootfs filesystem..."
e2fsck -fy /data/rootfs.img
rc=$?
[ "$rc" -le 1 ] || error "e2fsck failed on /data/rootfs.img (exit code $rc)"

AVAILABLE_KB=$(df -Pk /data 2>/dev/null | awk 'NR==2 {print $4}')
if [ -z "$AVAILABLE_KB" ]; then
    AVAILABLE_KB=$(df -k /data 2>/dev/null | awk '/\/data$/ {print $(NF-2)}' | head -n 1)
fi

if [ "$full_resize" = "yes" ] && [ -n "$AVAILABLE_KB" ]; then
    CURRENT_KB=$(du -k /data/rootfs.img | awk '{print $1}')
    TARGET_KB=$((CURRENT_KB + AVAILABLE_KB - 102400))
    PRETTY_SIZE=$(df -Ph /data 2>/dev/null | awk 'NR==2 {print $4}')
    [ -z "$PRETTY_SIZE" ] && PRETTY_SIZE="${AVAILABLE_KB}K"
    ui_print "Resizing rootfs to use available /data space ($PRETTY_SIZE free)..."
    resize2fs -f /data/rootfs.img "${TARGET_KB}K" || error "resize2fs failed"
else
    # Default to 8 GiB, matching Droidian's rootfs layout (if space permits)
    TARGET_SIZE="8G"
    if [ -n "$AVAILABLE_KB" ] && [ "$AVAILABLE_KB" -lt 4718592 ]; then
        ui_print "Less than ~4.5 GiB extra free space on /data; keeping current rootfs size."
    else
        ui_print "Resizing rootfs to $TARGET_SIZE..."
        resize2fs -f /data/rootfs.img "$TARGET_SIZE" || error "resize2fs to $TARGET_SIZE failed"
    fi
fi

# Halium dynparts initramfs expects /data/android-rootfs.img when booting /data/rootfs.img
ln -snf /halium-system/var/lib/lxc/android/android-rootfs.img /data/android-rootfs.img \
    || error "Failed to create /data/android-rootfs.img symlink"

sync
ui_print "Rootfs setup complete (/data/rootfs.img + /data/android-rootfs.img)."
exit 0
