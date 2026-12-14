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
# Diagnostic DTB: full display pipeline disabled (#includes the main DTS).
# Compiled into the boot partition for the "novop" extlinux entry.
cp "$ROOT/board/rk3528-cd1000-linux-novop.dts" "$DTS_DIR/rk3528-cd1000-linux-novop.dts"
# Diagnostic DTB: EVB-free, only #includes rk3528.dtsi. Isolates anything
# inherited from the EVB dtsi chain (suspend config, adc-keys, dummy sound
# cards, ...). Compiled into the boot partition for the "noevb" extlinux entry.
cp "$ROOT/board/rk3528-cd1000-linux-noevb.dts" "$DTS_DIR/rk3528-cd1000-linux-noevb.dts"
cp "$ROOT/configs/kernel-6.12.69.config" "$SRC_DIR/kernel/.config"

# Rockchip boot logos. The stock SDK keeps these two BMPs at the kernel source
# root, where scripts/mkimg + resource_tool pick them up for the resource.img
# embedded in an Android bootimg. The standalone build uses ext4/sysboot and
# does NOT consume them from here (see board/logo/README.md); copying them is
# harmless and keeps the standard location populated. The actual splash shown
# at boot comes from /logo.bmp in the boot partition, loaded by boot.scr.
for logo in logo.bmp logo_kernel.bmp; do
    cp "$ROOT/board/logo/$logo" "$SRC_DIR/kernel/$logo"
done

# U-Boot board DTS: install the CD1000 tree and select it in defconfig.
# CONFIG_DEFAULT_DEVICE_TREE=rk3528-cd1000 (see configs/rk3528_defconfig)
# makes U-Boot's dts/Makefile build arch/arm/dts/rk3528-cd1000.dtb.
UBOOT_DTS_DIR="$SRC_DIR/u-boot/arch/arm/dts"
cp "$ROOT/board/rk3528-cd1000.dts" "$UBOOT_DTS_DIR/rk3528-cd1000.dts"
cp "$ROOT/configs/rk3528_defconfig" "$SRC_DIR/u-boot/configs/rk3528_defconfig"

# Keep the module directory name stable (6.12.69) regardless of the git state
# of the cloned tree — otherwise CONFIG_LOCALVERSION_AUTO appends a hash.
sed -i 's/^CONFIG_LOCALVERSION_AUTO=y/# CONFIG_LOCALVERSION_AUTO is not set/' \
    "$SRC_DIR/kernel/.config"

printf 'board DTS + configs installed\n'
