#!/usr/bin/env bash
# CD1000 standalone Alpine — full build pipeline.
#   ./scripts/build.sh --ci      shallow-clone pinned upstream sources (CI path)
#   ./scripts/build.sh --local   copy the trees linked by sources/link-sources.sh
#   INCLUDE_GPT=1 ...            also build an offline GPT whole-disk image
#
# Default output includes a flashable update.img, packed in CI by 70-pack.sh
# (tools/afptool + rkImageMaker). Sub-images + package-file are kept alongside it.
#
# BUILD_UBOOT / BUILD_KERNEL (default 1) let CI reuse cached bootloader/kernel
# artifacts instead of recompiling. The workflow restores them into $OUT_DIR
# and $WORK_DIR/rootfs before this script runs. Local builds leave them at 1.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

want_build() {
    case "${1:-1}" in
        0|false|FALSE|no|NO|off|OFF) return 1 ;;
        *) return 0 ;;
    esac
}

MODE="${1:---ci}"
log "CD1000 standalone Alpine build ($MODE)"
mkdir -p "$OUT_DIR" "$WORK_DIR"

BUILD_UBOOT="${BUILD_UBOOT:-1}"
BUILD_KERNEL="${BUILD_KERNEL:-1}"
log "BUILD_UBOOT=$BUILD_UBOOT  BUILD_KERNEL=$BUILD_KERNEL"

# Source fetch + patches are only needed when at least one tree is compiled;
# when both are reused from cache we go straight to rootfs/packaging.
if want_build "$BUILD_UBOOT" || want_build "$BUILD_KERNEL"; then
    "$ROOT/scripts/00-sources.sh" "$MODE"
    "$ROOT/scripts/10-patches.sh"
else
    log "both U-Boot and kernel come from cache; skipping source fetch/patches"
fi

if want_build "$BUILD_UBOOT"; then
    "$ROOT/scripts/20-uboot.sh"
else
    log "using cached U-Boot artifacts"
    [ -f "$OUT_DIR/MiniLoaderAll.bin" ] || die "cached MiniLoaderAll.bin missing (cache miss?)"
    [ -f "$OUT_DIR/uboot.img" ] || die "cached uboot.img missing (cache miss?)"
fi

if want_build "$BUILD_KERNEL"; then
    "$ROOT/scripts/30-kernel.sh"
else
    log "using cached kernel artifacts"
    [ -f "$OUT_DIR/Image" ] || die "cached Image missing (cache miss?)"
    [ -f "$OUT_DIR/rk3528-cd1000-linux.dtb" ] || die "cached DTB missing (cache miss?)"
    [ -f "$OUT_DIR/kernel-release.txt" ] || die "cached kernel-release.txt missing (cache miss?)"
    KREL="$(cat "$OUT_DIR/kernel-release.txt")"
    [ -d "$WORK_DIR/rootfs/lib/modules/$KREL" ] || die "cached modules missing at lib/modules/$KREL (cache miss?)"
fi

"$ROOT/scripts/40-rootfs.sh"
"$ROOT/scripts/60-package.sh"
"$ROOT/scripts/70-pack.sh"

if [ "${INCLUDE_GPT:-0}" = "1" ]; then
    log "optional: GPT whole-disk image"
    "$ROOT/scripts/50-assemble.sh"
fi

log "done — artifacts in $OUT_DIR"
