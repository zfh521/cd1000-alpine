#!/usr/bin/env bash
# Fetch the local Alpine apk repository used by the firmware.
#
# We only need a handful of packages, but building them one-by-one with
# `apk fetch` is slower on CI than extracting the small apks/ directory from
# the official alpine-uboot image (95 apks, ~14 MiB). The 490 MiB tarball is
# verified against a pinned SHA256 and only apks/aarch64 is kept; the generic
# kernel/DTB/modloop files in that image are NOT used by this project.
#
# Idempotent: if the cache restored from GitHub Actions already contains the
# apks, nothing is downloaded.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in curl sha256sum tar; do need "$t"; done

APK_DIR="$WORK_DIR/apks/aarch64"
if ls "$APK_DIR"/busybox-*.apk >/dev/null 2>&1 &&
   ls "$APK_DIR"/e2fsprogs-*.apk >/dev/null 2>&1; then
    log "reusing local apk cache: $APK_DIR ($(ls -1 "$APK_DIR"/*.apk | wc -l | tr -d ' ') apks)"
    exit 0
fi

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
