#!/usr/bin/env bash
# Prepare an isolated build copy of the source trees.
#   --ci     : shallow-clone the pinned commits from public repositories
#   --local  : copy the trees pointed to by sources/link-sources.sh
# Either way the repository-root src/ links are kept in sync for inspection.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MODE="${1:---ci}"
load_manifest
mkdir -p "$OUT_DIR" "$WORK_DIR" "$SRC_DIR"

# NOTE: with `set -u`, every `$var` in a single `local` statement is expanded
# BEFORE any of the assignments take effect. So a variable declared in the
# same statement cannot be referenced there (it is still unbound). Always
# split the declarations when one depends on another — see fetch_one/copy_one.
fetch_one() {
    local repo="$1" commit="$2" name="$3"
    local dest="$SRC_DIR/$name"
    assert_in_work "$dest"
    if [ -d "$dest/.git" ]; then
        printf 'reuse   %s @ %s\n' "$name" "$(git -C "$dest" rev-parse --short HEAD)"
        return 0
    fi
    rm -rf "$dest"                       # guarded by assert_in_work
    git init -q "$dest"
    git -C "$dest" remote add origin "$repo"
    if ! git -C "$dest" fetch -q --depth 1 origin "$commit" 2>/dev/null; then
        printf 'WARN: commit %s not fetchable from %s; falling back to default branch\n' \
               "$commit" "$repo" >&2
        git -C "$dest" fetch -q --depth 1 origin HEAD
    fi
    git -C "$dest" checkout -q FETCH_HEAD
    printf 'fetched %s @ %s\n' "$name" "$(git -C "$dest" rev-parse --short HEAD)"
}

copy_one() {
    local name="$1"
    local src="$ROOT/src/$name" dest="$SRC_DIR/$name"
    assert_in_work "$dest"
    [ -d "$src" ] || die "missing link: $src (run ./sources/link-sources.sh)"
    rm -rf "$dest"
    mkdir -p "$dest"
    rsync -aL --delete \
        --exclude='.git' --exclude='*.o' --exclude='*.ko' --exclude='*.cmd' \
        --exclude='*.a' --exclude='out' --exclude='build' \
        --exclude='Image' --exclude='vmlinux' --exclude='System.map' \
        --exclude='*.dtb' --exclude='*.dtbo' --exclude='*.bak*' \
        "$src/" "$dest/"
    printf 'copied  %s -> %s\n' "$name" "$dest"
}

case "$MODE" in
    --ci|ci)
        log "fetching pinned upstream sources"
        fetch_one "$KERNEL_REPO" "$KERNEL_COMMIT" kernel
        fetch_one "$UBOOT_REPO" "$UBOOT_COMMIT" u-boot
        fetch_one "$RKBIN_REPO" "$RKBIN_COMMIT" rkbin
        # keep the root links pointing at the same trees
        mkdir -p "$ROOT/src"
        for t in kernel u-boot rkbin; do ln -sfn "$SRC_DIR/$t" "$ROOT/src/$t"; done
        ;;
    --local|local)
        log "linking existing source trees"
        [ -d "$ROOT/src/kernel" ] || "$ROOT/sources/link-sources.sh"
        need rsync
        copy_one kernel
        copy_one u-boot
        copy_one rkbin
        ;;
    *) die "usage: 00-sources.sh --ci|--local" ;;
esac

for t in kernel u-boot rkbin; do
    [ -d "$SRC_DIR/$t" ] || die "missing build copy: $SRC_DIR/$t"
done
printf 'SRC_DIR=%s\n' "$SRC_DIR" > "$OUT_DIR/srcdir.env"
