#!/usr/bin/env bash
# Build kernel Image, CD1000 DTB and modules; install modules into the vendor
# staging tree (p4), not the Alpine base rootfs staging.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
need make
need sha256sum

K="$SRC_DIR/kernel"
assert_in_work "$VENDOR_STAGE"
mkdir -p "$OUT_DIR" "$VENDOR_STAGE"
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
# Diagnostic DTB for the "novop" boot entry (display pipeline fully disabled).
cp "$K/arch/arm64/boot/dts/rockchip/rk3528-cd1000-linux-novop.dtb" \
   "$OUT_DIR/rk3528-cd1000-linux-novop.dtb"
# Diagnostic DTB for the "noevb" boot entry (only depends on rk3528.dtsi).
cp "$K/arch/arm64/boot/dts/rockchip/rk3528-cd1000-linux-noevb.dtb" \
   "$OUT_DIR/rk3528-cd1000-linux-noevb.dtb"

log "installing modules into vendor staging ($VENDOR_STAGE)"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" modules_install \
     INSTALL_MOD_PATH="$VENDOR_STAGE"
[ -d "$VENDOR_STAGE/lib/modules/$KREL" ] || die "modules missing at $VENDOR_STAGE/lib/modules/$KREL"
rm -f "$VENDOR_STAGE/lib/modules/$KREL/build" "$VENDOR_STAGE/lib/modules/$KREL/source"
printf '%s\n' "$KREL" > "$OUT_DIR/kernel-release.txt"
sha256sum "$OUT_DIR/Image" "$OUT_DIR/rk3528-cd1000-linux.dtb" \
         "$OUT_DIR/rk3528-cd1000-linux-novop.dtb" \
         "$OUT_DIR/rk3528-cd1000-linux-noevb.dtb"
