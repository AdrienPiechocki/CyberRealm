#!/usr/bin/env bash
# Builds cyberrealm_<version>_amd64.deb from a CyberRealm release tarball
# (downloaded from GitHub Releases, or already present locally).
#
# Usage: ./build.sh <version> [path-to-tarball]
#   version          e.g. 0.0.1 (matches a published tag v<version>)
#   path-to-tarball  optional: reuse an already-downloaded/built tarball
#                    instead of fetching it from GitHub Releases

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

VERSION="${1:?Usage: $0 <version> [path-to-tarball]}"
TARBALL="${2:-}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ -z "$TARBALL" ]]; then
    TARBALL="$WORK/cyberrealm-v$VERSION-linux-x86_64.tar.zst"
    URL="https://github.com/AdrienPiechocki/CyberRealm/releases/download/v$VERSION/cyberrealm-v$VERSION-linux-x86_64.tar.zst"
    echo "build: downloading $URL ..."
    curl -fL -o "$TARBALL" "$URL"
fi

echo "build: extracting ..."
tar -C "$WORK" --zstd -xf "$TARBALL"
PAYLOAD="$WORK/cyberrealm-v$VERSION-linux-x86_64"
[[ -d "$PAYLOAD" ]] || { echo "build: unexpected tarball layout (no $PAYLOAD)" >&2; exit 1; }

PKG="$WORK/pkg"
echo "build: staging the .deb tree ..."

# Payload: same nested layout as the dev checkout (Game/build/ two levels
# under build/portal/) — the compositor resolves its bundled portal with a
# path relative to its own binary, baked in at build time.
install -d "$PKG/usr/lib/cyberrealm/Game/build"
install -Dm755 "$PAYLOAD/Game/build/CyberRealm.x86_64" "$PKG/usr/lib/cyberrealm/Game/build/CyberRealm.x86_64"
install -Dm644 "$PAYLOAD/Game/build/CyberRealm.pck" "$PKG/usr/lib/cyberrealm/Game/build/CyberRealm.pck"
install -Dm755 "$PAYLOAD"/Game/build/libwaylandgodot.*.so "$PKG/usr/lib/cyberrealm/Game/build/"
install -d "$PKG/usr/lib/cyberrealm/build"
cp -r "$PAYLOAD/build/portal" "$PKG/usr/lib/cyberrealm/build/portal"
install -Dm755 "$SCRIPT_DIR/../common/ensure-wlroots.sh" "$PKG/usr/lib/cyberrealm/ensure-wlroots.sh"

install -Dm755 "$PAYLOAD/compositors/cyberrealm-run" "$PKG/usr/bin/cyberrealm-run"
install -Dm755 "$PAYLOAD/compositors/cyberrealm-launch" "$PKG/usr/bin/cyberrealm-launch"
install -Dm755 "$PAYLOAD/compositors/cyberrealm-exec" "$PKG/usr/bin/cyberrealm-exec"
install -Dm755 "$REPO_DIR/packaging/aur/cyberrealm-install-integrations" "$PKG/usr/bin/cyberrealm-install-integrations"

cat > "$PKG/usr/bin/cyberrealm" <<'EOF'
#!/usr/bin/env bash
exec /usr/bin/cyberrealm-run /usr/lib/cyberrealm/Game/build/CyberRealm.x86_64 "$@"
EOF
chmod 755 "$PKG/usr/bin/cyberrealm"

install -d "$PKG/usr/share/applications"
cat > "$PKG/usr/share/applications/cyberrealm.desktop" <<'EOF'
[Desktop Entry]
Name=CyberRealm
Comment=Open CyberRealm (3D environment desktop)
Exec=/usr/bin/cyberrealm
Type=Application
Categories=Game;
StartupNotify=false
EOF

cat > "$PKG/usr/bin/cyberrealm-kms-session" <<'EOF'
#!/usr/bin/env bash
LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cyberrealm"
mkdir -p "$LOG_DIR"
[[ -f "$LOG_DIR/kms-session.log" ]] && mv -f "$LOG_DIR/kms-session.log" "$LOG_DIR/kms-session.log.old"
exec > "$LOG_DIR/kms-session.log" 2>&1
[[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/cyberrealm/kms.env" ]] && . "${XDG_CONFIG_HOME:-$HOME/.config}/cyberrealm/kms.env"
export CYBERREALM_KMS_OUTPUT CYBERREALM_KMS_MODE
RUN=(/usr/bin/cyberrealm-run /usr/lib/cyberrealm/Game/build/CyberRealm.x86_64 --display-driver kms --rendering-driver vulkan)
if command -v stdbuf >/dev/null 2>&1; then
    RUN=(stdbuf -oL -eL "${RUN[@]}")
fi
"${RUN[@]}"
rc=$?
sleep "${CYBERREALM_KMS_LOGOUT_DELAY:-3}"
if [[ -n "${XDG_SESSION_ID:-}" ]]; then
    loginctl terminate-session "$XDG_SESSION_ID" >/dev/null 2>&1 || true
fi
exit "$rc"
EOF
chmod 755 "$PKG/usr/bin/cyberrealm-kms-session"

install -d "$PKG/usr/share/wayland-sessions"
cat > "$PKG/usr/share/wayland-sessions/cyberrealm-kms.desktop" <<'EOF'
[Desktop Entry]
Name=CyberRealm (KMS)
Comment=CyberRealm as a standalone session (Godot KMS display driver)
Exec=/usr/bin/cyberrealm-kms-session
Type=Application
EOF

install -d "$PKG/usr/share/cyberrealm/compositors"
cp -r "$PAYLOAD/compositors/kwin" "$PKG/usr/share/cyberrealm/compositors/kwin"
cp -r "$PAYLOAD/compositors/gnome" "$PKG/usr/share/cyberrealm/compositors/gnome"
cp -r "$PAYLOAD/compositors/hyprland" "$PKG/usr/share/cyberrealm/compositors/hyprland"
mkdir -p "$PKG/usr/lib/cyberrealm/compositors"
cp -r "$PAYLOAD/compositors/desktop-bridge" "$PKG/usr/lib/cyberrealm/compositors/desktop-bridge"

install -Dm644 "$PAYLOAD/LICENSE" "$PKG/usr/share/doc/cyberrealm/copyright"

install -d "$PKG/DEBIAN"
sed "s/__VERSION__/$VERSION/" "$SCRIPT_DIR/control" > "$PKG/DEBIAN/control"
install -m755 "$SCRIPT_DIR/postinst" "$PKG/DEBIAN/postinst"
install -m755 "$SCRIPT_DIR/prerm" "$PKG/DEBIAN/prerm"
SIZE_KB=$(du -sk "$PKG" | cut -f1)
echo "Installed-Size: $SIZE_KB" >> "$PKG/DEBIAN/control"

mkdir -p "$REPO_DIR/dist"
OUT="$REPO_DIR/dist/cyberrealm_${VERSION}_amd64.deb"
echo "build: building $OUT ..."
dpkg-deb --root-owner-group --build "$PKG" "$OUT"
echo "build: done — $(du -h "$OUT" | cut -f1)  $OUT"
