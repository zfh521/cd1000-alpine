#!/usr/bin/env bash
# Build the read-only p4 vendor squashfs — the single home for every
# board-specific / build-time-added file. p3 stays the STOCK Alpine minirootfs;
# the initramfs stacks p4 over p3 as a higher-priority overlayfs lowerdir, so
# these files appear at their normal paths (/sbin/openrc, /etc/init.d, ...).
#
# This script owns:
#   - the local apk repository (APKINDEX included) at /var/cache/apk
#   - the OpenRC bootstrap (/sbin/openrc, /etc/init.d, /etc/rc.conf, ...) which
#     the stock minirootfs lacks but its inittab calls
#   - board configuration from rootfs/overlay, apk-world.txt, root password
#   - kernel modules (30-kernel.sh) and AIC8800 firmware/ko (35-aic8800.sh)
# Inputs produced earlier:
#   $VENDOR_STAGE/lib/modules/...   30-kernel.sh (in-tree) + 35-aic8800.sh (ko)
#   $VENDOR_STAGE/lib/firmware/...  35-aic8800.sh
#   $WORK_DIR/apks/aarch64          local apk repository from 06-fetch-apks.sh
#   $WORK_DIR/rootfs/etc/shadow     stock Alpine shadow (this script sets root's hash)
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in mksquashfs openssl sha256sum tar; do need "$t"; done

VF="$VENDOR_STAGE"
APK_DIR="$WORK_DIR/apks/aarch64"
RF="$WORK_DIR/rootfs"
IDXROOT="$WORK_DIR/apk-index-root"
ORCROOT="$WORK_DIR/openrc-root"
assert_in_work "$VF"
assert_in_work "$IDXROOT"
assert_in_work "$ORCROOT"

KREL_FILE="$OUT_DIR/kernel-release.txt"
[ -f "$KREL_FILE" ] || die "missing $KREL_FILE (kernel must build first)"
KREL="$(cat "$KREL_FILE")"
[ -d "$VF/lib/modules/$KREL" ] || \
    die "no modules at $VF/lib/modules/$KREL (run 30-kernel.sh first)"
[ -n "$(ls -1 "$APK_DIR"/*.apk 2>/dev/null)" ] || \
    die "local apk cache missing at $APK_DIR (run 06-fetch-apks.sh first)"
[ -f "$RF/etc/shadow" ] || \
    die "stock Alpine shadow missing at $RF/etc/shadow (run 40-rootfs.sh first)"
[ -f "$ROOT/rootfs/apk-world.txt" ] || die "missing $ROOT/rootfs/apk-world.txt"

# apk index and the OpenRC bootstrap below use a throwaway Alpine chroot. It is
# a copy of the stock base, NOT $RF itself, so p3 stays unmodified.
QEMU_STATIC="${QEMU_STATIC_BIN:-$(command -v qemu-aarch64-static || true)}"
[ -n "$QEMU_STATIC" ] && [ -x "$QEMU_STATIC" ] || \
    die "qemu-aarch64-static not found (needed to run the aarch64 apk tool)"

