#!/usr/bin/env bash
# Build U-Boot proper + loader. The Rockchip vendor make.sh (NOT plain `make`)
# consumes the sibling ../rkbin tree: boot_merger / loaderimage / trust_merger
# plus the DDR/SPL/BL31 blobs. `make` alone only produces u-boot.bin — it will
# never produce uboot.img or rk3528_loader_*.bin.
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
    [ -d "$SRC_DIR/rkbin" ] || die "rkbin tree missing; vendor make.sh expects ../rkbin"
    [ -f "$SRC_DIR/rkbin/tools/boot_merger" ] || die "rkbin/tools/boot_merger missing (wrong rkbin commit?)"
    UB="$SRC_DIR/u-boot"
    log "building U-Boot ($UBOOT_VERSION) via vendor make.sh"

    # rkbin tools and make.sh come from a git checkout; keep them executable.
    chmod +x "$UB/make.sh" "$SRC_DIR/rkbin/tools/"* 2>/dev/null || true
    cd "$UB"

    # make.sh hardcodes its private ../prebuilts toolchain path. Passing
    # CROSS_COMPILE= as an argument sets ARG_COMPILE=y and skips that lookup,
    # so the runner's gcc-aarch64-linux-gnu is used instead.
    # KCFLAGS/HOSTCFLAGS relax GCC 13 warnings for this 2017.09 vendor tree.
    KCFLAGS="${KCFLAGS:--Wno-error}" \
    HOSTCFLAGS="${HOSTCFLAGS:--Wno-error}" \
        ./make.sh "CROSS_COMPILE=$CROSS_COMPILE" rk3528

    LOADER="$(ls -1 rk3528_loader_*.bin 2>/dev/null | head -n 1 || true)"
    [ -n "$LOADER" ] || die "make.sh did not produce rk3528_loader_*.bin (see KNOWN-ISSUES.md #2)"
    [ -f "$UB/uboot.img" ] || die "make.sh did not produce uboot.img (see KNOWN-ISSUES.md #2)"
    cp "$LOADER" "$OUT_DIR/MiniLoaderAll.bin"
    cp "$UB/uboot.img" "$OUT_DIR/uboot.img"
fi

sha256sum "$OUT_DIR/MiniLoaderAll.bin" "$OUT_DIR/uboot.img"
