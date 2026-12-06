#!/usr/bin/env bash
# Pack the CI-generated sub-images into one flashable update.img.
#
# The vendored afptool/rkImageMaker are static x86-64 Linux binaries, so this
# step runs on the GitHub Actions runner right after 60-package.sh. It writes
# update.img to $OUT_DIR (NOT into package/, which stays a clean sub-image set).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PKG="$OUT_DIR/package"
for t in afptool rkImageMaker; do
    [ -x "$ROOT/tools/$t" ] || die "missing packer: tools/$t (chmod +x?)"
done
[ -f "$PKG/package-file" ] || die "package-file missing; run 60-package.sh first"

cd "$PKG"
log "afptool -pack -> update.raw.img"
"$ROOT/tools/afptool" -pack ./ "$OUT_DIR/update.raw.img"
log "rkImageMaker -> update.img"
"$ROOT/tools/rkImageMaker" -RK3528 Image/MiniLoaderAll.bin \
    "$OUT_DIR/update.raw.img" "$OUT_DIR/update.img" -os_type:androidos

( cd "$OUT_DIR" && sha256sum update.img >> SHA256SUMS )
ls -lh "$OUT_DIR/update.img"
printf 'flashable image: %s\n' "$OUT_DIR/update.img"
