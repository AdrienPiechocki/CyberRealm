#!/usr/bin/env bash
# Bundles this PKGBUILD (and the files it needs: the .install script and
# cyberrealm-install-integrations) into a small archive, for people who
# want to build the Arch package themselves without cloning the whole repo
# or going through the AUR (which this project isn't published to — see
# README.md). Sets pkgver to match the given version and regenerates
# .SRCINFO, so the bundle is ready to use as downloaded.
#
# Usage: ./bundle.sh <version>   (e.g. 0.0.1, matching a published tag v0.0.1)
#
# Needs makepkg (to regenerate .SRCINFO) — run as a non-root user, it
# refuses root.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

VERSION="${1:?Usage: $0 <version>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

NAME="cyberrealm-bin-$VERSION-PKGBUILD"
DEST="$WORK/$NAME"
mkdir -p "$DEST"

sed "s/^pkgver=.*/pkgver=$VERSION/" "$SCRIPT_DIR/PKGBUILD" > "$DEST/PKGBUILD"
cp "$SCRIPT_DIR/cyberrealm-bin.install" "$DEST/"
cp "$SCRIPT_DIR/cyberrealm-install-integrations" "$DEST/"
cp "$SCRIPT_DIR/README.md" "$DEST/"

(cd "$DEST" && makepkg --printsrcinfo > .SRCINFO)

mkdir -p "$REPO_DIR/dist"
OUT="$REPO_DIR/dist/$NAME.tar.gz"
tar -C "$WORK" -czf "$OUT" "$NAME"
echo "bundle: done — $OUT"
