#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
PREFIX="$HOME/.local/share/cyberrealm"
GAME="$PREFIX/Game/build/CyberRealm.x86_64"

# Installer for a pre-built CyberRealm release (this script ships inside the
# release tarball, next to the game's own build output — no clone, no scons,
# no Godot editor, no compiling the game itself). It only installs RUNTIME
# dependencies, copies the payload into place, and wires up the same desktop
# launcher / KMS session / compositor integrations as the developer
# install.sh (see the project repository for that one, used to BUILD a
# release in the first place).
#
# wlroots 0.19 is the one thing that may still need building here: most
# distros don't package it. On Arch it comes from the AUR (makepkg); on
# others it's built from source with meson/ninja. Either way this only
# compiles wlroots itself, not CyberRealm.

GNOME_WANTED="auto"
ASSUME_YES=0
DO_PACKAGES=1
DO_FIREWALL=1
DO_KWIN=1
DO_GNOME_EXT=1
DO_HYPRLAND=1
KMS_WANTED=1

usage() {
    cat <<'HELP'
Usage: ./install.sh [options]

Install this pre-built CyberRealm release on Arch, Debian/Ubuntu or
Fedora/RHEL based distros. Without --yes you are asked before each major
step (system packages, KWin, firewalld ports, Hyprland config, KMS session).

  --with-kms          (default) install the "CyberRealm (KMS)" Wayland
                      session entry (needs sudo for /usr/share) — the game
                      runs as its own session, no host compositor needed
  --without-kms       skip the KMS session entry
  --with-gnome        force the GNOME Shell extension (fullscreen + focus)
  --without-gnome     disable all GNOME-specific steps
  --yes               accept every default, never prompt
  --no-packages       skip the system dependency install
  --no-firewall       don't open firewall ports
  --no-kwin           skip the KWin integration
  --no-gnome-ext      skip the GNOME Shell extension
  --no-hyprland       skip the Hyprland config edit
  --help              show this help

Uninstall with ./uninstall.sh
HELP
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --with-kms)      KMS_WANTED=1 ;;
        --without-kms)   KMS_WANTED=0 ;;
        --with-gnome)    GNOME_WANTED="yes" ;;
        --without-gnome) GNOME_WANTED="no" ;;
        --yes)           ASSUME_YES=1 ;;
        --no-packages)   DO_PACKAGES=0 ;;
        --no-firewall)   DO_FIREWALL=0 ;;
        --no-kwin)       DO_KWIN=0 ;;
        --no-gnome-ext)  DO_GNOME_EXT=0 ;;
        --no-hyprland)   DO_HYPRLAND=0 ;;
        --help|-h)       usage; exit 0 ;;
        *)
            echo "install: unknown option: $1" >&2
            echo "          run './install.sh --help' for usage." >&2
            exit 1
            ;;
    esac
    shift
done

if [[ $EUID -eq 0 ]]; then
    as_root() { "$@"; }
else
    as_root() { command sudo "$@"; }
fi

confirm() {
    [[ "$ASSUME_YES" -eq 1 ]] && return 0
    [[ ! -t 0 ]] && return 0
    local ans
    while true; do
        printf '%s [Y/n] ' "$1"
        read -r ans
        case "$ans" in
            ""|y|Y|yes|YES|Yes) return 0 ;;
            n|N|no|NO|No) return 1 ;;
        esac
    done
}

# --- Distribution detection ------------------------------------------------
PKG_MGR=""
DISTRO_ID=""
DISTRO_ID_LIKE=""

detect_pkg_manager() {
    if [[ -r /etc/os-release ]]; then
        DISTRO_ID="$(. /etc/os-release && printf '%s' "${ID:-}")"
        DISTRO_ID_LIKE="$(. /etc/os-release && printf '%s' "${ID_LIKE:-}")"
    fi
    case "$DISTRO_ID $DISTRO_ID_LIKE" in
        *arch*)            PKG_MGR="pacman" ;;
        *debian*|*ubuntu*) PKG_MGR="apt" ;;
        *fedora*|*rhel*)   PKG_MGR="dnf" ;;
        *)
            echo "install: unsupported distribution (ID=$DISTRO_ID, ID_LIKE=$DISTRO_ID_LIKE)." >&2
            echo "          Supported families: Arch, Debian/Ubuntu, Fedora/RHEL." >&2
            exit 1
            ;;
    esac
    echo "install: detected $DISTRO_ID (${DISTRO_ID_LIKE:-none}) — using $PKG_MGR."
}

