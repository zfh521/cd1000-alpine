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
# and $VENDOR_STAGE before this script runs. Local builds leave them at 1.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

want_build() {
    case "${1:-1}" in
        0|false|FALSE|no|NO|off|OFF) return 1 ;;
        *) return 0 ;;
    esac
}

uboot_cache_complete() {
    [ -f "$OUT_DIR/MiniLoaderAll.bin" ] && [ -f "$OUT_DIR/uboot.img" ] &&
        [ -x "$OUT_DIR/mkimage" ]
}

kernel_cache_complete() {
    [ -f "$OUT_DIR/Image" ] || return 1
    [ -f "$OUT_DIR/rk3528-cd1000-linux.dtb" ] || return 1
    [ -f "$OUT_DIR/rk3528-cd1000-linux-novop.dtb" ] || return 1
    [ -f "$OUT_DIR/rk3528-cd1000-linux-noevb.dtb" ] || return 1
    [ -f "$OUT_DIR/kernel-release.txt" ] || return 1
    local krel
    krel="$(cat "$OUT_DIR/kernel-release.txt")"
    [ -d "$VENDOR_STAGE/lib/modules/$krel" ]
}

MODE="${1:---ci}"
log "CD1000 standalone Alpine build ($MODE)"
mkdir -p "$OUT_DIR" "$WORK_DIR"

BUILD_UBOOT="${BUILD_UBOOT:-1}"
BUILD_KERNEL="${BUILD_KERNEL:-1}"

# "Reuse cache" is a preference, not a hard requirement. On a first run (or
# after a run that failed before the cache-save step) the cache is empty; fall
# back to a real build instead of aborting with a confusing cache-miss error.
if ! want_build "$BUILD_UBOOT" && ! uboot_cache_complete; then
    log "U-Boot cache miss -> rebuilding U-Boot"
    BUILD_UBOOT=1
fi
if ! want_build "$BUILD_KERNEL" && ! kernel_cache_complete; then
    log "kernel cache miss -> rebuilding kernel"
    BUILD_KERNEL=1
fi
log "BUILD_UBOOT=$BUILD_UBOOT  BUILD_KERNEL=$BUILD_KERNEL"

# Fetch + verify the Alpine minirootfs and the local apk repository BEFORE any
# expensive compilation. In CI these are also standalone early steps, so a bad
# URL / CDN 404 fails fast. Both scripts are idempotent (reuse cached files).
"$ROOT/scripts/05-fetch-rootfs.sh"
"$ROOT/scripts/06-fetch-apks.sh"

# Tell the workflow which artifacts are actually fresh, so cache/save uploads
# exactly those and does not leave an empty cache behind for the next run.
if [ -n "${GITHUB_ENV:-}" ]; then
    flag() { if want_build "$1"; then printf 'true\n'; else printf 'false\n'; fi; }
    {
        printf 'ACTUAL_BUILD_UBOOT=%s\n' "$(flag "$BUILD_UBOOT")"
        printf 'ACTUAL_BUILD_KERNEL=%s\n' "$(flag "$BUILD_KERNEL")"
    } >> "$GITHUB_ENV"
fi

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
    [ -d "$VENDOR_STAGE/lib/modules/$KREL" ] || die "cached modules missing at $VENDOR_STAGE/lib/modules/$KREL (cache miss?)"
fi

# Out-of-tree AIC8800 SDIO WiFi + UART BT modules and firmware. Runs for both
# fresh and cached kernels: builds the ko only when the kernel build tree is
# present, but always (re)installs firmware into the vendor staging.
"$ROOT/scripts/35-aic8800.sh"

# 40 packs the STOCK Alpine minirootfs as p3 (no modifications). 42 builds the
# boot assets (initramfs + boot.img). 45 builds p4 vendor.img from the module
# and firmware tree filled by 30/35 plus the OpenRC bootstrap, board config
# and local apk repository. p3 stays pristine; vendor overlays it at boot.
"$ROOT/scripts/40-rootfs.sh"
"$ROOT/scripts/42-boot.sh"
"$ROOT/scripts/45-vendor.sh"
"$ROOT/scripts/60-package.sh"
"$ROOT/scripts/70-pack.sh"

if [ "${INCLUDE_GPT:-0}" = "1" ]; then
    log "optional: GPT whole-disk image"
    "$ROOT/scripts/50-assemble.sh"
fi

log "done — artifacts in $OUT_DIR"
