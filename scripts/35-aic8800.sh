#!/usr/bin/env bash
# Build the AIC8800D80 SDIO WiFi + UART Bluetooth drivers (unifreq 6.12 tree)
# as external modules against the vendor 6.12.69 kernel and install them into
# the rootfs staging directory (40-rootfs.sh moves that tree into vendor.img).
#
# Why external modules (M=) instead of in-tree:
#   The driver is not part of the pinned rockchip vendor kernel tree. Keeping it
#   out-of-tree avoids patching that tree's Kconfig/Makefile and keeps the
#   kernel build reproducible. The unifreq sources already carry their own
#   6.12 compat layer (RWNX_CFG80211_WDEV_API=0, timer_container_of shim), so
#   no source adaptation is needed.
#
# Installed artifacts (under $RF; 40-rootfs.sh saves them and restores into
# the VENDOR staging, so they end up in vendor.img's /lib):
#   lib/modules/$KREL/extra/{aic8800_sdio_bsp,aic8800_sdio_wlan,hci_aic8800}.ko
#   lib/firmware/aic8800_sdio/*          (factory CD1000 D80 u02 blobs)
#
# Kernel-cache reuse: when build_kernel=false the ko files are already present
# in the restored lib/modules tree. We detect that and only (re)install them
# when the built kernel tree is available; firmware is always (re)installed.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
need make
need sha256sum

K="$SRC_DIR/kernel"
RF="$WORK_DIR/rootfs"
DRV="$ROOT/drivers/aic8800"
TARBALL="$DRV/aic8800-sdio.tar.gz"
FWDIR="$DRV/firmware"
KREL_FILE="$OUT_DIR/kernel-release.txt"
STAGE="$WORK_DIR/aic8800-build"

[ -f "$TARBALL" ] || die "missing aic8800 driver sources: $TARBALL"
[ -f "$KREL_FILE" ] || die "missing $KREL_FILE (kernel must build first)"
KREL="$(cat "$KREL_FILE")"

# --- firmware: always install into the final squashfs location --------------
# request_firmware() uses CONFIG_AIC8800_SDIO_FW_PATH=/lib/firmware/aic8800_sdio
# (baked into the module via -D in bsp/Makefile).
FIRMWARES="
aic_userconfig_8800d80.txt
fmacfw_8800d80_h_u02.bin
fmacfw_8800d80_u02.bin
fmacfwbt_8800d80_u02.bin
fw_adid_8800d80_u02.bin
fw_patch_8800d80_u02.bin
fw_patch_table_8800d80_u02.bin
lmacfw_rf_8800d80_u02.bin
"

log "installing AIC8800 D80 firmware into rootfs"
maybe_sudo mkdir -p "$RF/lib/firmware/aic8800_sdio"
for f in $FIRMWARES; do
    [ -f "$FWDIR/$f" ] || die "missing firmware blob: $FWDIR/$f"
    maybe_sudo cp "$FWDIR/$f" "$RF/lib/firmware/aic8800_sdio/$f"
done
FIRMWARE_COUNT="$(find "$RF/lib/firmware/aic8800_sdio" -type f | wc -l | tr -d ' ')"
log "firmware installed: $FIRMWARE_COUNT files"

# --- modules: build only when kernel build tree is present ------------------
# A cached kernel restores lib/modules but not the build tree. In that case the
# three ko files are already in lib/modules/$KREL/extra; verify and skip.
KO_BSP="$RF/lib/modules/$KREL/extra/aic8800_sdio_bsp.ko"
KO_WLAN="$RF/lib/modules/$KREL/extra/aic8800_sdio_wlan.ko"
KO_BT="$RF/lib/modules/$KREL/extra/hci_aic8800.ko"

if [ ! -d "$K/scripts" ] || [ ! -f "$K/Module.symvers" ]; then
    log "kernel build tree absent (cache reuse); checking cached AIC8800 modules"
    for ko in "$KO_BSP" "$KO_WLAN" "$KO_BT"; do
        [ -f "$ko" ] || die "cached AIC8800 module missing: $ko (rebuild kernel with build_kernel=true)"
    done
    exit 0
fi

log "building AIC8800 SDIO WiFi + BT modules against $(cat "$K/include/config/kernel.release" 2>/dev/null || echo "$KREL")"
assert_in_work "$STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE"
tar -xzf "$TARBALL" -C "$STAGE"

# hci_aic8800.c includes "hci_uart.h" from drivers/bluetooth; an out-of-tree
# build does not see that header, so provide it from the kernel tree.
cp "$K/drivers/bluetooth/hci_uart.h" "$STAGE/drivers/bluetooth/hci_uart.h"

# Top-level Kbuild glues the two sub-trees into one external module build.
cat > "$STAGE/Makefile" <<'EOF'
# External build: AIC8800 SDIO WiFi + UART BT on vendor 6.12.69
obj-y += drivers/net/wireless/aicsemi/aic8800/sdio/
obj-y += drivers/bluetooth/
EOF
cat > "$STAGE/drivers/bluetooth/Makefile" <<'EOF'
obj-$(CONFIG_BT_HCIAIC) += hci_aic8800.o
EOF

# -Wno-error covers gcc 13 (CI ubuntu-24.04). Explicitly demote the two
# pointer-type diagnostics that gcc 14 promotes to errors by default, so the
# build also works if the runner's aarch64 toolchain is upgraded to 14.
KCFLAGS_EXTRA='-Wno-error -Wno-error=incompatible-pointer-types -Wno-error=int-conversion'
make -C "$K" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" M="$STAGE" \
    CONFIG_AIC8800_SDIO_WLAN=y CONFIG_BT_HCIAIC=m \
    CONFIG_AIC8800_SDIO_FW_PATH='"/lib/firmware/aic8800_sdio"' \
    KCFLAGS="$KCFLAGS_EXTRA" modules

SRC_BSP="$STAGE/drivers/net/wireless/aicsemi/aic8800/sdio/bsp/aic8800_sdio_bsp.ko"
SRC_WLAN="$STAGE/drivers/net/wireless/aicsemi/aic8800/sdio/fdrv/aic8800_sdio_wlan.ko"
SRC_BT="$STAGE/drivers/bluetooth/hci_aic8800.ko"
for ko in "$SRC_BSP" "$SRC_WLAN" "$SRC_BT"; do
    [ -f "$ko" ] || die "expected module not built: $ko"
done

log "installing modules into rootfs ($KREL/extra)"
maybe_sudo mkdir -p "$RF/lib/modules/$KREL/extra"
maybe_sudo cp "$SRC_BSP" "$KO_BSP"
maybe_sudo cp "$SRC_WLAN" "$KO_WLAN"
maybe_sudo cp "$SRC_BT" "$KO_BT"

# Refresh module dependency index so modprobe/insmod -e resolves symbol order.
# depmod may be absent on the host; the wireless init script insmods by absolute
# path in explicit order, so this is best-effort only.
if command -v depmod >/dev/null 2>&1; then
    depmod -b "$RF" "$KREL" 2>/dev/null || log "depmod skipped (not critical; explicit insmod order is used)"
else
    log "depmod unavailable (not critical; explicit insmod order is used)"
fi

sha256sum "$KO_BSP" "$KO_WLAN" "$KO_BT"
log "aic8800 modules + firmware ready"