# --- System packages (runtime only — the game itself is pre-built) ---------
install_system_packages() {
    local pkgs=()
    case "$PKG_MGR" in
        pacman)
            pkgs=(wayland wayland-protocols pixman libdrm xwayland-satellite \
                  libinput meson ninja pkgconf vulkan-icd-loader \
                  xdg-desktop-portal-wlr ffmpeg libva-mesa-driver libva libx11 openssh rsync \
                  libxkbcommon pipewire opus mesa python-gobject)
            ;;
        apt)
            pkgs=(wayland-protocols libwayland-client0 libwayland-server0 libpixman-1-0 libdrm2 xwayland \
                  libinput10 meson ninja-build pkg-config libvulkan1 mesa-vulkan-drivers \
                  ffmpeg libavcodec-extra libva2 \
                  libx11-6 libxkbcommon0 libpipewire-0.3-0 libopus0 \
                  libgbm1 libegl1 libdbus-1-3 openssh-client rsync python3-gi gir1.2-glib-2.0 \
                  build-essential libwayland-dev libpixman-1-dev libdrm-dev libinput-dev \
                  libvulkan-dev libavcodec-dev libavutil-dev libswscale-dev libva-dev \
                  libxkbcommon-dev libpipewire-0.3-dev libspa-0.2-dev libopus-dev libgbm-dev libegl-dev libdbus-1-dev)
            ;;
        dnf)
            pkgs=(wayland-protocols-devel wayland-devel pixman libdrm xwayland-run \
                  libinput meson ninja-build pkgconf-pkg-config vulkan-loader mesa-vulkan-drivers \
                  ffmpeg-free libva openssh-clients rsync \
                  libX11 libxkbcommon pipewire opus mesa-libgbm mesa-libEGL dbus-libs python3-gobject \
                  gcc-c++ make vulkan-headers pixman-devel libdrm-devel libinput-devel \
                  libavcodec-free-devel libavutil-free-devel libswscale-free-devel libva-devel \
                  libxkbcommon-devel pipewire-devel libspa-devel opus-devel \
                  mesa-libgbm-devel mesa-libEGL-devel dbus-devel)
            ;;
    esac
    if [[ "$KMS_WANTED" -eq 1 ]]; then
        case "$PKG_MGR" in
            pacman) pkgs+=(seatd) ;;
            apt)    pkgs+=(libseat-dev libseat1 libudev-dev) ;;
            dnf)    pkgs+=(libseat libseat-devel systemd-devel) ;;
        esac
    fi
    echo "install: installing system packages via $PKG_MGR:"
    printf '          %s\n' "${pkgs[*]}" | fold -s -w 76 | sed 's/^/          /'
    case "$PKG_MGR" in
        pacman)
            local missing=() p present
            for p in "${pkgs[@]}"; do
                present=0
                if pacman -Q "$p" >/dev/null 2>&1; then
                    present=1
                elif pacman -Qg "$p" >/dev/null 2>&1; then
                    present=1
                fi
                if [[ "$present" -eq 0 ]]; then
                    missing+=("$p")
                fi
            done
            if ((${#missing[@]} > 0)); then
                echo "install: pacman — installing missing: ${missing[*]}"
                as_root pacman -S --needed --noconfirm "${missing[@]}"
            else
                echo "install: all base packages already present."
            fi
            ;;
        apt)
            as_root apt-get update
            as_root apt-get install -y "${pkgs[@]}" || {
                echo "install: apt install failed — check the package list above or install those" >&2
                echo "          dependencies manually, then re-run ./install.sh --no-packages" >&2
                exit 1
            }
            ;;
        dnf)
            as_root dnf install -y "${pkgs[@]}" || {
                echo "install: dnf install failed — check the package list above (e.g. ffmpeg-free is" >&2
                echo "          Fedora's ffmpeg; for H.264 support enable RPM Fusion) and re-run" >&2
                echo "          ./install.sh --no-packages" >&2
                exit 1
            }
            ;;
    esac
}

