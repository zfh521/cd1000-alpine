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

# The minirootfs tarball is fetched + checksum-verified by 05-fetch-rootfs.sh,
# which build.sh runs before any compilation (and CI runs as its own early
# step). Call it here too so this script stays safe to run standalone.
"$ROOT/scripts/05-fetch-rootfs.sh"
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
TARBALL="$WORK_DIR/$MINIROOTFS"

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

log "building initramfs (busybox-static + real mke2fs + /init)"
docker run --rm --platform linux/arm64 -v "$IRD:/ird" "alpine:$ALPINE_BRANCH" sh -c '
    apk add --no-cache busybox-static e2fsprogs >/dev/null 2>&1
    if [ -f /bin/busybox.static ]; then cp /bin/busybox.static /ird/bin/busybox
    else cp /bin/busybox /ird/bin/busybox; fi
    # busybox-static has NO mke2fs applet ("mke2fs: applet not found"), so the
    # first-boot formatting of p4 must use the real e2fsprogs binary. Copy it
    # plus every shared library ldd reports (loader included) into the
    # initramfs at the SAME paths, so the dynamic linker resolves them at boot.
    mkdir -p /ird/sbin /ird/lib /ird/usr/lib /ird/etc
    cp /sbin/mke2fs /ird/sbin/mke2fs
    cp /etc/mke2fs.conf /ird/etc/mke2fs.conf 2>/dev/null || :
    ldd /sbin/mke2fs | grep -oE "/[^ ]+" | sort -u | while read f; do
        mkdir -p "/ird$(dirname "$f")"
        cp "$f" "/ird$f"
    done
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
