#!/usr/bin/env bash
# Create the repository-root `src/` links to the kernel / U-Boot / rkbin trees.
# This is the "link 构建此固件需要的内核及 uboot 的代码" entry point.
# The links are for inspection and for --local builds; the build itself works
# on a copy under out/work/src (see scripts/00-sources.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="${LINK_DIR:-$ROOT/src}"

KERNEL_SRC="${KERNEL_SRC:-/data/rockchip/kernel612/vendor-6.12}"
UBOOT_SRC="${UBOOT_SRC:-/data/rockchip/cd1000_armbian/work/u-boot}"
RKBIN_SRC="${RKBIN_SRC:-/data/rockchip/cd1000_armbian/work/rkbin}"

mkdir -p "$SRC_DIR"

link_one() {
    local name="$1" target="$2"
    [ -d "$target" ] || { printf 'ERROR: %s tree not found: %s\n' "$name" "$target" >&2; exit 1; }
    ln -sfn "$target" "$SRC_DIR/$name"
    printf 'link %-7s -> %s\n' "$name" "$target"
}

link_one kernel "$KERNEL_SRC"
link_one u-boot "$UBOOT_SRC"
link_one rkbin  "$RKBIN_SRC"
