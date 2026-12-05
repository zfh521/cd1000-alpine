#!/usr/bin/env bash
# Build kernel Image, CD1000 DTB and modules; install modules into rootfs.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
need make
need sha256sum

K="$SRC_DIR/kernel"
mkdir -p "$OUT_DIR" "$WORK_DIR/rootfs"
cd "$K"

log "configuring kernel ($KERNEL_VERSION)"
cp "$ROOT/configs/kernel-6.12.69.config" .config
sed -i 's/^CONFIG_LOCALVERSION_AUTO=y/# CONFIG_LOCALVERSION_AUTO is not set/' .config
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
KREL="$(make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" kernelrelease)"

log "building Image / dtbs / modules ($KREL)"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" -j"$JOBS" Image dtbs modules

cp "$K/arch/arm64/boot/Image" "$OUT_DIR/Image"
cp "$K/arch/arm64/boot/dts/rockchip/rk3528-cd1000-linux.dtb" \
   "$OUT_DIR/rk3528-cd1000-linux.dtb"

log "installing modules into rootfs"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" modules_install \
     INSTALL_MOD_PATH="$WORK_DIR/rootfs"
[ -d "$WORK_DIR/rootfs/lib/modules/$KREL" ] || die "modules missing at lib/modules/$KREL"
rm -f "$WORK_DIR/rootfs/lib/modules/$KREL/build" "$WORK_DIR/rootfs/lib/modules/$KREL/source"
printf '%s\n' "$KREL" > "$OUT_DIR/kernel-release.txt"
sha256sum "$OUT_DIR/Image" "$OUT_DIR/rk3528-cd1000-linux.dtb"