# --- wlroots 0.19 -----------------------------------------------------------
# The compositor is built against the wlroots 0.19 ABI. Most distros don't
# package it: AUR build on Arch, meson/ninja build from source elsewhere.
ensure_wlroots() {
    if pkg-config --exists wlroots-0.19; then
        echo "install: wlroots-0.19 found via pkg-config."
        return
    fi
    if [[ "$PKG_MGR" == "pacman" ]]; then
        echo "install: wlroots-0.19 missing from the official Arch repos — building from AUR ..."
        local aur
        aur="$(mktemp -d)"
        git clone --depth 1 https://aur.archlinux.org/wlroots0.19.git "$aur/wlroots0.19"
        local k
        for k in $(sed -n 's/^validpgpkeys=//p' "$aur/wlroots0.19/PKGBUILD" | grep -oE '[0-9A-Fa-f]{16,}'); do
            echo "install: importing GPG key $k (AUR wlroots0.19) ..."
            gpg --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys "$k" 2>/dev/null \
                || gpg --batch --keyserver hkps://keys.openpgp.org --recv-keys "$k" 2>/dev/null \
                || echo "install: warning — could not import GPG key $k; makepkg may fail its signature check." >&2
        done
        (cd "$aur/wlroots0.19" && makepkg -s --noconfirm)
        as_root pacman -U --noconfirm "$aur"/wlroots0.19/wlroots0.19-*.pkg.tar.zst
        rm -rf "$aur"
    else
        local src="$PREFIX/build/wlroots-src"
        local build="$PREFIX/build/wlroots-build"
        local prefix="$PREFIX/build/wlroots"
        if [[ ! -d "$src" ]]; then
            echo "install: building wlroots 0.19.3 from source into $prefix ..."
            git clone --depth 1 --branch 0.19.3 https://gitlab.freedesktop.org/wlroots/wlroots.git "$src"
        fi
        if [[ ! -f "$build/build.ninja" ]]; then
            meson setup "$build" "$src" --buildtype release --prefix "$prefix"
        else
            meson setup --reconfigure "$build" "$src" --buildtype release --prefix "$prefix"
        fi
        ninja -C "$build"
        meson install -C "$build"
        export LD_LIBRARY_PATH="$prefix/lib:$prefix/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        echo "install: wlroots 0.19 built into $prefix — LD_LIBRARY_PATH will need it at runtime (see cyberrealm-run)."
        mkdir -p "$PREFIX/env.d"
        printf 'LD_LIBRARY_PATH=%q:${LD_LIBRARY_PATH:-}\n' "$prefix/lib" > "$PREFIX/env.d/wlroots.env"
    fi
}

# --- Firewall --------------------------------------------------------------
firewall_open() {
    local proto="$1" port="$2" do_fwcmd
    if command -v ufw >/dev/null 2>&1 && as_root ufw status >/dev/null 2>&1; then
        as_root ufw allow "$port/$proto"
    elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
        as_root firewall-cmd --permanent --add-port="$port/$proto"
        do_fwcmd=1
    elif command -v nft >/dev/null 2>&1 && as_root nft list ruleset >/dev/null 2>&1; then
        if ! as_root nft list chain inet filter input >/dev/null 2>&1; then
            echo "install: nft chain 'inet filter input' not found — open $proto/$port manually."
        elif ! as_root nft list chain inet filter input | grep -q "cyberrealm-$proto-$port"; then
            as_root nft add rule inet filter input "$proto" dport "$port" accept comment "cyberrealm-$proto-$port" \
                || echo "install: could not add nft rule for $proto/$port — open it manually."
        fi
    elif command -v iptables >/dev/null 2>&1; then
        as_root iptables -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null \
            || as_root iptables -I INPUT -p "$proto" --dport "$port" -j ACCEPT
    else
        echo "install: no firewall backend detected (ufw/firewalld/nft/iptables)."
        echo "          Manually open UDP ports 7777 & 9999 and TCP 22."
        return
    fi
    [[ -n "${do_fwcmd:-}" ]] && as_root firewall-cmd --reload
}

# --- Main -----------------------------------------------------------------
cd "$SCRIPT_DIR"
detect_pkg_manager

if [[ ! -x "$SCRIPT_DIR/Game/build/CyberRealm.x86_64" ]]; then
    echo "install: $SCRIPT_DIR/Game/build/CyberRealm.x86_64 missing — this doesn't look like a CyberRealm" >&2
    echo "          release package. Re-download it, or build from source with the project's own install.sh." >&2
    exit 1
fi

if [[ "$DO_PACKAGES" -eq 1 ]] && confirm "install: install system dependencies via $PKG_MGR?"; then
    install_system_packages
