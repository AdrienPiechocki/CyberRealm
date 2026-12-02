# Binary package: installs the pre-built release tarball that
# .github/workflows/release.yml publishes (same artifact as the generic
# tarball install and the .deb/AUR packages — see ../README.md). Does not
# compile CyberRealm; only wlroots 0.19 is built from source (most RPM-based
# distros don't package it), via the shared ../common/ensure-wlroots.sh.
# (Some newer Fedora releases do ship wlroots0.19-devel — tried pulling
# that in preferentially via a boolean Requires, but rpm's solver doesn't
# reliably prefer it over the source-build tools below, nor order it before
# this package's own %post either way, so it isn't worth the complexity:
# simpler to always build from source, which works regardless.)
#
# Build: rpmbuild -bb cyberrealm.spec
# (needs %{_sourcedir}/cyberrealm-v%{version}-linux-x86_64.tar.zst and
#  %{_sourcedir}/ensure-wlroots.sh and
#  %{_sourcedir}/cyberrealm-install-integrations — see ../README.md)

%global debug_package %{nil}
# rpm auto-detects "Requires: libwlroots-0.19.so()(64bit)" by scanning the
# shipped binaries' ELF needed-libs — turning it into a HARD dependency that
# would make this package uninstallable on any RPM distro without a repo
# package providing that soname, bypassing ensure-wlroots.sh's source-build
# fallback entirely. Exclude it from auto-Requires so wlroots availability
# stays controlled by %post below (ldconfig/pkg-config check, build from
# source if neither finds it).
%global __requires_exclude ^libwlroots-0\\.19\\.so.*$

Name:           cyberrealm
Version:        0.0.1
Release:        1%{?dist}
Summary:        CyberRealm — a 3D environment desktop / Wayland compositor game
License:        Proprietary
URL:            https://github.com/AdrienPiechocki/CyberRealm
Source0:        https://github.com/AdrienPiechocki/CyberRealm/releases/download/v%{version}/cyberrealm-v%{version}-linux-x86_64.tar.zst
Source1:        ensure-wlroots.sh
Source2:        cyberrealm-install-integrations
BuildArch:      x86_64
# meson/ninja/gcc-c++/etc. are only needed the first time ensure-wlroots.sh
# builds wlroots 0.19 from source (Fedora doesn't package it) — this
# package itself does not compile CyberRealm.
Requires:       wayland-devel, wayland-protocols-devel, pixman, libdrm, xwayland-run, libinput
Requires:       vulkan-loader, mesa-vulkan-drivers, ffmpeg-free, libva
Requires:       libX11, libxkbcommon, pipewire, opus
Requires:       mesa-libgbm, mesa-libEGL, dbus-libs, python3-gobject
Requires:       openssh-clients, rsync, seatd, libseat
Requires:       ca-certificates, git, meson, ninja-build, pkgconf-pkg-config, gcc-c++, make
Requires:       vulkan-headers, pixman-devel, libdrm-devel, libinput-devel
Requires:       libavcodec-free-devel, libavutil-free-devel, libswscale-free-devel
Requires:       libva-devel, libxkbcommon-devel, pipewire-devel
Requires:       opus-devel, mesa-libgbm-devel, mesa-libEGL-devel, dbus-devel

%description
Pre-built release of CyberRealm: the already-exported game, its
GDExtension and its own xdg-desktop-portal-wlr build.

%prep
%setup -q -c -T
tar --zstd -xf %{SOURCE0}

%build
# Nothing to compile — this packages a pre-built release.

%install
PAYLOAD="cyberrealm-v%{version}-linux-x86_64"

# Same nested layout as the dev checkout (Game/build/ two levels under
# build/portal/) — the compositor resolves its bundled portal with a path
# relative to its own binary, baked in at build time.
install -d %{buildroot}/usr/lib/cyberrealm/Game/build
install -Dm755 "$PAYLOAD/Game/build/CyberRealm.x86_64" %{buildroot}/usr/lib/cyberrealm/Game/build/CyberRealm.x86_64
install -Dm644 "$PAYLOAD/Game/build/CyberRealm.pck" %{buildroot}/usr/lib/cyberrealm/Game/build/CyberRealm.pck
install -Dm755 "$PAYLOAD"/Game/build/libwaylandgodot.*.so %{buildroot}/usr/lib/cyberrealm/Game/build/
install -d %{buildroot}/usr/lib/cyberrealm/build
cp -r "$PAYLOAD/build/portal" %{buildroot}/usr/lib/cyberrealm/build/portal
install -Dm755 %{SOURCE1} %{buildroot}/usr/lib/cyberrealm/ensure-wlroots.sh

