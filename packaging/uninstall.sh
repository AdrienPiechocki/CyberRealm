#!/usr/bin/env bash

# Reverses everything this package's install.sh created — the copied game
# payload (~/.local/share/cyberrealm), helpers, desktop/KMS launchers,
# compositor integrations (KWin / GNOME / Hyprland) and firewall rules.
# System packages installed via the distro package manager are NOT removed.

set -euo pipefail

PREFIX="$HOME/.local/share/cyberrealm"
MANIFEST="$HOME/.local/state/cyberrealm/manifest"
GNOME_UUID="cyberrealm@cyberrealm.local"

ASSUME_YES=0
for arg in "$@"; do
    case "$arg" in
        --yes|-y)  ASSUME_YES=1 ;;
        --help|-h)
            cat <<'HELP'
Usage: ./uninstall.sh [--yes]

Remove everything this package's install.sh created:
  - the game payload (~/.local/share/cyberrealm)
  - user helpers (~/.local/bin/cyberrealm-*) and the .desktop launcher
  - the "CyberRealm (KMS)" login manager session entry
  - KWin script (removed + disabled), GNOME extension, Hyprland rule/require
  - firewall rules opened for UDP 7777/9999 and TCP 22/7778

System packages installed by install.sh are NOT removed.

  --yes   skip the confirmation prompt
  --help  show this help
HELP
            exit 0
            ;;
    esac
done

if [[ $EUID -eq 0 ]]; then
    as_root() { "$@"; }
else
    as_root() { command sudo "$@"; }
fi

if [[ "$ASSUME_YES" -ne 1 ]]; then
    if [[ ! -t 0 ]]; then
        echo "uninstall: no terminal — run with --yes to force removal." >&2
        exit 1
    fi
    printf 'This will remove CyberRealm and everything its installer created.\nContinue? [y/N] '
    read -r ans
    case "$ans" in
        y|Y|yes|YES|Yes) ;;
        *) echo "uninstall: aborted."; exit 0 ;;
    esac
fi

echo "uninstall: reading install manifest ..."
KWIN_DONE=0
GNOME_DONE=0
HYPR_DONE=0
FIREWALL_DONE=0
KMS_DONE=0
if [[ -f "$MANIFEST" ]]; then
    # shellcheck disable=SC1090
    (set +u; . "$MANIFEST"
     [[ "${kwin:-0}" == 1 ]] && KWIN_DONE=1
     [[ "${gnome_extension:-0}" == 1 ]] && GNOME_DONE=1
     [[ "${hyprland:-0}" == 1 ]] && HYPR_DONE=1
     [[ "${firewall:-0}" == 1 ]] && FIREWALL_DONE=1
     [[ "${kms_session:-0}" == 1 ]] && KMS_DONE=1
     true)
else
    echo "uninstall: no manifest found — removing everything by known paths anyway."
    KWIN_DONE=1; GNOME_DONE=1; HYPR_DONE=1; FIREWALL_DONE=1; KMS_DONE=1
fi

echo "uninstall: removing the game and helpers ..."
rm -rf "$PREFIX"
rm -f "$HOME/.local/bin/cyberrealm-run" "$HOME/.local/bin/cyberrealm-launch" \
      "$HOME/.local/bin/cyberrealm-exec" "$HOME/.local/bin/cyberrealm-kms-session"
rm -f "$HOME/.local/share/applications/cyberrealm.desktop"

if [[ "$KMS_DONE" -eq 1 ]]; then
    echo "uninstall: removing the KMS session entry (sudo) ..."
    as_root rm -f /usr/share/wayland-sessions/cyberrealm-kms.desktop
fi

if [[ "$KWIN_DONE" -eq 1 ]]; then
    echo "uninstall: removing the KWin script ..."
    if command -v kpackagetool6 >/dev/null 2>&1; then
        kpackagetool6 -t KWin/Script -r cyberrealm >/dev/null 2>&1 || true
    fi
    rm -rf "$HOME/.local/share/kwin/scripts/cyberrealm"
    if command -v kwriteconfig6 >/dev/null 2>&1; then
        kwriteconfig6 --file kwinrc --group Plugins --key cyberrealmEnabled false
    fi
    qdbus6 org.kde.KWin /KWin reconfigure 2>/dev/null || true
fi

if [[ "$GNOME_DONE" -eq 1 ]]; then
    echo "uninstall: removing the GNOME Shell extension ..."
    command -v gnome-extensions >/dev/null 2>&1 && gnome-extensions disable "$GNOME_UUID" >/dev/null 2>&1 || true
    rm -rf "$HOME/.local/share/gnome-shell/extensions/$GNOME_UUID"
fi

if [[ "$HYPR_DONE" -eq 1 ]]; then
    HYPR_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
    HYPR_CONFIG="$HYPR_DIR/hyprland.lua"
    echo "uninstall: removing the Hyprland rule ..."
    rm -f "$HYPR_DIR/cyberrealm.lua"
    if [[ -f "$HYPR_CONFIG" ]]; then
        sed -i '/require("cyberrealm")/d' "$HYPR_CONFIG"
        hyprctl reload >/dev/null 2>&1 || true
    fi
fi

if [[ "$FIREWALL_DONE" -eq 1 ]]; then
    echo "uninstall: removing firewall rules (udp 7777/9999, tcp 22/7778) ..."
    if command -v ufw >/dev/null 2>&1 && as_root ufw status >/dev/null 2>&1; then
        as_root ufw delete allow 7777/udp 2>/dev/null || true
        as_root ufw delete allow 9999/udp 2>/dev/null || true
        as_root ufw delete allow 22/tcp 2>/dev/null || true
        as_root ufw delete allow 7778/tcp 2>/dev/null || true
    elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
        as_root firewall-cmd --permanent --remove-port=7777/udp 2>/dev/null || true
        as_root firewall-cmd --permanent --remove-port=9999/udp 2>/dev/null || true
        as_root firewall-cmd --permanent --remove-port=22/tcp 2>/dev/null || true
        as_root firewall-cmd --permanent --remove-port=7778/tcp 2>/dev/null || true
        as_root firewall-cmd --reload 2>/dev/null || true
    elif command -v nft >/dev/null 2>&1; then
        for rule in cyberrealm-udp-7777 cyberrealm-udp-9999 cyberrealm-tcp-22 cyberrealm-tcp-7778; do
            handle="$(as_root nft -a list chain inet filter input 2>/dev/null | grep "$rule" | grep -oE 'handle [0-9]+' | awk '{print $2}')"
            [[ -n "$handle" ]] && as_root nft delete rule inet filter input handle "$handle" 2>/dev/null || true
        done
    fi
fi

rm -rf "$HOME/.local/state/cyberrealm"

echo
echo "uninstall: done."
