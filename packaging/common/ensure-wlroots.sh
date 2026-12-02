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

# Checking the actual shared library (not pkg-config/-devel, which this
# binary-only package doesn't need) matters on e.g. Fedora 45: it packages
# a plain wlroots0.19 runtime library — pulled in automatically as a
# dependency since rpm detects our shipped binaries' ELF SONAME requirement
# — but no .pc file, since that needs the separate -devel package.
if pkg-config --exists wlroots-0.19 || ldconfig -p 2>/dev/null | grep -q 'libwlroots-0\.19\.so'; then
    echo "cyberrealm: wlroots-0.19 already available (system package)."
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
    meson setup "$BUILD" "$SRC" --buildtype release --prefix "$WL_PREFIX" --wrap-mode=default
else
    meson setup --reconfigure "$BUILD" "$SRC" --buildtype release --prefix "$WL_PREFIX" --wrap-mode=default
fi
ninja -C "$BUILD"
meson install -C "$BUILD"

mkdir -p "$PREFIX/env.d"
{
    printf 'LD_LIBRARY_PATH=%q:${LD_LIBRARY_PATH:-}\n' "$WL_PREFIX/lib"
    printf 'LD_LIBRARY_PATH=%q:${LD_LIBRARY_PATH:-}\n' "$WL_PREFIX/lib64"
} > "$PREFIX/env.d/wlroots.env"

echo "cyberrealm: wlroots 0.19 built into $WL_PREFIX."
