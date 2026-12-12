#!/usr/bin/env bash
# Build p3 = the STOCK Alpine minirootfs, byte-for-byte from the official
# tarball. No packages are added and no file is modified: board-specific
# content (OpenRC bootstrap, config, apk repo, modules, firmware) all lives in
# the vendor image built by 45-vendor.sh. At boot the initramfs stacks p4
# vendor over p3 as a higher-priority overlayfs lowerdir, so the stock base
# plus board layer together look like a complete system.
#
# This script deliberately does NOT do:
#   - apk index / OpenRC bootstrap (moved to 45-vendor.sh)
#   - initramfs / boot.img / boot.scr (moved to 42-boot.sh)
#   - the writable userdata partition (created on first boot by initramfs)
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in mksquashfs sha256sum tar; do need "$t"; done

RF="$WORK_DIR/rootfs"
assert_in_work "$RF"

"$ROOT/scripts/05-fetch-rootfs.sh"
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
TARBALL="$WORK_DIR/$MINIROOTFS"

log "unpacking stock Alpine minirootfs into rootfs staging (no modifications)"
maybe_sudo rm -rf "$RF"
maybe_sudo mkdir -p "$RF"
maybe_sudo tar -xzf "$TARBALL" -C "$RF"
maybe_sudo chown -R 0:0 "$RF"

log "creating read-only rootfs partition image (squashfs/xz, $ROOTFS_SIZE hint)"
# squashfs has no fixed size: the image is exactly as large as its compressed
# content. ROOTFS_SIZE only sizes the GPT partition in parameter.txt. -noappend
# replaces any stale image left in out/ by a previous build.
maybe_sudo mksquashfs "$RF" "$OUT_DIR/rootfs.img" \
    -noappend -comp xz -b 1M -quiet

sha256sum "$OUT_DIR/rootfs.img"
