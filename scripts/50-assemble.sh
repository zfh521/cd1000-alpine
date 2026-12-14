#!/usr/bin/env bash
# OPTIONAL / OFFLINE ONLY — not part of the default CI pipeline.
# Assemble a GPT whole-disk image for `rkdeveloptool wl 0` / raw dd flashing.
# scripts/mkgpt.py writes a standard GPT with the Python stdlib, then dd drops
# each blob at its Rockchip LBA. No sgdisk/gptfdisk dependency.
# The normal deliverable is out/package/ (sub-images + package-file).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in python3 dd truncate sha256sum; do need "$t"; done

LOADER_START=64        # Rockchip BootROM: idbloader at LBA 64
UBOOT_START=16384      # 0x4000, U-Boot proper
BOOT_START=32768       # 0x8000, first GPT partition

BUILD_ID="${GIT_SHA:-$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo local)}"
DISK="$OUT_DIR/cd1000-alpine-$BUILD_ID.img"

BOOT_BYTES="$(to_bytes "$BOOT_SIZE")"
ROOT_BYTES="$(to_bytes "$ROOTFS_SIZE")"
VENDOR_BYTES="$(to_bytes "$VENDOR_SIZE")"
DISK_BYTES=$(( BOOT_BYTES + ROOT_BYTES + VENDOR_BYTES + 64 * 1024 * 1024 ))

log "creating GPT disk image ($DISK, $(( DISK_BYTES / 1024 / 1024 )) MiB)"
# Rebuild from a zeroed (sparse) file so repeated builds are deterministic.
truncate -s 0 "$DISK"
truncate -s "$DISK_BYTES" "$DISK"

GPT_LAYOUT="$OUT_DIR/gpt-layout.env"
python3 "$ROOT/scripts/mkgpt.py" write "$DISK" "$BOOT_BYTES" "$ROOT_BYTES" \
    "$VENDOR_BYTES" "$BOOT_START" > "$GPT_LAYOUT"
# shellcheck disable=SC1091
source "$GPT_LAYOUT"
[ -n "$P1_START" ] && [ -n "$P2_START" ] && [ -n "$P3_START" ] || \
    die "failed to read partition offsets"

dd if="$OUT_DIR/MiniLoaderAll.bin" of="$DISK" bs=512 seek="$LOADER_START" conv=notrunc status=none
dd if="$OUT_DIR/uboot.img"         of="$DISK" bs=512 seek="$UBOOT_START"   conv=notrunc status=none
dd if="$OUT_DIR/boot.img"          of="$DISK" bs=512 seek="$P1_START"      conv=notrunc status=none
dd if="$OUT_DIR/rootfs.img"        of="$DISK" bs=512 seek="$P2_START"      conv=notrunc status=none
dd if="$OUT_DIR/vendor.img"        of="$DISK" bs=512 seek="$P3_START"      conv=notrunc status=none

# Re-read the tables after all the writes: catches a wrong offset or a blob
# that accidentally overwrote the GPT metadata.
python3 "$ROOT/scripts/mkgpt.py" verify "$DISK" >/dev/null

log "checksums + flash notes"
( cd "$OUT_DIR" && sha256sum ./*.img Image initramfs initramfs-shell rk3528-cd1000-linux.dtb \
    rk3528-cd1000-linux-novop.dtb rk3528-cd1000-linux-noevb.dtb \
    MiniLoaderAll.bin uboot.img > SHA256SUMS-gpt )
{
    printf '# CD1000 standalone Alpine — %s\n' "$BUILD_ID"
    printf '# boot  p1 @ LBA %s (%s),  rootfs p2 @ LBA %s (%s),  vendor p3 @ LBA %s (%s)\n' \
           "$P1_START" "$BOOT_SIZE" "$P2_START" "$ROOTFS_SIZE" \
           "$P3_START" "$VENDOR_SIZE"
    printf '#\n'
    printf '# rkdeveloptool:\n'
    printf '#   rkdeveloptool db MiniLoaderAll.bin\n'
    printf '#   rkdeveloptool wl 0 %s\n' "$(basename "$DISK")"
    printf '#   rkdeveloptool rd\n'
    printf '#\n'
    printf '# or raw write:  sudo dd if=%s of=/dev/sdX bs=4M status=progress conv=fsync\n' \
           "$(basename "$DISK")"
} > "$OUT_DIR/flash-gpt.txt"

printf 'disk image: %s\n' "$DISK"
cat "$OUT_DIR/SHA256SUMS-gpt"
