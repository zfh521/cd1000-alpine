#!/usr/bin/env bash
# Build U-Boot proper + loader. The Rockchip vendor Makefile consumes the
# sibling ../rkbin tree (boot_merger / loaderimage + DDR/BL31 blobs).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
need make
need sha256sum
mkdir -p "$OUT_DIR"

if [ "${USE_PREBUILT_UBOOT:-0}" = "1" ]; then
    log "using prebuilt bootloader (prebuilt/)"
    cp "$ROOT/prebuilt/MiniLoaderAll.bin" "$OUT_DIR/MiniLoaderAll.bin"
    cp "$ROOT/prebuilt/uboot.img" "$OUT_DIR/uboot.img"
else
    [ -d "$SRC_DIR/rkbin" ] || die "rkbin tree missing; vendor Makefile expects ../rkbin"
    UB="$SRC_DIR/u-boot"
    log "building U-Boot ($UBOOT_VERSION)"
    cd "$UB"
    make rk3528_defconfig
    make CROSS_COMPILE="$CROSS_COMPILE" -j"$JOBS"

    LOADER="$(ls -1 rk3528_loader_*.bin 2>/dev/null | head -n 1 || true)"
    [ -n "$LOADER" ] || die "vendor Makefile did not produce rk3528_loader_*.bin (see KNOWN-ISSUES.md #2)"
    [ -f "$UB/uboot.img" ] || die "vendor Makefile did not produce uboot.img (see KNOWN-ISSUES.md #2)"
    cp "$LOADER" "$OUT_DIR/MiniLoaderAll.bin"
    cp "$UB/uboot.img" "$OUT_DIR/uboot.img"
fi

sha256sum "$OUT_DIR/MiniLoaderAll.bin" "$OUT_DIR/uboot.img"
