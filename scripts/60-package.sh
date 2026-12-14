#!/usr/bin/env bash
# Collect the sub-images, generate parameter.txt + package-file and the
# packing notes. 70-pack.sh runs afterwards and produces the flashable
# update.img on the CI runner. The p5 userdata "grow" partition has no image
# by design; initramfs creates it on first boot. p4 vendor is a squashfs image
# built by 45-vendor.sh and used as the higher-priority overlay lowerdir.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in python3 sha256sum cp; do need "$t"; done

BUILD_ID="${GIT_SHA:-$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo local)}"
PKG="$OUT_DIR/package"
IMG="$PKG/Image"
mkdir -p "$IMG"

BOOT_BYTES="$(to_bytes "$BOOT_SIZE")"
ROOT_BYTES="$(to_bytes "$ROOTFS_SIZE")"
VENDOR_BYTES="$(to_bytes "$VENDOR_SIZE")"
ROOT_START=$(( 32768 + BOOT_BYTES / 512 ))
VENDOR_START=$(( ROOT_START + ROOT_BYTES / 512 ))
DATA_START=$(( VENDOR_START + VENDOR_BYTES / 512 ))

log "collecting sub-images into $PKG"
for f in MiniLoaderAll.bin uboot.img boot.img rootfs.img vendor.img; do
    [ -f "$OUT_DIR/$f" ] || die "missing build output: $OUT_DIR/$f"
    cp "$OUT_DIR/$f" "$IMG/$f"
done

log "generating parameter.txt (mtdparts matches $BOOT_SIZE + $ROOTFS_SIZE + $VENDOR_SIZE + userdata:grow)"
python3 - "$IMG/parameter.txt" "$BOOT_BYTES" "$ROOT_BYTES" "$VENDOR_BYTES" <<'PY'
import sys

path, boot, root, vendor = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
SECTOR = 512
UBOOT_START, UBOOT_SECTORS = 0x4000, 0x2000      # 4 MiB @ LBA 16384
BOOT_START = 0x8000                               # LBA 32768
boot_sectors = boot // SECTOR
root_start = BOOT_START + boot_sectors
root_sectors = root // SECTOR
vendor_start = root_start + root_sectors
vendor_sectors = vendor // SECTOR
data_start = vendor_start + vendor_sectors
# Rockchip's `grow` marker: the flashing tool sizes this last partition to the
# end of the eMMC. No image is packed for it - initramfs formats it on first boot.
mtdparts = (
    "0x%08x@0x%08x(uboot),"
    "0x%08x@0x%08x(boot),"
    "0x%08x@0x%08x(rootfs),"
    "0x%08x@0x%08x(vendor),"
    "-@0x%08x(userdata:grow)"
) % (UBOOT_SECTORS, UBOOT_START,
     boot_sectors, BOOT_START,
     root_sectors, root_start,
     vendor_sectors, vendor_start,
     data_start)

text = """FIRMWARE_VER: 1.0
MACHINE_MODEL: RK3528
MACHINE_ID: 007
MANUFACTURER: RK3528
MAGIC: 0x5041524B
ATAG: 0x00200800
MACHINE: 3528
CHECK_MASK: 0x80
PWR_HLD: 0,0,A,0,1
TYPE: GPT
CMDLINE: mtdparts=rk29xxnand:%s
uuid:rootfs=af01642c-9b84-11e8-9b2a-234eb5e198a1
""" % mtdparts

with open(path, "w") as f:
    f.write(text)
print("  " + mtdparts)
PY

log "writing package-file"
{
    printf 'package-file\tpackage-file\n'
    printf 'bootloader\tImage/MiniLoaderAll.bin\n'
    printf 'parameter\tImage/parameter.txt\n'
    printf 'uboot\t\tImage/uboot.img\n'
    printf 'boot\t\tImage/boot.img\n'
    printf 'rootfs\t\tImage/rootfs.img\n'
    printf 'vendor\t\tImage/vendor.img\n'
} > "$PKG/package-file"

log "writing packing / flashing notes"
cat > "$OUT_DIR/PACK.md" <<EOF
# CD1000 standalone Alpine — $BUILD_ID

CI produces a flashable \`out/update.img\` directly (step 70-pack.sh).
Download it and flash — no local packing needed.

Sub-images in \`out/package/\` are kept for inspection / re-packing.

## Flash

\`\`\`bash
upgrade_tool UF update.img     # device must be in maskrom
\`\`\`

## Re-pack manually (optional)

\`tools/\` contains two static x86-64 binaries (no shared-library
dependencies), so this works on any x86-64 Linux host:

\`\`\`bash
cd out/package
../../tools/afptool -pack ./ update.raw.img
../../tools/rkImageMaker -RK3528 Image/MiniLoaderAll.bin \\
    update.raw.img update.img -os_type:androidos
\`\`\`

## Layout (generated, do not edit by hand)

| item | LBA | size | filesystem |
|---|---|---|---|
| uboot (p1) | 0x4000 (16384) | 4M | raw FIT |
| boot (p2) | 0x8000 (32768) | $BOOT_SIZE | ext4 |
| rootfs (p3) | $ROOT_START | $ROOTFS_SIZE (partition) | squashfs, read-only, Alpine base |
| vendor (p4) | $VENDOR_START | $VENDOR_SIZE (partition) | squashfs, read-only, board content |
| userdata (p5) | $DATA_START | grow to end of eMMC | ext4, created on first boot |

\`rootfs.img\` and \`vendor.img\` are squashfs images, only as large as their
compressed content; ROOTFS_SIZE / VENDOR_SIZE size the GPT partitions, not the
images.

\`vendor.img\` holds every board-specific file added at build time:
rootfs/overlay config, apk-world.txt, the offline apk repo, kernel modules,
AIC8800 firmware and the root password. initramfs mounts p4 at /vendor and
composes \`lowerdir=/vendor:/lower\`, so those files appear at their normal
paths under / and override the Alpine base at identical paths (same-name
directories such as /etc/init.d merge across both layers).

\`userdata\` has no image in \`Image/\` (\`grow\` partitions are sized by the
flashing tool). On first boot the initramfs formats it as ext4 and uses it as
the overlayfs upperdir: \`apk add\` writes and all config changes land there and
survive a reboot, while p3 and p4 stay pristine. Re-flashing only p3 or p4
keeps installed packages and configuration.

\`Image/parameter.txt\` was generated from the same BOOT_SIZE/ROOTFS_SIZE/
VENDOR_SIZE as the images, so the mtdparts sizes always match.
EOF

cat > "$OUT_DIR/flash.txt" <<EOF
# CD1000 standalone Alpine — $BUILD_ID
# CI output: out/update.img is flashable; out/package/ holds the sub-images.
#
# Flash (device in maskrom):
#   upgrade_tool UF update.img
#
# Optional GPT whole-disk image (offline, not produced by CI):
#   INCLUDE_GPT=1 ./scripts/build.sh --ci
#   ./scripts/50-assemble.sh
EOF

log "checksums"
( cd "$OUT_DIR" && sha256sum \
    package/package-file package/Image/* \
    Image initramfs initramfs-shell rk3528-cd1000-linux.dtb \
    rk3528-cd1000-linux-novop.dtb rk3528-cd1000-linux-noevb.dtb kernel-release.txt \
    MiniLoaderAll.bin uboot.img boot.img rootfs.img vendor.img \
    > SHA256SUMS )

printf 'package dir: %s\n' "$PKG"
cat "$OUT_DIR/SHA256SUMS"