else
    echo "install: skipping system packages (--no-packages or declined)."
fi

mkdir -p "$PREFIX"
ensure_wlroots

# --- Payload -----------------------------------------------------------
# Keeps the SAME nested layout as the project repo (Game/build/... two levels
# under build/portal/...): the compositor resolves the bundled portal with a
# path relative to its own binary, baked in at build time.
echo "install: copying the game into $PREFIX ..."
mkdir -p "$PREFIX/Game/build" "$PREFIX/build"
cp -f "$SCRIPT_DIR/Game/build/CyberRealm.x86_64" "$PREFIX/Game/build/"
cp -f "$SCRIPT_DIR/Game/build/CyberRealm.pck" "$PREFIX/Game/build/"
cp -f "$SCRIPT_DIR/Game/build"/libwaylandgodot.*.so "$PREFIX/Game/build/"
rm -rf "$PREFIX/build/portal"
cp -r "$SCRIPT_DIR/build/portal" "$PREFIX/build/portal"
rm -rf "$PREFIX/compositors/desktop-bridge"
mkdir -p "$PREFIX/compositors"
cp -r "$SCRIPT_DIR/compositors/desktop-bridge" "$PREFIX/compositors/desktop-bridge"
GAME="$PREFIX/Game/build/CyberRealm.x86_64"

# --- App launch wrapper inside the game -------------------------------------
install -Dm755 "$SCRIPT_DIR/compositors/cyberrealm-launch" "$HOME/.local/bin/cyberrealm-launch"

# --- Game launcher (cyberrealm-run) -----------------------------------------
install -Dm755 "$SCRIPT_DIR/compositors/cyberrealm-run" "$HOME/.local/bin/cyberrealm-run"

# --- Runtime commands (cyberrealm-exec) -------------------------------------
install -Dm755 "$SCRIPT_DIR/compositors/cyberrealm-exec" "$HOME/.local/bin/cyberrealm-exec"

# --- Game .desktop launcher ------------------------------------------------
mkdir -p "$HOME/.local/share/applications"
cat > "$HOME/.local/share/applications/cyberrealm.desktop" <<EOF
[Desktop Entry]
Name=CyberRealm
Comment=Open CyberRealm (3D environment desktop)
Exec=$HOME/.local/bin/cyberrealm-run "$GAME"
Type=Application
Categories=Game;
StartupNotify=false
EOF
echo "install: desktop launcher installed — CyberRealm is in your application menu."

# --- KMS session (login manager entry) ----------------------------------------
KMS_SESSION_INSTALLED=0
KMS_SESSION_FILE="/usr/share/wayland-sessions/cyberrealm-kms.desktop"
if [[ "$KMS_WANTED" -eq 1 ]]; then
    install -d "$HOME/.local/bin"
    cat > "$HOME/.local/bin/cyberrealm-kms-session" <<EOF
#!/usr/bin/env bash
# Generated by this package's install.sh: standalone CyberRealm session (no host compositor).
LOG_DIR="\${XDG_STATE_HOME:-\$HOME/.local/state}/cyberrealm"
mkdir -p "\$LOG_DIR"
[[ -f "\$LOG_DIR/kms-session.log" ]] && mv -f "\$LOG_DIR/kms-session.log" "\$LOG_DIR/kms-session.log.old"
exec > "\$LOG_DIR/kms-session.log" 2>&1
[[ -f "\${XDG_CONFIG_HOME:-\$HOME/.config}/cyberrealm/kms.env" ]] && . "\${XDG_CONFIG_HOME:-\$HOME/.config}/cyberrealm/kms.env"
export CYBERREALM_KMS_OUTPUT CYBERREALM_KMS_MODE
RUN=("$HOME/.local/bin/cyberrealm-run" "$GAME" --display-driver kms --rendering-driver vulkan)
if command -v stdbuf >/dev/null 2>&1; then
    RUN=(stdbuf -oL -eL "\${RUN[@]}")
fi
"\${RUN[@]}"
rc=\$?
sleep "\${CYBERREALM_KMS_LOGOUT_DELAY:-3}"
if [[ -n "\${XDG_SESSION_ID:-}" ]]; then
    loginctl terminate-session "\$XDG_SESSION_ID" >/dev/null 2>&1 || true
