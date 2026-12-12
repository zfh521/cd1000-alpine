#!/usr/bin/env bash
# Build Alpine rootfs, vendor, initramfs, the ext4 boot image and the two
# read-only squashfs images. The writable layer (p5 userdata) is created on
# first boot by initramfs/init and is deliberately not produced here.
#
# Two read-only squashfs layers, both used as overlayfs lowerdirs:
#   p3 rootfs.img = Alpine minirootfs + the minimal OpenRC bootstrap only
#   p4 vendor.img = ALL board-specific content added at build time:
#                   rootfs/overlay config, apk-world.txt, local apk repo,
#                   kernel modules, AIC8800 firmware, root password
# initramfs composes them as lowerdir=/vendor:/lower, so vendor overrides the
# Alpine base at identical paths while their directories merge (e.g. /etc/init.d
# from openrc in rootfs + cd1000 services in vendor). Runtime paths such as
# /var/cache/apk and /usr/share/cd1000 therefore stay unchanged.
#
# Package installation is NOT done at build time. The apks/ directory of the
# official alpine-uboot image is shipped in vendor as /var/cache/apk, and a
# first-boot OpenRC service installs those packages into the p5 overlay. Only
# the files needed by the initramfs are extracted from the apks here.
set -euo pipefail
# mke2fs lives in /usr/sbin, which some host shells omit from a non-root PATH.
PATH="$PATH:/usr/sbin:/sbin"
export PATH
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in curl cpio gzip openssl mke2fs mksquashfs sha256sum tar; do need "$t"; done
# alpine-uboot apks are aarch64; chroot needs the static qemu binary. No docker
# daemon and no binfmt_misc registration are required for this path.
QEMU_STATIC="$(command -v qemu-aarch64-static || true)"
[ -n "$QEMU_STATIC" ] || die "qemu-aarch64-static missing (apt install qemu-user-static)"

RF="$WORK_DIR/rootfs"
VF="$WORK_DIR/vendor"
IRD="$WORK_DIR/initramfs"
BOOT="$WORK_DIR/boot"
EX="$WORK_DIR/initramfs-payload"
APK_DIR="$WORK_DIR/apks/aarch64"
MODULES_SAVE="$WORK_DIR/rootfs-modules-save"
# 30-kernel.sh / 35-aic8800.sh install kernel modules AND the AIC8800 firmware
# blobs into $RF before this script resets it. Save both trees and restore them
# into the VENDOR staging below, not back into the Alpine base.
FIRMWARE_SAVE="$WORK_DIR/rootfs-firmware-save"
for d in "$RF" "$VF" "$IRD" "$BOOT" "$EX" "$MODULES_SAVE" "$FIRMWARE_SAVE"; do assert_in_work "$d"; done

# Both scripts are idempotent: CI calls them early so a bad URL fails fast,
# build.sh calls them again here for standalone invocations.
"$ROOT/scripts/05-fetch-rootfs.sh"
"$ROOT/scripts/06-fetch-apks.sh"
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
TARBALL="$WORK_DIR/$MINIROOTFS"

[ -d "$APK_DIR" ] || die "local apk cache missing: $APK_DIR"
[ -n "$(ls -1 "$APK_DIR"/*.apk 2>/dev/null)" ] || die "no .apk files in $APK_DIR"

# 30-kernel.sh (or the CI kernel cache) installs /lib/modules into $RF, and
# 35-aic8800.sh adds the out-of-tree modules plus the AIC8800 firmware blobs.
# Save all of it before resetting the staging directory so none is lost from
# the final squashfs.
maybe_sudo rm -rf "$MODULES_SAVE" "$FIRMWARE_SAVE"
maybe_sudo mkdir -p "$MODULES_SAVE" "$FIRMWARE_SAVE"
if [ -d "$RF/lib/modules" ]; then
    maybe_sudo cp -a "$RF/lib/modules/." "$MODULES_SAVE/"
fi
if [ -d "$RF/lib/firmware" ]; then
    maybe_sudo cp -a "$RF/lib/firmware/." "$FIRMWARE_SAVE/"
fi

maybe_sudo rm -rf "$RF" "$VF" "$IRD" "$BOOT" "$EX"
mkdir -p "$IRD/bin" "$IRD/sbin" "$IRD/etc" "$IRD/lib" "$IRD/usr/lib" \
    "$BOOT/extlinux" "$EX" "$OUT_DIR"
