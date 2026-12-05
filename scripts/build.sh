#!/usr/bin/env bash
# CD1000 standalone Alpine — full build pipeline.
#   ./scripts/build.sh --ci      shallow-clone pinned upstream sources (CI path)
#   ./scripts/build.sh --local   copy the trees linked by sources/link-sources.sh
#   INCLUDE_GPT=1 ...            also build an offline GPT whole-disk image
#
# Default output is sub-images + package-file only (60-package.sh); the final
# update.img is packed by the user before flashing (tools/afptool + rkImageMaker).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MODE="${1:---ci}"
log "CD1000 standalone Alpine build ($MODE)"
mkdir -p "$OUT_DIR" "$WORK_DIR"

"$ROOT/scripts/00-sources.sh" "$MODE"
"$ROOT/scripts/10-patches.sh"
"$ROOT/scripts/20-uboot.sh"
"$ROOT/scripts/30-kernel.sh"
"$ROOT/scripts/40-rootfs.sh"
"$ROOT/scripts/60-package.sh"

if [ "${INCLUDE_GPT:-0}" = "1" ]; then
    log "optional: GPT whole-disk image"
    "$ROOT/scripts/50-assemble.sh"
fi

log "done — artifacts in $OUT_DIR"
