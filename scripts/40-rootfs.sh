#!/usr/bin/env bash
# Build Alpine rootfs, initramfs, the ext4 boot image and the read-only
# squashfs rootfs image. The writable layer (p4 userdata) is created on first
# boot by initramfs/init and is deliberately not produced here.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in curl docker cpio gzip openssl mke2fs mksquashfs sha256sum tar; do need "$t"; done

RF="$WORK_DIR/rootfs"
IRD="$WORK_DIR/initramfs"
BOOT="$WORK_DIR/boot"
mkdir -p "$RF" "$IRD/bin" "$BOOT/extlinux" "$OUT_DIR"

# Use the official minirootfs tarball, NOT the `alpine:X.Y` container image.
# The container image is container-optimised: /etc/init.d is removed entirely,
# which breaks OpenRC (`Service 'hwdrivers' needs non existent service 'dev'`).
# The minirootfs is the real, unmodified base system with a complete /etc/init.d.
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
MINIROOTFS_URL="https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/releases/${ALPINE_ARCH}/${MINIROOTFS}"
# Alpine releases do not publish a directory-level SHA256SUMS: each release
# file has its own `<filename>.sha256` sibling ("<hex>  <filename>"). We pin that
# hash in sources/manifest.env so a transient 404 on the CDN's checksum file
# cannot fail the build; the online .sha256 is only an optional cross-check.
TARBALL="$WORK_DIR/$MINIROOTFS"

log "downloading official Alpine minirootfs ($ALPINE_VERSION $ALPINE_ARCH)"
if [ ! -f "$TARBALL" ]; then
    # --retry-all-errors also retries transient CDN 404s; log the exact URL on
    # failure so the next report identifies *which* fetch 404'd.
    curl -fsSL --retry 3 --retry-all-errors --retry-delay 3 \
        "$MINIROOTFS_URL" -o "$TARBALL" \
        || die "failed to download minirootfs: $MINIROOTFS_URL"
fi

EXPECT="${ALPINE_MINIROOTFS_SHA256:-}"
if [ -z "$EXPECT" ]; then
    EXPECT="$(curl -fsSL --retry 3 --retry-all-errors --retry-delay 3 \
        "${MINIROOTFS_URL}.sha256" | awk 'NR==1 {print $1}')" \
        || die "failed to download checksum: ${MINIROOTFS_URL}.sha256"
fi
[ -n "$EXPECT" ] || die "no SHA256 for $MINIROOTFS (set ALPINE_MINIROOTFS_SHA256 in manifest.env)"
ACTUAL="$(sha256sum "$TARBALL" | awk '{print $1}')"
[ "$ACTUAL" = "$EXPECT" ] || die "minirootfs checksum mismatch: expected $EXPECT, got $ACTUAL"
log "minirootfs checksum verified ($ACTUAL)"

log "unpacking minirootfs into rootfs staging"
maybe_sudo tar -xzf "$TARBALL" -C "$RF"

log "installing packages from rootfs/apk-world.txt"
PKGS="$(tr '\n' ' ' < "$ROOT/rootfs/apk-world.txt")"
docker run --rm --platform linux/arm64 -v "$RF:/rootfs" "alpine:$ALPINE_BRANCH" \
    sh -c "apk add --root /rootfs --arch $ALPINE_ARCH --no-cache --initdb $PKGS"

log "applying rootfs overlay and root password"
# The base rootfs files are root-owned (minirootfs tar extracted with sudo),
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

log "creating read-only rootfs partition image (squashfs/xz, $ROOTFS_SIZE hint)"
# squashfs has no fixed partition size: the image is exactly as large as its
# compressed content. ROOTFS_SIZE only sizes the GPT partition in parameter.txt.
# -noappend is required so a rebuild replaces, rather than appends to, an old
# image left in out/. Run as root because /etc/shadow is 0600 root-owned.
maybe_sudo mksquashfs "$RF" "$OUT_DIR/rootfs.img" \
    -noappend -comp xz -b 1M -quiet

sha256sum "$OUT_DIR/boot.img" "$OUT_DIR/rootfs.img" "$OUT_DIR/initramfs"
