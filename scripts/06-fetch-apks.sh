#!/usr/bin/env bash
# Fetch the local Alpine apk repository used by the firmware.
#
# The base set comes from the small apks/ directory of the official
# alpine-uboot image (95 apks, ~14 MiB), verified against a pinned SHA256.
# Extra packages (the Bluetooth stack and its full dependency closure) are
# resolved from the pinned ALPINE_BRANCH APKINDEX and downloaded on top, so the first-boot
# `apk add` can install everything fully offline.
#
# Idempotent: if the cache restored from GitHub Actions already contains
# every required apk, nothing is downloaded.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in curl sha256sum tar awk; do need "$t"; done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EXTRA_LIST="$REPO_ROOT/sources/extra-apks.txt"
RESOLVE="$SCRIPT_DIR/extra-apks-resolve.awk"

APK_DIR="$WORK_DIR/apks/aarch64"
MANIFEST="$WORK_DIR/apks/extra-apks.manifest"
# A cache hit is only valid if it still carries every package the initramfs
# extraction in 42-boot.sh depends on AND every extra apk recorded in the
# manifest. Checking just busybox/e2fsprogs let an incomplete cache (e.g. one
# saved before libeconf or the Bluetooth stack was needed) pass as a hit.
REQUIRED_APKS=(
    'busybox-[0-9]*.apk' 'musl-[0-9]*.apk' 'e2fsprogs-[0-9]*.apk'
    'e2fsprogs-libs-*.apk' 'libcom_err-*.apk' 'libblkid-*.apk'
    'libuuid-*.apk' 'libeconf-*.apk'
    # OpenRC bootstrap: 45-vendor.sh extracts these into the vendor layer
    # (the stock minirootfs has no /sbin/openrc). openrc-user is optional:
    # it does not exist in Alpine 3.21 (folded into the openrc main package)
    # but is present in 3.25; 45-vendor.sh extracts it only when available.
    'openrc-[0-9]*.apk' 'libcap2-[0-9]*.apk'
)
cache_ok=1
for pat in "${REQUIRED_APKS[@]}"; do
    if ! ls "$APK_DIR"/$pat >/dev/null 2>&1; then
        log "local apk cache incomplete: missing $pat"
        cache_ok=0
        break
    fi
done
if [ "$cache_ok" -eq 1 ]; then
    if [ ! -f "$MANIFEST" ]; then
        log "local apk cache incomplete: missing extra-apks manifest"
        cache_ok=0
    else
        while read -r f _; do
            [ -z "$f" ] && continue
            if [ ! -f "$APK_DIR/$f" ]; then
                log "local apk cache incomplete: missing extra apk $f"
                cache_ok=0
                break
            fi
        done < "$MANIFEST"
    fi
fi
if [ "$cache_ok" -eq 1 ]; then
    log "reusing local apk cache: $APK_DIR ($(ls -1 "$APK_DIR"/*.apk | wc -l | tr -d ' ') apks)"
    exit 0
fi
# Drop the partial cache so a fresh extraction is authoritative.
rm -rf "$WORK_DIR/apks"

UBOOT_IMAGE="alpine-uboot-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
UBOOT_URL="${ALPINE_UBOOT_URL:-https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/releases/${ALPINE_ARCH}/${UBOOT_IMAGE}}"
TARBALL="$WORK_DIR/$UBOOT_IMAGE"

log "fetching Alpine apk source image ($UBOOT_IMAGE)"
if [ ! -f "$TARBALL" ]; then
    # curl <7.71 has no --retry-all-errors; these flags work everywhere.
    curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused \
        --speed-time 60 --speed-limit 1024 \
        "$UBOOT_URL" -o "$TARBALL" \
        || die "failed to download apk source image: $UBOOT_URL"
fi

EXPECT="${ALPINE_UBOOT_SHA256:-}"
[ -n "$EXPECT" ] || die "no SHA256 for $UBOOT_IMAGE (set ALPINE_UBOOT_SHA256 in manifest.env)"
ACTUAL="$(sha256sum "$TARBALL" | awk '{print $1}')"
[ "$ACTUAL" = "$EXPECT" ] || die "alpine-uboot checksum mismatch: expected $EXPECT, got $ACTUAL"
log "apk source image verified ($ACTUAL)"

log "extracting apks/aarch64 into $APK_DIR"
mkdir -p "$WORK_DIR/apks"
tar -xzf "$TARBALL" -C "$WORK_DIR/apks" --strip-components=2 ./apks/aarch64
[ -n "$(ls -1 "$APK_DIR"/*.apk 2>/dev/null)" ] || die "no apk files extracted into $APK_DIR"
log "local apk cache ready ($(ls -1 "$APK_DIR"/*.apk | wc -l | tr -d ' ') apks)"

# --- Extra packages: Bluetooth stack ---------------------------------------
# Resolve the full dependency closure of sources/extra-apks.txt against the
# live ALPINE_BRANCH APKINDEX, then download each .apk. Resolving from the index (as
# opposed to a hard-coded version list) keeps the build working as the stable
# branch rolls forward: we always take whatever version the index advertises.
# The resolved file list is saved as a manifest so a cache hit can be verified
# without re-downloading the indexes.
log "resolving extra apk dependency closure"
IDX="$WORK_DIR/apk-index-tmp"
rm -rf "$IDX"
mkdir -p "$IDX/main" "$IDX/community"
BASE_APK="https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}"
for r in main community; do
    curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused \
        "$BASE_APK/$r/${ALPINE_ARCH}/APKINDEX.tar.gz" -o "$IDX/$r.tar.gz" \
        || die "failed to fetch $r APKINDEX from $BASE_APK"
    tar -xzf "$IDX/$r.tar.gz" -C "$IDX/$r" \
        || die "failed to unpack $r APKINDEX"
done
: > "$IDX/ALL"
for r in main community; do
    awk -v R="$r" 'BEGIN { RS="" } { printf "%s\nR:%s\n\n", $0, R }' \
        "$IDX/$r/APKINDEX" >> "$IDX/ALL"
done
SEEDS="$(grep -vE '^[[:space:]]*(#|$)' "$EXTRA_LIST" | tr '\n' ' ')"
[ -n "$SEEDS" ] || die "no packages listed in $EXTRA_LIST"
awk -v seeds="$SEEDS" -f "$RESOLVE" "$IDX/ALL" | sort -u > "$IDX/extra.list"
[ -s "$IDX/extra.list" ] || die "extra apk resolution produced no packages"
while read -r file repo; do
    [ -z "$file" ] && continue
    [ -f "$APK_DIR/$file" ] && continue
    curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused \
        "$BASE_APK/$repo/${ALPINE_ARCH}/$file" -o "$APK_DIR/$file" \
        || die "failed to download extra apk $file from $repo"
done < "$IDX/extra.list"
cp "$IDX/extra.list" "$MANIFEST"
rm -rf "$IDX"
log "extra apks ready ($(wc -l < "$MANIFEST" | tr -d ' ') packages; $(ls -1 "$APK_DIR"/*.apk | wc -l | tr -d ' ') apks total)"
