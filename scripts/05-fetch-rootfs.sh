#!/usr/bin/env bash
# Fetch and verify the official Alpine minirootfs tarball.
#
# Deliberately a standalone, idempotent step: CI calls it before any kernel /
# U-Boot compilation so a bad URL or CDN 404 fails fast instead of after
# ~15 minutes of building. build.sh also calls it, so a direct local build
# gets the same behaviour.
#
# Reuses $WORK_DIR/<tarball> if it is already present; the checksum is always
# re-verified, so a truncated/corrupt cache file cannot slip through.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_manifest
for t in curl sha256sum; do need "$t"; done

mkdir -p "$WORK_DIR"

# Use the official minirootfs tarball, NOT the `alpine:X.Y` container image.
# The container image is container-optimised: /etc/init.d is removed entirely,
# which breaks OpenRC (`Service 'hwdrivers' needs non existent service 'dev'`).
# The minirootfs is the real, unmodified base system.
MINIROOTFS="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
MINIROOTFS_URL="https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/releases/${ALPINE_ARCH}/${MINIROOTFS}"
# Alpine releases have no directory-level SHA256SUMS; each file has a sibling
# `<filename>.sha256`. We pin that hash in sources/manifest.env so a transient
# 404 on the CDN's checksum file cannot fail the build; online .sha256 is only
# a fallback when the manifest leaves the hash unset.
TARBALL="$WORK_DIR/$MINIROOTFS"

log "fetching official Alpine minirootfs ($ALPINE_VERSION $ALPINE_ARCH)"
if [ ! -f "$TARBALL" ]; then
    # curl <7.71 (e.g. Ubuntu 20.04) has no --retry-all-errors; these flags
    # cover transport failures and slow links. die() prints the full URL so
    # the report identifies *which* fetch failed.
    curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused \
        --speed-time 60 --speed-limit 1024 \
        "$MINIROOTFS_URL" -o "$TARBALL" \
        || die "failed to download minirootfs: $MINIROOTFS_URL"
else
    log "reusing downloaded tarball: $TARBALL"
fi

EXPECT="${ALPINE_MINIROOTFS_SHA256:-}"
if [ -z "$EXPECT" ]; then
    EXPECT="$(curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused \
        "${MINIROOTFS_URL}.sha256" | awk 'NR==1 {print $1}')" \
        || die "failed to download checksum: ${MINIROOTFS_URL}.sha256"
fi
[ -n "$EXPECT" ] || die "no SHA256 for $MINIROOTFS (set ALPINE_MINIROOTFS_SHA256 in manifest.env)"
ACTUAL="$(sha256sum "$TARBALL" | awk '{print $1}')"
[ "$ACTUAL" = "$EXPECT" ] || die "minirootfs checksum mismatch: expected $EXPECT, got $ACTUAL"
log "minirootfs verified ($ACTUAL)"
