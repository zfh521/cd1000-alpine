#!/usr/bin/env bash
# Build the boot assets produced at build time: the initramfs and the ext4
# boot partition image (kernel Image, DTB, extlinux.conf, boot.scr, logo).
# These are startup payloads, not filesystem content, so they are kept out of
# 40-rootfs.sh (stock Alpine base) and 45-vendor.sh (board layer).
#
# busybox has no mke2fs applet, so the real e2fsprogs binary and its musl/e2fs
# libraries are extracted straight from the local apks into the initramfs.
# libeconf is required by libblkid.so.1 (mke2fs probes the block device);
# omitting it makes the first-boot p5 format fail with a relocation error.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
# mke2fs lives in /usr/sbin, which some host shells omit from a non-root PATH.
PATH="$PATH:/usr/sbin:/sbin"
export PATH
for t in cpio gzip mke2fs sha256sum tar; do need "$t"; done

IRD="$WORK_DIR/initramfs"
BOOT="$WORK_DIR/boot"
EX="$WORK_DIR/initramfs-payload"
APK_DIR="$WORK_DIR/apks/aarch64"
for d in "$IRD" "$BOOT" "$EX"; do assert_in_work "$d"; done

"$ROOT/scripts/06-fetch-apks.sh"
[ -d "$APK_DIR" ] || die "local apk cache missing: $APK_DIR"

log "building initramfs (dynamic busybox + real mke2fs from local apks)"
maybe_sudo rm -rf "$IRD" "$BOOT" "$EX"
mkdir -p "$IRD/bin" "$IRD/sbin" "$IRD/etc" "$IRD/lib" "$IRD/usr/lib" \
    "$BOOT/extlinux" "$EX" "$OUT_DIR"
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

maybe_sudo chown -R 0:0 "$IRD"
maybe_sudo chmod 0755 "$IRD/init" "$IRD/bin/busybox" "$IRD/sbin/mke2fs"
( cd "$IRD" && find . -print0 | cpio --null -o -H newc | gzip -9 > "$OUT_DIR/initramfs" )

log "creating boot partition image ($BOOT_SIZE)"
cp "$OUT_DIR/Image" "$OUT_DIR/rk3528-cd1000-linux.dtb" \
   "$OUT_DIR/rk3528-cd1000-linux-novop.dtb" "$OUT_DIR/initramfs" "$BOOT/"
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

sha256sum "$OUT_DIR/boot.img" "$OUT_DIR/initramfs"
