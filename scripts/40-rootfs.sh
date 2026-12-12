#!/usr/bin/env bash
# Build the Alpine BASE rootfs (p3), the initramfs and the ext4 boot image.
# Board-specific content is deliberately NOT handled here: 45-vendor.sh builds
# the p4 squashfs independently from $VENDOR_STAGE (filled by 30-kernel.sh and
# 35-aic8800.sh) plus the local apk repository handed off below.
#
# p3 rootfs.img = Alpine minirootfs + minimal OpenRC bootstrap only. The
# writable layer (p5 userdata) is created on first boot by initramfs/init and
# is also not produced here.
#
# Package installation is NOT done at build time. The local apk repository is
# generated in $RF only long enough to bootstrap OpenRC, then moved out to
# $WORK_DIR/apk-repo so 45-vendor.sh can ship it in vendor. The remaining
# packages are installed by cd1000-firstboot on first boot into the p5 overlay.
# Only the files needed by the initramfs are extracted from the apks here.
set -euo pipefail
# mke2fs lives in /usr/sbin, which some host shells omit from a non-root PATH.
PATH="$PATH:/usr/sbin:/sbin"
export PATH
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in cpio gzip mke2fs mksquashfs sha256sum tar; do need "$t"; done
# alpine-uboot apks are aarch64; chroot needs the static qemu binary. No docker
# daemon and no binfmt_misc registration are required for this path.
QEMU_STATIC="$(command -v qemu-aarch64-static || true)"
[ -n "$QEMU_STATIC" ] || die "qemu-aarch64-static missing (apt install qemu-user-static)"

RF="$WORK_DIR/rootfs"
IRD="$WORK_DIR/initramfs"
BOOT="$WORK_DIR/boot"
EX="$WORK_DIR/initramfs-payload"
APK_DIR="$WORK_DIR/apks/aarch64"
# Handoff to 45-vendor.sh: a ready-made local repository (APKINDEX included).
APK_REPO_HOME="$WORK_DIR/apk-repo"
for d in "$RF" "$IRD" "$BOOT" "$EX" "$APK_REPO_HOME"; do assert_in_work "$d"; done

# Both scripts are idempotent: CI calls them early so a bad URL fails fast,
# build.sh calls them again here for standalone invocations.
"$ROOT/scripts/05-fetch-rootfs.sh"
"$ROOT/scripts/06-fetch-apks.sh"
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
TARBALL="$WORK_DIR/$MINIROOTFS"

[ -d "$APK_DIR" ] || die "local apk cache missing: $APK_DIR"
[ -n "$(ls -1 "$APK_DIR"/*.apk 2>/dev/null)" ] || die "no .apk files in $APK_DIR"

maybe_sudo rm -rf "$RF" "$IRD" "$BOOT" "$EX"
mkdir -p "$IRD/bin" "$IRD/sbin" "$IRD/etc" "$IRD/lib" "$IRD/usr/lib" \
    "$BOOT/extlinux" "$EX" "$OUT_DIR"
maybe_sudo mkdir -p "$RF/var/cache/apk"

log "unpacking minirootfs into rootfs staging (Alpine base only)"
maybe_sudo tar -xzf "$TARBALL" -C "$RF"

log "installing local apk cache from alpine-uboot tarball"
# apk expands a local repository as <repo>/<arch>/APKINDEX.tar.gz, so keep the
# apks in an aarch64/ subdir. --rewrite-arch is needed because some of the
# bundled packages (e.g. bridge) are noarch and would otherwise be looked up
# under /var/cache/apk/noarch/, which we do not ship.
# The repo is staged inside $RF first because `apk index` and the OpenRC
# bootstrap both run in the qemu chroot; it is handed off to 45-vendor.sh
# afterwards so rootfs.img remains a pure Alpine base.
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

log "handing off local apk repository to 45-vendor.sh"
# Move, not copy: the Alpine base must not ship /var/cache/apk. 45-vendor.sh
# reads $APK_REPO_HOME/apk and places it at the same runtime path in p4.
maybe_sudo rm -rf "$APK_REPO_HOME/apk"
maybe_sudo mkdir -p "$APK_REPO_HOME"
maybe_sudo mv "$RF/var/cache/apk" "$APK_REPO_HOME/apk"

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

maybe_sudo chown -R 0:0 "$RF" "$IRD"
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
# compressed content. ROOTFS_SIZE only sizes the GPT partition in parameter.txt.
# -noappend is required so a rebuild replaces, rather than appends to, an old
# image left in out/. Run as root because /etc/shadow is 0600 root-owned.
maybe_sudo mksquashfs "$RF" "$OUT_DIR/rootfs.img" \
    -noappend -comp xz -b 1M -quiet

sha256sum "$OUT_DIR/boot.img" "$OUT_DIR/rootfs.img" "$OUT_DIR/initramfs"
