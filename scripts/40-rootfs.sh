#!/usr/bin/env bash
# Build Alpine rootfs, initramfs, the ext4 boot image and the read-only
# squashfs rootfs image. The writable layer (p4 userdata) is created on first
# boot by initramfs/init and is deliberately not produced here.
set -euo pipefail
# mke2fs lives in /usr/sbin, which some host shells omit from a non-root PATH.
PATH="$PATH:/usr/sbin:/sbin"
export PATH
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in curl cpio gzip openssl mke2fs mksquashfs sha256sum tar; do need "$t"; done
# arm64 minirootfs packages are installed in-place via chroot + qemu instead of
# `docker run --platform linux/arm64` (which needs a working docker daemon and,
# on the build host, is an extra moving part). qemu-aarch64-static is a static
# x86 binary copied into the arm64 rootfs so `chroot` can run its binaries.
QEMU_STATIC="$(command -v qemu-aarch64-static || true)"
[ -n "$QEMU_STATIC" ] || die "qemu-aarch64-static missing (apt install qemu-user-static)"

RF="$WORK_DIR/rootfs"
IRD="$WORK_DIR/initramfs"
BOOT="$WORK_DIR/boot"
mkdir -p "$RF" "$IRD/bin" "$BOOT/extlinux" "$OUT_DIR"

# The minirootfs tarball is fetched + checksum-verified by 05-fetch-rootfs.sh,
# which build.sh runs before any compilation (and CI runs as its own early
# step). Call it here too so this script stays safe to run standalone.
"$ROOT/scripts/05-fetch-rootfs.sh"
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
TARBALL="$WORK_DIR/$MINIROOTFS"

log "unpacking minirootfs into rootfs staging"
maybe_sudo tar -xzf "$TARBALL" -C "$RF"

# Make the arm64 rootfs executable in-place: drop the static qemu into it and
# chroot through it. No docker daemon needed. Remove it again before packaging
# so it never lands in the shipped rootfs.
maybe_sudo cp "$QEMU_STATIC" "$RF/usr/bin/qemu-aarch64-static"
chroot_apk() { maybe_sudo chroot "$RF" /usr/bin/qemu-aarch64-static /sbin/apk "$@"; }

log "installing packages from rootfs/apk-world.txt (chroot + qemu)"
PKGS="$(tr '\n' ' ' < "$ROOT/rootfs/apk-world.txt")"
chroot_apk add --no-cache $PKGS

log "applying rootfs overlay and root password"
# The base rootfs files are root-owned (minirootfs tar extracted with sudo),
# so every write into it must run as root too.
maybe_sudo cp -a "$ROOT/rootfs/overlay/." "$RF/"
maybe_sudo mkdir -p "$RF/etc/ssh/sshd_config.d"
HASH="$(openssl passwd -6 alpine)"
# plain text rewrite of /etc/shadow — no arm64 execution required
maybe_sudo sed -i "s|^root:[^:]*:|root:${HASH}:|" "$RF/etc/shadow"

log "building initramfs (busybox-static + real mke2fs + /init)"
# busybox-static and e2fsprogs are already in apk-world.txt, so the installed
# rootfs has everything we need. Copy the binaries out of $RF; resolve mke2fs's
# shared libraries with `ldd` run under the same qemu chroot (it must see the
# arm64 rootfs's linker + libs), then mirror them at identical paths in $IRD.
maybe_sudo mkdir -p "$IRD/sbin" "$IRD/lib" "$IRD/usr/lib" "$IRD/etc"
if [ -f "$RF/bin/busybox.static" ]; then
    maybe_sudo cp "$RF/bin/busybox.static" "$IRD/bin/busybox"
else
    maybe_sudo cp "$RF/bin/busybox" "$IRD/bin/busybox"
fi
# busybox-static has NO mke2fs applet ("mke2fs: applet not found"), so the
# first-boot formatting of p4 must use the real e2fsprogs binary.
maybe_sudo cp "$RF/sbin/mke2fs" "$IRD/sbin/mke2fs"
maybe_sudo cp "$RF/etc/mke2fs.conf" "$IRD/etc/mke2fs.conf" 2>/dev/null || :
MKE2FS_LIBS="$(maybe_sudo chroot "$RF" /usr/bin/qemu-aarch64-static /bin/sh -c \
    'ldd /sbin/mke2fs' | grep -oE '/[^ ]+' | sort -u || true)"
for f in $MKE2FS_LIBS; do
    maybe_sudo mkdir -p "$IRD$(dirname "$f")"
    maybe_sudo cp "$RF$f" "$IRD$f"
done
# qemu was only needed to build; do not ship it inside the rootfs image.
maybe_sudo rm -f "$RF/usr/bin/qemu-aarch64-static"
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