install -Dm755 "$PAYLOAD/compositors/cyberrealm-run" %{buildroot}/usr/bin/cyberrealm-run
install -Dm755 "$PAYLOAD/compositors/cyberrealm-launch" %{buildroot}/usr/bin/cyberrealm-launch
install -Dm755 "$PAYLOAD/compositors/cyberrealm-exec" %{buildroot}/usr/bin/cyberrealm-exec
install -Dm755 %{SOURCE2} %{buildroot}/usr/bin/cyberrealm-install-integrations

cat > %{buildroot}/usr/bin/cyberrealm <<'EOF'
#!/usr/bin/env bash
exec /usr/bin/cyberrealm-run /usr/lib/cyberrealm/Game/build/CyberRealm.x86_64 "$@"
EOF
chmod 755 %{buildroot}/usr/bin/cyberrealm

install -d %{buildroot}/usr/share/applications
cat > %{buildroot}/usr/share/applications/cyberrealm.desktop <<'EOF'
[Desktop Entry]
Name=CyberRealm
Comment=Open CyberRealm (3D environment desktop)
Exec=/usr/bin/cyberrealm
Type=Application
Categories=Game;
StartupNotify=false
EOF

cat > %{buildroot}/usr/bin/cyberrealm-kms-session <<'EOF'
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
chmod 755 %{buildroot}/usr/bin/cyberrealm-kms-session

install -d %{buildroot}/usr/share/wayland-sessions
cat > %{buildroot}/usr/share/wayland-sessions/cyberrealm-kms.desktop <<'EOF'
[Desktop Entry]
Name=CyberRealm (KMS)
Comment=CyberRealm as a standalone session (Godot KMS display driver)
Exec=/usr/bin/cyberrealm-kms-session
Type=Application
EOF

install -d %{buildroot}/usr/share/cyberrealm/compositors
cp -r "$PAYLOAD/compositors/kwin" %{buildroot}/usr/share/cyberrealm/compositors/kwin
cp -r "$PAYLOAD/compositors/gnome" %{buildroot}/usr/share/cyberrealm/compositors/gnome
cp -r "$PAYLOAD/compositors/hyprland" %{buildroot}/usr/share/cyberrealm/compositors/hyprland
install -d %{buildroot}/usr/lib/cyberrealm/compositors
cp -r "$PAYLOAD/compositors/desktop-bridge" %{buildroot}/usr/lib/cyberrealm/compositors/desktop-bridge

install -Dm644 "$PAYLOAD/LICENSE" %{buildroot}/usr/share/licenses/%{name}/LICENSE

%files
/usr/lib/cyberrealm/
/usr/bin/cyberrealm
/usr/bin/cyberrealm-run
/usr/bin/cyberrealm-launch
/usr/bin/cyberrealm-exec
/usr/bin/cyberrealm-kms-session
/usr/bin/cyberrealm-install-integrations
/usr/share/applications/cyberrealm.desktop
/usr/share/wayland-sessions/cyberrealm-kms.desktop
/usr/share/cyberrealm/
%license /usr/share/licenses/%{name}/LICENSE

%post
/usr/lib/cyberrealm/ensure-wlroots.sh /usr/lib/cyberrealm || echo "cyberrealm: could not build wlroots 0.19 — re-run: sudo /usr/lib/cyberrealm/ensure-wlroots.sh"
cat <<'EOF'
==> CyberRealm installed.
==>
==> Launch it:
==>   - from your application menu (CyberRealm), or
==>   - "cyberrealm" from a terminal, or
==>   - pick "CyberRealm (KMS)" in your login manager for a standalone
==>     session (no host compositor).
==>
==> Per-desktop integration (KWin/GNOME/Hyprland fullscreen + focus) is NOT
==> applied automatically — a package cannot write to your $HOME. Run once,
==> as yourself (no sudo):
==>   cyberrealm-install-integrations
==>
==> LAN multiplayer needs UDP 7777 (session) and UDP 9999 (discovery) open
==> in your firewall; drag & drop file sharing additionally needs TCP 22
==> and an enabled sshd on machines that want to RECEIVE files:
==>   sudo systemctl enable --now sshd
EOF

%preun
if [ "$1" = "0" ]; then
cat <<'EOF'
==> Removing CyberRealm. This does NOT remove, on its own:
==>   - the per-user integrations installed by cyberrealm-install-integrations
==>     (~/.local/share/kwin/scripts/cyberrealm, ~/.local/share/gnome-shell/
==>     extensions/cyberrealm@cyberrealm.local, ~/.config/hypr/cyberrealm.lua)
==>   - firewall rules you opened for multiplayer
==> Remove those yourself if you no longer need them.
EOF
fi

%changelog
* Tue Dec 02 2025 Adrien Piechocki - 0.0.1-1
- Initial packaging.