fi
exit "\$rc"
EOF
    chmod 755 "$HOME/.local/bin/cyberrealm-kms-session"
    if confirm "install: install the \"CyberRealm (KMS)\" session entry in /usr/share/wayland-sessions (sudo)?"; then
        tmp_desktop="$(mktemp)"
        cat > "$tmp_desktop" <<EOF
[Desktop Entry]
Name=CyberRealm (KMS)
Comment=CyberRealm as a standalone session (Godot KMS display driver)
Exec=$HOME/.local/bin/cyberrealm-kms-session
Type=Application
EOF
        as_root install -Dm644 "$tmp_desktop" "$KMS_SESSION_FILE"
        rm -f "$tmp_desktop"
        KMS_SESSION_INSTALLED=1
        echo "install: KMS session installed — pick \"CyberRealm (KMS)\" in your login manager."
        echo "          Log: ~/.local/state/cyberrealm/kms-session.log (keep an ssh open on first try)"
    else
        echo "install: KMS session entry skipped (declined)."
    fi
fi

# --- KWin script -----------------------------------------------------------
KWIN_SRC="$SCRIPT_DIR/compositors/kwin/cyberrealm.kwinscript"
if [[ "$DO_KWIN" -eq 1 ]] \
    && { command -v kpackagetool6 >/dev/null 2>&1 || [[ "${XDG_CURRENT_DESKTOP:-}" == *KDE* ]]; } \
    && confirm "install: install the KWin (KDE Plasma) integration?"; then
    if command -v kpackagetool6 >/dev/null 2>&1; then
        if ! kpackagetool6 -t KWin/Script -i "$KWIN_SRC" >/dev/null 2>&1; then
            kpackagetool6 -t KWin/Script -u "$KWIN_SRC" >/dev/null
        fi
    else
        KWIN_DST="$HOME/.local/share/kwin/scripts/cyberrealm"
        mkdir -p "$KWIN_DST/contents/code"
        install -m644 "$KWIN_SRC/metadata.json" "$KWIN_DST/metadata.json"
        install -m644 "$KWIN_SRC/contents/code/main.js" "$KWIN_DST/contents/code/main.js"
    fi
    if command -v kwriteconfig6 >/dev/null 2>&1; then
        kwriteconfig6 --file kwinrc --group Plugins --key cyberrealmEnabled true
    fi
    if qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.isScriptLoaded cyberrealm 2>/dev/null; then
        qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript cyberrealm 2>/dev/null || true
        sleep 1
    fi
    qdbus6 org.kde.KWin /KWin reconfigure 2>/dev/null || true
else
    echo "install: KWin integration skipped (no KDE detected or declined)."
fi

# --- Firewall ---------------------------------------------------------------
if [[ "$DO_FIREWALL" -eq 1 ]] \
    && confirm "install: open UDP 7777/9999 and TCP 22/7778 in the firewall? (required for multiplayer)"; then
    firewall_open udp 7777
    firewall_open udp 9999
    firewall_open tcp 22
    firewall_open tcp 7778
    echo "install: firewalld/nft/iptables rules are session-scoped and may not survive a reboot;"
    echo "          for persistence prefer ufw or the firewalld config."
else
    echo "install: firewall ports not opened (declined or --no-firewall)."
    echo "          To play LAN multiplayer, open UDP 7777/9999 and TCP 22."
fi

# --- File sharing (drag & drop) ---------------------------------------------
if ! systemctl is-active --quiet sshd && ! systemctl is-enabled --quiet sshd; then
    echo "install: sshd inactive — to RECEIVE files via drag & drop:"
    echo "          sudo systemctl enable --now sshd"
fi

# --- GNOME Shell extension -----------------------------------------------------
GNOME_AVAILABLE=0
if command -v gnome-shell >/dev/null 2>&1 || command -v gnome-extensions >/dev/null 2>&1; then
    GNOME_AVAILABLE=1
fi
GNOME_INSTALL=0
case "$GNOME_WANTED" in
    yes) GNOME_INSTALL=1 ;;
    no)  GNOME_INSTALL=0 ;;
    auto) GNOME_INSTALL="$GNOME_AVAILABLE" ;;
