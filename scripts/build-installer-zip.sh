#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$(realpath -- "$0")")/.."
source ./deviceinfo

boot_img="${1:-out/boot.img}"
rootfs_img="${2:-out/ubuntu.img}"
out_zip="${3:-out/ubports-${deviceinfo_codename}-installer.zip}"

for tool in zip gzip; do
    if ! command -v "$tool" >/dev/null; then
        echo "Missing dependency: $tool" >&2
        exit 1
    fi
done

if [ ! -f "$boot_img" ]; then
    echo "Missing boot image: $boot_img" >&2
    exit 1
fi
if [ ! -f "$rootfs_img" ]; then
    echo "Missing rootfs image: $rootfs_img" >&2
    exit 1
fi

boot_img=$(realpath -- "$boot_img")
rootfs_img=$(realpath -- "$rootfs_img")
mkdir -p "$(dirname -- "$out_zip")"
out_zip=$(realpath -m -- "$out_zip")

stage=$(mktemp -d "${TMPDIR:-/tmp}/ubports-zip.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

mkdir -p "$stage/META-INF/com/google/android" "$stage/data"
install -m 0755 twrp-installer/META-INF/com/google/android/update-binary \
    "$stage/META-INF/com/google/android/update-binary"
install -m 0644 twrp-installer/META-INF/com/google/android/updater-script \
    "$stage/META-INF/com/google/android/updater-script"
install -m 0755 twrp-installer/setup.sh "$stage/setup.sh"
cp -- "$boot_img" "$stage/boot.img"

# Pre-compress rootfs.img as gzip and store without re-compression inside the zip.
# This keeps every ZIP entry well under 4 GiB (avoiding ZIP64 incompatibilities
# in older TWRP unzip binaries) while shrinking the flashable archive to ~1.2 GiB.
echo "Compressing $(basename -- "$rootfs_img") -> data/rootfs.img.gz..."
if command -v pigz >/dev/null; then
    pigz -1 -c "$rootfs_img" > "$stage/data/rootfs.img.gz"
else
    gzip -1 -c "$rootfs_img" > "$stage/data/rootfs.img.gz"
fi

rm -f "$out_zip"
echo "Packaging TWRP installer zip: $out_zip"
(
    cd "$stage"
    zip -q -r "$out_zip" META-INF setup.sh boot.img
    zip -q -0 "$out_zip" data/rootfs.img.gz
)

ls -lh "$out_zip"
printf 'Built TWRP flashable installer zip at %s\n' "$out_zip"
