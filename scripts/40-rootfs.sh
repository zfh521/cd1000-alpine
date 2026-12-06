#!/usr/bin/env bash
# Build Alpine rootfs, initramfs and the two ext4 partition images.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in docker cpio gzip openssl mke2fs sha256sum tar; do need "$t"; done

RF="$WORK_DIR/rootfs"
IRD="$WORK_DIR/initramfs"
BOOT="$WORK_DIR/boot"
mkdir -p "$RF" "$IRD/bin" "$BOOT/extlinux" "$OUT_DIR"

log "Alpine $ALPINE_VERSION aarch64 base rootfs"
CID="$(docker create --platform linux/arm64 "alpine:$ALPINE_BRANCH")"
docker export "$CID" | maybe_sudo tar -xf - -C "$RF"
docker rm -f "$CID" >/dev/null

log "installing packages from rootfs/apk-world.txt"
PKGS="$(tr '\n' ' ' < "$ROOT/rootfs/apk-world.txt")"
docker run --rm --platform linux/arm64 -v "$RF:/rootfs" "alpine:$ALPINE_BRANCH" \
    sh -c "apk add --root /rootfs --arch $ALPINE_ARCH --no-cache --initdb $PKGS"

log "applying rootfs overlay and root password"
# The base rootfs files are root-owned (docker export, extracted with sudo),
# so every write into it must run as root too.
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$RF/"
maybe_sudo mkdir -p "$RF/etc/ssh/sshd_config.d"
HASH="$(openssl passwd -6 alpine)"
docker run --rm --platform linux/arm64 -v "$RF:/rootfs" -e CD_HASH="$HASH" \
    "alpine:$ALPINE_BRANCH" sh -c \
    'sed -i "s|^root:[^:]*:|root:${CD_HASH}:|" /rootfs/etc/shadow'

log "building initramfs (busybox-static + /init)"
docker run --rm --platform linux/arm64 -v "$IRD:/ird" "alpine:$ALPINE_BRANCH" sh -c '
    apk add --no-cache busybox-static >/dev/null 2>&1
    if [ -f /bin/busybox.static ]; then cp /bin/busybox.static /ird/bin/busybox
    else cp /bin/busybox /ird/bin/busybox; fi
'
cp "$ROOT/initramfs/init" "$IRD/init"

# Files inside the images must be root-owned. Leave $BOOT alone until AFTER
# the copies below: chowning it to root:root 0755 here makes the unprivileged
# `cp` in CI fail with "Permission denied".
maybe_sudo chown -R 0:0 "$RF" "$IRD"
maybe_sudo chmod 0755 "$IRD/init" "$IRD/bin/busybox"

( cd "$IRD" && find . -print0 | cpio --null -o -H newc | gzip -9 > "$OUT_DIR/initramfs" )

log "creating boot partition image ($BOOT_SIZE)"
cp "$OUT_DIR/Image" "$OUT_DIR/rk3528-cd1000-linux.dtb" "$OUT_DIR/initramfs" "$BOOT/"
cp "$ROOT/boot/extlinux.conf" "$BOOT/extlinux/extlinux.conf"
maybe_sudo chown -R 0:0 "$BOOT"
maybe_sudo mke2fs -t ext4 -F -q -L boot -b 4096 -d "$BOOT" \
    "$OUT_DIR/boot.img" "$BOOT_SIZE"

log "creating rootfs partition image ($ROOTFS_SIZE)"
maybe_sudo mke2fs -t ext4 -F -q -L alpine_root -b 4096 -m 1 \
    -O ^metadata_csum,^64bit,^orphan_file \
    -E lazy_itable_init=1,lazy_journal_init=1 \
    -d "$RF" "$OUT_DIR/rootfs.img" "$ROOTFS_SIZE"

sha256sum "$OUT_DIR/boot.img" "$OUT_DIR/rootfs.img" "$OUT_DIR/initramfs"
