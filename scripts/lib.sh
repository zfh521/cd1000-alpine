#!/usr/bin/env bash
# Common helpers. Sourced by every build step — never executed directly.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT/out}"
WORK_DIR="${WORK_DIR:-$OUT_DIR/work}"
# SRC_DIR is the *build copy* of the sources. The repository-root src/ is only
# a set of links (see sources/link-sources.sh); patches are applied to the
# copy so a local build never dirties the upstream working trees.
SRC_DIR="${SRC_DIR:-$WORK_DIR/src}"
# Staging for the read-only p4 vendor squashfs. Kernel modules (30-kernel.sh),
# AIC8800 blobs (35-aic8800.sh) and board configuration + OpenRC bootstrap
# (45-vendor.sh) all land here, never in the stock Alpine base below. Kept as a
# shared constant so
# build.sh's cache checks and the workflow cache paths use the same location.
VENDOR_STAGE="${VENDOR_STAGE:-$WORK_DIR/vendor}"
PATCH_KERNEL="$ROOT/patches/kernel"
PATCH_UBOOT="$ROOT/patches/uboot"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

load_manifest() {
    # shellcheck disable=SC1091
    source "$ROOT/sources/manifest.env"
    : "${CROSS_COMPILE:?CROSS_COMPILE missing from manifest.env}"
}

log()  { printf '\n=== %s ===\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing tool: $1 (see README.md)"; }

# mke2fs -d must preserve root-owned files; use sudo when not root.
maybe_sudo() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -n "$@"; fi
}

# Guard every destructive path: it must live under our own work directory.
assert_in_work() {
    case "$1" in
        "$WORK_DIR"/*|"$WORK_DIR") return 0 ;;
        *) die "refusing to operate outside $WORK_DIR: $1" ;;
    esac
}

# Apply patches with plain `patch` so the build copy does not need a .git dir.
# Idempotent: a patch that is already applied is skipped, not fatal.
apply_patches() {
    local tree="$1" dir="$2" p
    [ -d "$tree" ] || die "source tree missing: $tree"
    for p in "$dir"/*.patch; do
        [ -f "$p" ] || continue
        if ( cd "$tree" && patch -p1 --dry-run --forward --silent < "$p" ) >/dev/null 2>&1; then
            ( cd "$tree" && patch -p1 --forward --no-backup-if-mismatch < "$p" ) >/dev/null
            printf 'applied   %s\n' "$(basename "$p")"
        elif ( cd "$tree" && patch -p1 --dry-run -R --silent < "$p" ) >/dev/null 2>&1; then
            printf 'already   %s\n' "$(basename "$p")"
        else
            die "patch does not apply cleanly: $p (tree: $tree)"
        fi
    done
}

to_bytes() {
    local v="$1"
    case "$v" in
        *M) printf '%s\n' "$(( ${v%M} * 1024 * 1024 ))" ;;
        *G) printf '%s\n' "$(( ${v%G} * 1024 * 1024 * 1024 ))" ;;
        *K) printf '%s\n' "$(( ${v%K} * 1024 ))" ;;
        *)  printf '%s\n' "$v" ;;
    esac
}
