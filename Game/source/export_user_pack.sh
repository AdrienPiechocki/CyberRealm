#!/usr/bin/env bash
# Exporte res://user/ (niveaux, avatars, assets, scripts) en un pack que le jeu
# monte au démarrage depuis ~/.config/cyberrealm/user/. Ne demande que l'éditeur
# Godot 4.7.2 (pas de compilation du jeu).
#
# Usage: ./export_user_pack.sh [nom]      (défaut : "mon-monde")
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
NAME="${1:-mon-monde}"
GODOT="${GODOT:-godot}"
DEST="${XDG_CONFIG_HOME:-$HOME/.config}/cyberrealm/user"
mkdir -p "$DEST"
"$GODOT" --headless --path . --import
"$GODOT" --headless --path . --export-pack "UserPack" "$DEST/$NAME.pck"
echo "Pack installé : $DEST/$NAME.pck (relance le jeu)"
