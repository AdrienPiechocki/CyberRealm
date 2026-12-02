#!/usr/bin/env bash
# Shared by the .deb and .rpm packages' postinst/%post scriptlets: wlroots
# 0.19 isn't packaged by Debian/Ubuntu or Fedora/RHEL, so it's built from
# source the first time (meson/ninja), same as packaging/install.sh and the
# project's own install.sh do for their respective distros. Not used on
# Arch — there wlroots0.19 comes from the AUR instead (see packaging/aur/).
#
# Usage: ensure-wlroots.sh [prefix]   (prefix defaults to /usr/lib/cyberrealm)

set -euo pipefail

PREFIX="${1:-/usr/lib/cyberrealm}"

if pkg-config --exists wlroots-0.19; then
    echo "cyberrealm: wlroots-0.19 found via pkg-config."
    exit 0
fi

SRC="$PREFIX/build/wlroots-src"
BUILD="$PREFIX/build/wlroots-build"
WL_PREFIX="$PREFIX/build/wlroots"

echo "cyberrealm: wlroots-0.19 missing — building 0.19.3 from source into $WL_PREFIX ..."
if [[ ! -d "$SRC" ]]; then
    git clone --depth 1 --branch 0.19.3 https://gitlab.freedesktop.org/wlroots/wlroots.git "$SRC"
fi
if [[ ! -f "$BUILD/build.ninja" ]]; then
    meson setup "$BUILD" "$SRC" --buildtype release --prefix "$WL_PREFIX"
else
    meson setup --reconfigure "$BUILD" "$SRC" --buildtype release --prefix "$WL_PREFIX"
fi
ninja -C "$BUILD"
meson install -C "$BUILD"

mkdir -p "$PREFIX/env.d"
{
    printf 'LD_LIBRARY_PATH=%q:${LD_LIBRARY_PATH:-}\n' "$WL_PREFIX/lib"
    printf 'LD_LIBRARY_PATH=%q:${LD_LIBRARY_PATH:-}\n' "$WL_PREFIX/lib64"
} > "$PREFIX/env.d/wlroots.env"

echo "cyberrealm: wlroots 0.19 built into $WL_PREFIX."