esac
GNOME_UUID="cyberrealm@cyberrealm.local"
if [[ "$GNOME_INSTALL" -eq 1 ]] && command -v gnome-extensions >/dev/null 2>&1; then
    if [[ "$DO_GNOME_EXT" -eq 1 ]] \
        && confirm "install: install the GNOME Shell extension (fullscreen + focus)?"; then
        GNOME_SRC="$SCRIPT_DIR/compositors/gnome/$GNOME_UUID"
        GNOME_DST="$HOME/.local/share/gnome-shell/extensions/$GNOME_UUID"
        echo "install: installing GNOME Shell extension $GNOME_UUID ..."
        mkdir -p "$GNOME_DST"
        install -m644 "$GNOME_SRC/metadata.json" "$GNOME_DST/metadata.json"
        install -m644 "$GNOME_SRC/extension.js" "$GNOME_DST/extension.js"
        install -m644 "$GNOME_SRC/prefs.js" "$GNOME_DST/prefs.js"
        cp -r "$GNOME_SRC/schemas" "$GNOME_DST/schemas"
        if command -v glib-compile-schemas >/dev/null 2>&1; then
            glib-compile-schemas "$GNOME_DST/schemas"
        fi
        gnome-extensions enable "$GNOME_UUID" >/dev/null 2>&1 || true
        echo "install: GNOME extension active after a shell restart (Alt+F2 → r, or logout)."
    else
        echo "install: GNOME extension declined."
    fi
else
    echo "install: no GNOME session detected — GNOME extension ignored (--with-gnome to force)."
fi

# --- Hyprland (config Lua) ---------------------------------------------------
HYPR_RULE="$SCRIPT_DIR/compositors/hyprland/cyberrealm.lua"
HYPR_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
HYPR_CONFIG="$HYPR_DIR/hyprland.lua"
if [[ -f "$HYPR_CONFIG" ]]; then
    if [[ "$DO_HYPRLAND" -eq 1 ]] \
        && confirm "install: install the Hyprland window rule (~/.config/hypr)?"; then
        install -Dm644 "$HYPR_RULE" "$HYPR_DIR/cyberrealm.lua"
        if grep -q 'require("cyberrealm")' "$HYPR_CONFIG"; then
            echo "install: Hyprland — require(\"cyberrealm\") already in hyprland.lua."
        else
            printf '\nrequire("cyberrealm")\n' >> "$HYPR_CONFIG"
            echo "install: Hyprland — require(\"cyberrealm\") added to hyprland.lua."
        fi
        if hyprctl reload >/dev/null 2>&1; then
            echo "install: Hyprland — configuration reloaded."
        fi
    else
        echo "install: Hyprland rule skipped (declined)."
    fi
else
    echo "install: no Hyprland config found ($HYPR_CONFIG) — nothing to modify;"
    echo "          re-run after hyprland generates its config to activate the rule."
fi

# --- Install manifest -------------------------------------------------------
mkdir -p "$HOME/.local/state/cyberrealm"
cat > "$HOME/.local/state/cyberrealm/manifest" <<EOF
# CyberRealm install manifest — read by uninstall.sh (packaged release)
manifest_version=1
installed_at=$(date +%FT%T%z)
distro_id=$DISTRO_ID
distro_id_like=$DISTRO_ID_LIKE
pkg_manager=$PKG_MGR
prefix=$PREFIX
gnome_extension=0
kwin=0
hyprland=0
firewall=0
kms_session=0
EOF
if [[ -f "$HOME/.local/share/kwin/scripts/cyberrealm/contents/code/main.js" ]]; then
    sed -i 's/^kwin=0$/kwin=1/' "$HOME/.local/state/cyberrealm/manifest"
fi
if [[ -d "$HOME/.local/share/gnome-shell/extensions/$GNOME_UUID" ]]; then
    sed -i 's/^gnome_extension=0$/gnome_extension=1/' "$HOME/.local/state/cyberrealm/manifest"
fi
if [[ -f "$HYPR_DIR/cyberrealm.lua" ]]; then
    sed -i 's/^hyprland=0$/hyprland=1/' "$HOME/.local/state/cyberrealm/manifest"
fi
if [[ "$KMS_SESSION_INSTALLED" -eq 1 ]]; then
    sed -i 's/^kms_session=0$/kms_session=1/' "$HOME/.local/state/cyberrealm/manifest"
fi
if [[ "$DO_FIREWALL" -eq 1 ]]; then
    sed -i 's/^firewall=0$/firewall=1/' "$HOME/.local/state/cyberrealm/manifest"
fi

echo
echo "install: done. Launch the game with: $HOME/.local/bin/cyberrealm-run"
echo "          or from your application menu (CyberRealm)."
echo "          Uninstall everything it created with: ./uninstall.sh"
