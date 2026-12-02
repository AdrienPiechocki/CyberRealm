#!/usr/bin/env bash
# Packages an already-built CyberRealm checkout into a release tarball that
# installs without cloning the repo (packaging/install.sh + a pre-built game).
#
# Prerequisite: the game must already be built — run ./install.sh at least
# once on this machine (it builds the GDExtension, the custom portal, the
# Godot export template, and exports Game/build/CyberRealm.x86_64). This
# script does not build anything itself; it only stages and tars the
# runtime artifacts install.sh already produced.
#
# Usage: ./package.sh [version]
#   version   defaults to `git describe --tags --always`

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
cd "$SCRIPT_DIR"

VERSION="${1:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}"
ARCH="$(uname -m)"
NAME="cyberrealm-${VERSION}-linux-${ARCH}"
DIST_DIR="$SCRIPT_DIR/dist"
STAGE_DIR="$DIST_DIR/$NAME"

log() { printf '\033[1;36m[package]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[package] %s\033[0m\n' "$*" >&2; exit 1; }

[[ -x "Game/build/CyberRealm.x86_64" ]] \
    || die "Game/build/CyberRealm.x86_64 missing — run ./install.sh first to build the game."
[[ -f "Game/build/CyberRealm.pck" ]] \
    || die "Game/build/CyberRealm.pck missing — run ./install.sh first to build the game."
compgen -G "Game/build/libwaylandgodot.*.so" >/dev/null \
    || die "Game/build/libwaylandgodot*.so missing — run ./install.sh first to build the game."
[[ -x "build/portal/libexec/xdg-desktop-portal-wlr" ]] \
    || die "build/portal/libexec/xdg-desktop-portal-wlr missing — run ./install.sh first to build it."

log "staging $NAME ..."
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR/Game/build" "$STAGE_DIR/build" "$STAGE_DIR/compositors"

cp -f Game/build/CyberRealm.x86_64 "$STAGE_DIR/Game/build/"
cp -f Game/build/CyberRealm.pck "$STAGE_DIR/Game/build/"
# Release (not debug) extension only: the debug .so is for editor testing.
cp -f Game/build/libwaylandgodot.linux.template_release.x86_64.so "$STAGE_DIR/Game/build/"
cp -r build/portal "$STAGE_DIR/build/portal"

cp -f compositors/cyberrealm-run compositors/cyberrealm-launch compositors/cyberrealm-exec "$STAGE_DIR/compositors/"
cp -r compositors/kwin "$STAGE_DIR/compositors/kwin"
cp -r compositors/gnome "$STAGE_DIR/compositors/gnome"
cp -r compositors/hyprland "$STAGE_DIR/compositors/hyprland"
cp -r compositors/desktop-bridge "$STAGE_DIR/compositors/desktop-bridge"
chmod +x "$STAGE_DIR"/compositors/cyberrealm-run "$STAGE_DIR"/compositors/cyberrealm-launch "$STAGE_DIR"/compositors/cyberrealm-exec

install -m755 packaging/install.sh "$STAGE_DIR/install.sh"
install -m755 packaging/uninstall.sh "$STAGE_DIR/uninstall.sh"
install -m644 packaging/README.md "$STAGE_DIR/README.md"
install -m644 LICENSE "$STAGE_DIR/LICENSE"
printf '%s\n' "$VERSION" > "$STAGE_DIR/VERSION"

ARCHIVE="$DIST_DIR/$NAME.tar.zst"
log "archiving -> $ARCHIVE"
tar -C "$DIST_DIR" --zstd -cf "$ARCHIVE" "$NAME"
rm -rf "$STAGE_DIR"

# Creator kit: the Godot project (tracked sources only, ~20 MB) + the release
# GDExtension, so a release user can open it in the stock Godot editor, build
# a level/avatar under user/ and run ./export_user_pack.sh — no clone, no
# compilation. The game mounts the resulting pack from ~/.config/cyberrealm/user/.
KIT_NAME="cyberrealm-creator-kit-${VERSION}"
KIT_STAGE="$DIST_DIR/$KIT_NAME"
rm -rf "$KIT_STAGE"
mkdir -p "$KIT_STAGE"
git archive HEAD Game/source | tar -x -C "$KIT_STAGE" --strip-components=2
cp -f Game/build/libwaylandgodot.linux.template_release.x86_64.so "$KIT_STAGE/bin/"
# The editor loads the debug entry too: same library is fine for a creator.
cp -f Game/build/libwaylandgodot.linux.template_release.x86_64.so \
    "$KIT_STAGE/bin/libwaylandgodot.linux.template_debug.x86_64.so"
cat > "$KIT_STAGE/README-CREATOR.md" <<'KIT'
# CyberRealm creator kit

Make your own 3D world or avatar with the release game — no clone, no build.

1. Install the stock **Godot 4.7.2** editor.
2. Open this folder as a project (`project.godot`).
3. Put your assets and scenes under `res://user/` — see `user/README.md`.
4. Run `./export_user_pack.sh my-world`: it writes
   `~/.config/cyberrealm/user/my-world.pck`.
5. Start CyberRealm: the pack is mounted automatically and your level shows
   up in **pause menu → World**.

Delete the `.pck` from `~/.config/cyberrealm/user/` to remove it.
KIT
KIT_ARCHIVE="$DIST_DIR/$KIT_NAME.tar.zst"
tar -C "$DIST_DIR" --zstd -cf "$KIT_ARCHIVE" "$KIT_NAME"
rm -rf "$KIT_STAGE"
log "creator kit -> $KIT_ARCHIVE"

log "done — $(du -h "$ARCHIVE" | cut -f1)  $ARCHIVE"
