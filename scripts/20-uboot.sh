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

    # make.sh names the merged DDR+SPL loader after the rkbin blob referenced
    # by RKBOOT/RK3528MINIALL.ini, so the spelling CHANGES with the rkbin
    # snapshot (and with which pack path the .config selects):
    #   rk3528_loader_v1.13.107.bin       older rkbin  (pack_loader_image)
    #   rk3528_spl_loader_v1.11.106.bin   pinned CI    (pack_spl_loader_image)
    # Both are the MiniLoaderAll.bin that rkImageMaker consumes as argv[1].
    # Never hardcode one spelling. Ignore the derived idblock.img / download /
    # usbplug blobs that make.sh may leave next to it.
    LOADER=""
    for pat in "rk3528_spl_loader_*.bin" "rk3528_loader_*.bin" \
               "*_loader_*.bin" "*loader*.bin" "MiniLoaderAll.bin"; do
        # $pat is intentionally unquoted so the glob expands here.
        # shellcheck disable=SC2086
        for f in $pat; do
            [ -f "$f" ] || continue
            case "$f" in *download*|*usbplug*) continue ;; esac
            LOADER="$f"
            break 2
        done
    done
    # Fallback: pack_spl_loader_image() builds DEF_PATH inside the rkbin tree
    # and mv's it back into the u-boot root. On some rkbin snapshots that mv
    # leaves the blob behind under rkbin, so search both trees. -quit avoids
    # a SIGPIPE under `set -o pipefail`; never accept download/usbplug blobs.
    if [ -z "$LOADER" ]; then
        LOADER="$(find "$UB" "$SRC_DIR/rkbin" -maxdepth 3 -type f \
                    -name '*loader*.bin' \
                    ! -name '*download*' ! -name '*usbplug*' \
                    -print -quit 2>/dev/null || true)"
    fi
    if [ -z "$LOADER" ]; then
        printf 'candidate .bin files under %s and %s:\n' "$UB" "$SRC_DIR/rkbin" >&2
        find "$UB" "$SRC_DIR/rkbin" -maxdepth 2 -type f -name '*.bin' \
            -print 2>/dev/null >&2 || true
        die "make.sh did not produce a *loader*.bin (see KNOWN-ISSUES.md #2)"
    fi
    log "loader: $LOADER"
    [ -f "$UB/uboot.img" ] || die "make.sh did not produce uboot.img (see KNOWN-ISSUES.md #2)"
    cp "$LOADER" "$OUT_DIR/MiniLoaderAll.bin"
    cp "$UB/uboot.img" "$OUT_DIR/uboot.img"

    # Save the mkimage built from THIS U-Boot tree for 40-rootfs.sh. It must
    # match the device U-Boot's legacy-script format: 2017.09 terminates the
    # script size table with 0xffffffff, host u-boot-tools (2025.01) uses
    # 0x00000000 and makes `source` execute garbage. Cached alongside uboot.img
    # so a cache-reuse build still has the matching tool.
    [ -x "$UB/tools/mkimage" ] || die "U-Boot tree did not build tools/mkimage"
    cp "$UB/tools/mkimage" "$OUT_DIR/mkimage"
    log "saved matching mkimage: $OUT_DIR/mkimage"
fi

sha256sum "$OUT_DIR/MiniLoaderAll.bin" "$OUT_DIR/uboot.img"