log "generating local apk repository index (APKINDEX.tar.gz)"
maybe_sudo rm -rf "$IDXROOT"
maybe_sudo mkdir -p "$IDXROOT/var/cache/apk/aarch64"
maybe_sudo cp -a "$RF/." "$IDXROOT/"
maybe_sudo cp "$APK_DIR"/*.apk "$IDXROOT/var/cache/apk/aarch64/"
maybe_sudo cp "$QEMU_STATIC" "$IDXROOT/usr/bin/qemu-aarch64-static"
maybe_sudo chroot "$IDXROOT" /usr/bin/qemu-aarch64-static /bin/sh -c \
    'cd /var/cache/apk/aarch64 && apk index --rewrite-arch aarch64 -o APKINDEX.tar.gz *.apk'
maybe_sudo rm -f "$IDXROOT/usr/bin/qemu-aarch64-static"

log "installing offline apk repository into vendor"
maybe_sudo rm -rf "$VF/var/cache/apk"
maybe_sudo mkdir -p "$VF/var/cache"
maybe_sudo cp -a "$IDXROOT/var/cache/apk" "$VF/var/cache/apk"

log "staging OpenRC bootstrap apks (stock minirootfs has no /sbin/openrc)"
# Extract into a temp root first so /etc can be merged in a controlled order.
# openrc's .post-install is a no-op with no legacy rcS.d/rcL.d (true for a
# fresh minirootfs); openrc-user and libcap2 carry no install scripts, so a
# plain tar extraction is equivalent to `apk add openrc`. Strip apk metadata.
maybe_sudo rm -rf "$ORCROOT"
maybe_sudo mkdir -p "$ORCROOT"
for pat in 'openrc-[0-9]*.apk' 'libcap2-[0-9]*.apk'; do
    found=0
    for a in "$APK_DIR"/$pat; do
        [ -f "$a" ] || continue
        found=1
        maybe_sudo tar -xzf "$a" -C "$ORCROOT" \
            --exclude='.PKGINFO' --exclude='.SIGN.*' \
            --exclude='.post-*' --exclude='.pre-*' --exclude='.trigger*'
    done
    [ "$found" -eq 1 ] || die "missing apk for pattern $pat in $APK_DIR"
done
# openrc-user exists in Alpine 3.25 but was folded into the openrc main
# package in 3.21 (which already carries /sbin/openrc, /etc/init.d, rc.conf).
# Extract it only when present so both branches build without a hard requirement.
for a in "$APK_DIR"/openrc-user-[0-9]*.apk; do
    [ -f "$a" ] || continue
    maybe_sudo tar -xzf "$a" -C "$ORCROOT" \
        --exclude='.PKGINFO' --exclude='.SIGN.*' \
        --exclude='.post-*' --exclude='.pre-*' --exclude='.trigger*'
done
[ -f "$ORCROOT/sbin/openrc" ] || die "OpenRC apk extraction failed: sbin/openrc missing"
[ -f "$ORCROOT/etc/rc.conf" ] || die "OpenRC apk extraction failed: etc/rc.conf missing"

log "merging OpenRC + board configuration into vendor /etc"
# 30-kernel.sh / 35-aic8800.sh own lib/. Never wipe $VF itself — only rebuild
# the subtrees this script owns, so cached modules and firmware survive.
# Merge order: OpenRC defaults first, then board overlay on top (same-name
# files such as inittab are ours; OpenRC's init.d/rc.conf fill the gaps).
maybe_sudo rm -rf "$VF/etc" "$VF/usr/share/cd1000"
maybe_sudo mkdir -p "$VF/etc" "$VF/sbin" "$VF/bin" "$VF/lib" "$VF/usr"
maybe_sudo cp -a "$ORCROOT/etc/." "$VF/etc/"
[ -d "$ORCROOT/sbin" ] && maybe_sudo cp -a "$ORCROOT/sbin/." "$VF/sbin/"
[ -d "$ORCROOT/bin" ]  && maybe_sudo cp -a "$ORCROOT/bin/."  "$VF/bin/"
[ -d "$ORCROOT/lib" ]  && maybe_sudo cp -a "$ORCROOT/lib/."  "$VF/lib/"
[ -d "$ORCROOT/usr" ]  && maybe_sudo cp -a "$ORCROOT/usr/."  "$VF/usr/"
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$VF/"

log "building cd1000-wdt-feed (watchdog feeder with pretimeout panic)"
# The stock busybox watchdog applet cannot set WDIOC_SETPRETIMEOUT. A tiny
# static helper opens /dev/watchdog, arms a pretimeout (which makes dw_wdt
# raise a first-stage IRQ -> kernel panic governor -> dmesg-ramoops in pstore)
# and pings forever. Static so it runs on the musl-based Alpine rootfs.
CC="${CROSS_COMPILE}gcc"
need "$CC"
mkdir -p "$WORK_DIR/tools-build"
# Preflight the C library headers BEFORE compiling. A cross compiler installed
# with --no-install-recommends lacks the target libc dev headers
# (libc6-dev-arm64-cross): it then falls back to the host's /usr/include and
# fails with a confusing "bits/libc-header-start.h: No such file". Fail early
# with an actionable message instead.
if ! printf '#include <stdio.h>\n#include <unistd.h>\nint main(void){return 0;}\n' \
        | "$CC" -x c - -o "$WORK_DIR/tools-build/.cc-probe" >/dev/null 2>&1; then
    die "cross toolchain $CC cannot find target libc headers (stdio.h/unistd.h). Install libc6-dev-arm64-cross (CI: add it to the apt list explicitly; --no-install-recommends drops gcc-aarch64-linux-gnu's recommends)."
fi
rm -f "$WORK_DIR/tools-build/.cc-probe"
# Prefer the toolchain's own linux/watchdog.h; fall back to the kernel tree's
# uapi header if the CI image lacks linux-libc-dev.
K_uapi="$SRC_DIR/kernel/include/uapi"
if echo '#include <linux/watchdog.h>' | "$CC" -E - >/dev/null 2>&1; then
    WDT_INC=""
else
    WDT_INC="-I$K_uapi"
fi
"$CC" -O2 -static $WDT_INC -o "$WORK_DIR/tools-build/cd1000-wdt-feed" \
    "$ROOT/tools/cd1000-wdt-feed.c"
maybe_sudo install -m 0755 "$WORK_DIR/tools-build/cd1000-wdt-feed" \
    "$VF/usr/local/sbin/cd1000-wdt-feed"
file "$WORK_DIR/tools-build/cd1000-wdt-feed" 2>/dev/null || true

maybe_sudo mkdir -p "$VF/usr/share/cd1000/overlay"
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$VF/usr/share/cd1000/overlay/"
maybe_sudo cp "$ROOT/rootfs/apk-world.txt" "$VF/usr/share/cd1000/apk-world.txt"

log "setting root password in vendor's /etc/shadow"
# vendor's /etc/shadow wins over the stock base one (higher-priority lowerdir).
# Copy the base file first so all other accounts stay intact.
maybe_sudo cp "$RF/etc/shadow" "$VF/etc/shadow"
HASH="$(openssl passwd -6 alpine)"
maybe_sudo sed -i "s|^root:[^:]*:|root:${HASH}:|" "$VF/etc/shadow"

maybe_sudo chown -R 0:0 "$VF"
maybe_sudo rm -rf "$IDXROOT" "$ORCROOT"

log "creating read-only vendor partition image (squashfs/xz, $VENDOR_SIZE hint)"
# squashfs has no fixed size; VENDOR_SIZE only sizes the GPT partition.
maybe_sudo mksquashfs "$VF" "$OUT_DIR/vendor.img" \
    -noappend -comp xz -b 1M -quiet
sha256sum "$OUT_DIR/vendor.img"