maybe_sudo mkdir -p "$RF/var/cache/apk" "$VF/lib/modules" "$VF/lib/firmware"

log "unpacking minirootfs into rootfs staging (Alpine base only)"
maybe_sudo tar -xzf "$TARBALL" -C "$RF"

log "restoring kernel modules and AIC8800 firmware into vendor staging"
maybe_sudo cp -a "$MODULES_SAVE/." "$VF/lib/modules/"
maybe_sudo cp -a "$FIRMWARE_SAVE/." "$VF/lib/firmware/"
maybe_sudo rm -rf "$MODULES_SAVE" "$FIRMWARE_SAVE"

log "installing local apk cache from alpine-uboot tarball"
# apk expands a local repository as <repo>/<arch>/APKINDEX.tar.gz, so keep the
# apks in an aarch64/ subdir. --rewrite-arch is needed because some of the
# bundled packages (e.g. bridge) are noarch and would otherwise be looked up
# under /var/cache/apk/noarch/, which we do not ship.
# The repo is staged inside $RF first because `apk index` and the OpenRC
# bootstrap both run in the qemu chroot; it is moved to vendor afterwards.
maybe_sudo mkdir -p "$RF/var/cache/apk/aarch64"
maybe_sudo cp "$APK_DIR"/*.apk "$RF/var/cache/apk/aarch64/"
maybe_sudo cp "$QEMU_STATIC" "$RF/usr/bin/qemu-aarch64-static"
maybe_sudo chroot "$RF" /usr/bin/qemu-aarch64-static /bin/sh -c \
    'cd /var/cache/apk/aarch64 && apk index --rewrite-arch aarch64 -o APKINDEX.tar.gz *.apk'

# The official minirootfs has NO /sbin/openrc and NO /etc/init.d, but its
# inittab runs openrc. Install the minimum bootstrap from the local repo so
# the first-boot service can execute; everything else waits until boot. This
# bootstrap is part of the Alpine BASE (rootfs.img), not the vendor layer.
# --repositories-file /dev/null prevents apk from consulting the (network)
# repositories in /etc/apk/repositories, which are unusable in an offline CI
# chroot and were the cause of the first build failure.
log "installing OpenRC bootstrap from local apk cache"
maybe_sudo chroot "$RF" /usr/bin/qemu-aarch64-static /sbin/apk add \
    --no-cache --allow-untrusted --repositories-file /dev/null \
    --repository /var/cache/apk openrc
maybe_sudo rm -f "$RF/usr/bin/qemu-aarch64-static"

log "moving local apk repository into vendor staging"
maybe_sudo mkdir -p "$VF/var/cache"
maybe_sudo cp -a "$RF/var/cache/apk" "$VF/var/cache/apk"
maybe_sudo rm -rf "$RF/var/cache/apk"

log "applying board configuration into vendor staging (packages install on first boot)"
maybe_sudo mkdir -p "$VF/usr/share/cd1000/overlay"
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$VF/usr/share/cd1000/overlay/"
maybe_sudo cp "$ROOT/rootfs/apk-world.txt" "$VF/usr/share/cd1000/apk-world.txt"
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$VF/"
# vendor's /etc/shadow overrides the minirootfs one (overlay lowerdir priority);
# copy it from the base so all other accounts stay intact, then set root's hash.
maybe_sudo cp "$RF/etc/shadow" "$VF/etc/shadow"
HASH="$(openssl passwd -6 alpine)"
maybe_sudo sed -i "s|^root:[^:]*:|root:${HASH}:|" "$VF/etc/shadow"

log "building initramfs (dynamic busybox + real mke2fs from local apks)"
# busybox has no mke2fs applet, so the real e2fsprogs binary and its musl/e2fs
# libraries are extracted straight from the apks into the initramfs.
# libeconf is required by libblkid.so.1 (mke2fs probes the block device);
# omitting it makes the first-boot p5 format fail with a relocation error.
for pat in 'busybox-[0-9]*.apk' 'musl-[0-9]*.apk' 'e2fsprogs-[0-9]*.apk' \
           'e2fsprogs-libs-*.apk' 'libcom_err-*.apk' 'libblkid-*.apk' \
           'libuuid-*.apk' 'libeconf-*.apk'; do
    for a in "$APK_DIR"/$pat; do
        [ -f "$a" ] || continue
        tar -xzf "$a" -C "$EX"
    done
done
[ -f "$EX/bin/busybox" ] || die "busybox not found in local apks"
[ -f "$EX/sbin/mke2fs" ] || die "mke2fs not found in local apks"
# libeconf.so is dlopened by libblkid when mke2fs probes p5; a missing apk
# here would otherwise be skipped silently and break first boot at runtime.
[ -n "$(find "$EX" -name 'libeconf.so*' -print -quit)" ] \
    || die "libeconf.so not found in local apks (check $APK_DIR/libeconf-*.apk)"
cp "$EX/bin/busybox" "$IRD/bin/busybox"
cp "$EX/sbin/mke2fs" "$IRD/sbin/mke2fs"
cp "$EX/etc/mke2fs.conf" "$IRD/etc/mke2fs.conf"
cp -a "$EX/lib/." "$IRD/lib/"
cp -a "$EX/usr/lib/." "$IRD/usr/lib/"
cp "$ROOT/initramfs/init" "$IRD/init"

maybe_sudo chown -R 0:0 "$RF" "$VF" "$IRD"
maybe_sudo chmod 0755 "$IRD/init" "$IRD/bin/busybox" "$IRD/sbin/mke2fs"
( cd "$IRD" && find . -print0 | cpio --null -o -H newc | gzip -9 > "$OUT_DIR/initramfs" )

log "creating boot partition image ($BOOT_SIZE)"
cp "$OUT_DIR/Image" "$OUT_DIR/rk3528-cd1000-linux.dtb" "$OUT_DIR/initramfs" "$BOOT/"
cp "$ROOT/boot/extlinux.conf" "$BOOT/extlinux/extlinux.conf"

# U-Boot splash via boot.scr: wrap boot/boot.cmd as a legacy script image with
# mkimage. It MUST be the mkimage built from the pinned U-Boot 2017.09 tree
# (out/mkimage, saved by 20-uboot.sh), NOT the host's u-boot-tools: the device
# `source` finds the script body via a size table terminated by 0xffffffff,
# while mkimage 2025.01 writes 0x00000000 and makes `source` execute garbage.
# bootcmd (see the U-Boot bootenv patch) loads /boot.scr from p2 and sources it,
# which ext4loads the BMP into RAM and calls rockchip_show_bmp before sysboot.
# If either file is missing it falls back to a plain sysboot.
log "building boot.scr + installing splash BMP"
MKIIMAGE="${BOOT_MKIMAGE:-}"
if [ -z "$MKIIMAGE" ]; then
    for cand in "$OUT_DIR/mkimage" "$ROOT/prebuilt/mkimage"; do
        [ -x "$cand" ] && { MKIIMAGE="$cand"; break; }
    done
fi
[ -n "$MKIIMAGE" ] && [ -x "$MKIIMAGE" ] || die \
    "matching mkimage (U-Boot 2017.09) not found; 20-uboot.sh saves it to out/mkimage, or set BOOT_MKIMAGE. Do NOT use the host u-boot-tools (see KNOWN-ISSUES.md)."
"$MKIIMAGE" -A arm64 -O linux -T script -C none -n "CD1000 boot script" \
    -d "$ROOT/boot/boot.cmd" "$BOOT/boot.scr"
cp "$ROOT/board/logo/logo.bmp" "$BOOT/logo.bmp"

maybe_sudo chown -R 0:0 "$BOOT"
maybe_sudo mke2fs -t ext4 -F -q -L boot -b 4096 -d "$BOOT" \
    "$OUT_DIR/boot.img" "$BOOT_SIZE"

log "creating read-only rootfs partition image (squashfs/xz, $ROOTFS_SIZE hint)"
# squashfs has no fixed partition size: the image is exactly as large as its
# compressed content. ROOTFS_SIZE / VENDOR_SIZE only size the GPT partitions in
# parameter.txt. -noappend is required so a rebuild replaces, rather than
# appends to, an old image left in out/. Run as root because /etc/shadow is
# 0600 root-owned.
maybe_sudo mksquashfs "$RF" "$OUT_DIR/rootfs.img" \
    -noappend -comp xz -b 1M -quiet

log "creating read-only vendor partition image (squashfs/xz, $VENDOR_SIZE hint)"
maybe_sudo mksquashfs "$VF" "$OUT_DIR/vendor.img" \
    -noappend -comp xz -b 1M -quiet

sha256sum "$OUT_DIR/boot.img" "$OUT_DIR/rootfs.img" "$OUT_DIR/vendor.img" \
    "$OUT_DIR/initramfs"
