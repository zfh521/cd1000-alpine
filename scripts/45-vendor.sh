#!/usr/bin/env bash
# Build the read-only p4 vendor squashfs. Deliberately a separate step from
# 40-rootfs.sh: this script owns board-specific content, while 40-rootfs.sh
# only produces the Alpine base rootfs, initramfs and boot image.
#
# Inputs produced by earlier steps:
#   $VENDOR_STAGE/lib/modules/...   30-kernel.sh (in-tree) + 35-aic8800.sh (ko)
#   $VENDOR_STAGE/lib/firmware/...  35-aic8800.sh
#   $WORK_DIR/apk-repo/apk          local apk repository handed off by 40-rootfs.sh
#   $WORK_DIR/rootfs/etc/shadow     Alpine base shadow (this script sets root's hash)
#   $ROOT/rootfs/overlay/           board configuration
#   $ROOT/rootfs/apk-world.txt      first-boot package list
#
# Output: $OUT_DIR/vendor.img (squashfs/xz). The p3 rootfs staging is only read,
# never modified, so the Alpine base stays free of board-specific files.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in mksquashfs openssl sha256sum; do need "$t"; done

VF="$VENDOR_STAGE"
APK_REPO_HOME="$WORK_DIR/apk-repo"
RF="$WORK_DIR/rootfs"
assert_in_work "$VF"
assert_in_work "$APK_REPO_HOME"

KREL_FILE="$OUT_DIR/kernel-release.txt"
[ -f "$KREL_FILE" ] || die "missing $KREL_FILE (kernel must build first)"
KREL="$(cat "$KREL_FILE")"
[ -d "$VF/lib/modules/$KREL" ] || \
    die "no modules at $VF/lib/modules/$KREL (run 30-kernel.sh first)"
[ -f "$APK_REPO_HOME/apk/aarch64/APKINDEX.tar.gz" ] || \
    die "incomplete apk repository at $APK_REPO_HOME/apk (run 40-rootfs.sh first)"
[ -f "$RF/etc/shadow" ] || \
    die "Alpine base shadow missing at $RF/etc/shadow (run 40-rootfs.sh first)"
[ -f "$ROOT/rootfs/apk-world.txt" ] || die "missing $ROOT/rootfs/apk-world.txt"

log "adding board configuration into vendor staging"
# 30-kernel.sh / 35-aic8800.sh own lib/. Never wipe $VF itself — only replace
# the subtrees this script owns, so cached modules and firmware survive.
maybe_sudo rm -rf "$VF/usr/share/cd1000" "$VF/etc"
maybe_sudo mkdir -p "$VF/usr/share/cd1000/overlay"
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$VF/usr/share/cd1000/overlay/"
maybe_sudo cp "$ROOT/rootfs/apk-world.txt" "$VF/usr/share/cd1000/apk-world.txt"
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$VF/"
maybe_sudo mkdir -p "$VF/etc"

log "installing offline apk repository into vendor"
maybe_sudo rm -rf "$VF/var/cache/apk"
maybe_sudo mkdir -p "$VF/var/cache"
maybe_sudo cp -a "$APK_REPO_HOME/apk" "$VF/var/cache/apk"

log "setting root password in vendor's /etc/shadow"
# vendor's /etc/shadow wins over the Alpine base one (higher-priority lowerdir).
# Copy the base file first so all other accounts stay intact.
maybe_sudo cp "$RF/etc/shadow" "$VF/etc/shadow"
HASH="$(openssl passwd -6 alpine)"
maybe_sudo sed -i "s|^root:[^:]*:|root:${HASH}:|" "$VF/etc/shadow"

maybe_sudo chown -R 0:0 "$VF"

log "creating read-only vendor partition image (squashfs/xz, $VENDOR_SIZE hint)"
# squashfs has no fixed size; VENDOR_SIZE only sizes the GPT partition.
maybe_sudo mksquashfs "$VF" "$OUT_DIR/vendor.img" \
    -noappend -comp xz -b 1M -quiet
sha256sum "$OUT_DIR/vendor.img"
