#!/usr/bin/env bash
# Apply the kernel/U-Boot patches and install board DTS + configs.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest

log "applying kernel patches"
apply_patches "$SRC_DIR/kernel" "$PATCH_KERNEL"
log "applying U-Boot patches"
apply_patches "$SRC_DIR/u-boot" "$PATCH_UBOOT"

DTS_DIR="$SRC_DIR/kernel/arch/arm64/boot/dts/rockchip"
cp "$ROOT/board/rk3528-cd1000-linux.dts" "$DTS_DIR/rk3528-cd1000-linux.dts"
cp "$ROOT/configs/kernel-6.12.69.config" "$SRC_DIR/kernel/.config"
cp "$ROOT/configs/rk3528_defconfig" "$SRC_DIR/u-boot/configs/rk3528_defconfig"

# Keep the module directory name stable (6.12.69) regardless of the git state
# of the cloned tree — otherwise CONFIG_LOCALVERSION_AUTO appends a hash.
sed -i 's/^CONFIG_LOCALVERSION_AUTO=y/# CONFIG_LOCALVERSION_AUTO is not set/' \
    "$SRC_DIR/kernel/.config"

printf 'board DTS + configs installed\n'
