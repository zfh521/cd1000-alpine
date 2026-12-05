#!/usr/bin/env bash
# Assemble the final GPT whole-disk image. No Rockchip proprietary packer is
# needed: sgdisk + dd reproduce the Rockchip boot layout exactly.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in sgdisk dd truncate sha256sum awk; do need "$t"; done

LOADER_START=64        # Rockchip BootROM: idbloader at LBA 64
UBOOT_START=16384      # 0x4000, U-Boot proper
BOOT_START=32768       # 0x8000, first GPT partition

BUILD_ID="${GIT_SHA:-$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo local)}"
DISK="$OUT_DIR/cd1000-alpine-$BUILD_ID.img"

BOOT_BYTES="$(to_bytes "$BOOT_SIZE")"
ROOT_BYTES="$(to_bytes "$ROOTFS_SIZE")"
DISK_BYTES=$(( BOOT_BYTES + ROOT_BYTES + 64 * 1024 * 1024 ))

log "creating GPT disk image ($DISK, $(( DISK_BYTES / 1024 / 1024 )) MiB)"
truncate -s "$DISK_BYTES" "$DISK"
sgdisk -Z "$DISK" >/dev/null
sgdisk -a 1 \
    -n "1:${BOOT_START}:+${BOOT_SIZE}" -t 1:8300 -c 1:boot \
    -n "2:0:+${ROOTFS_SIZE}"            -t 2:8300 -c 2:rootfs \
    "$DISK" >/dev/null

P1_START="$(sgdisk -i 1 "$DISK" | awk '/First sector/ {gsub(/,/, "", $3); print $3}')"
P2_START="$(sgdisk -i 2 "$DISK" | awk '/First sector/ {gsub(/,/, "", $3); print $3}')"
[ -n "$P1_START" ] && [ -n "$P2_START" ] || die "failed to read partition offsets"

dd if="$OUT_DIR/MiniLoaderAll.bin" of="$DISK" bs=512 seek="$LOADER_START" conv=notrunc status=none
dd if="$OUT_DIR/uboot.img"         of="$DISK" bs=512 seek="$UBOOT_START"   conv=notrunc status=none
dd if="$OUT_DIR/boot.img"          of="$DISK" bs=512 seek="$P1_START"      conv=notrunc status=none
dd if="$OUT_DIR/rootfs.img"        of="$DISK" bs=512 seek="$P2_START"      conv=notrunc status=none

log "checksums + flash notes"
( cd "$OUT_DIR" && sha256sum ./*.img Image initramfs rk3528-cd1000-linux.dtb \
    MiniLoaderAll.bin uboot.img > SHA256SUMS )
{
    printf '# CD1000 standalone Alpine — %s\n' "$BUILD_ID"
    printf '# boot  p1 @ LBA %s (%s),  rootfs p2 @ LBA %s (%s)\n' \
           "$P1_START" "$BOOT_SIZE" "$P2_START" "$ROOTFS_SIZE"
    printf '#\n'
    printf '# rkdeveloptool:\n'
    printf '#   rkdeveloptool db MiniLoaderAll.bin\n'
    printf '#   rkdeveloptool wl 0 %s\n' "$(basename "$DISK")"
    printf '#   rkdeveloptool rd\n'
    printf '#\n'
    printf '# or raw write:  sudo dd if=%s of=/dev/sdX bs=4M status=progress conv=fsync\n' \
           "$(basename "$DISK")"
} > "$OUT_DIR/flash.txt"

printf 'disk image: %s\n' "$DISK"
cat "$OUT_DIR/SHA256SUMS"
