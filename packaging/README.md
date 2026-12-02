# CyberRealm — pre-built release

This archive contains a pre-built CyberRealm: the exported game, its
compositor extension and its own `xdg-desktop-portal-wlr` build. No clone,
no Godot editor, no compiler needed for the game itself.

## Install

```sh
./install.sh
```

Asks before each step. Use `--yes` to accept every default, or run
`./install.sh --help` for all options (`--without-kms`, `--without-gnome`,
`--no-firewall`, ...).

This installs:

- **CyberRealm** as a normal desktop application (`.desktop` launcher, in
  your application menu) — launch it like any other app from an existing
  desktop session (GNOME, KDE Plasma, Hyprland...).
- **CyberRealm (KMS)**, a login-manager session entry — the game itself
  *is* the session: no host compositor runs underneath it. Pick it from
  your login manager's session list. Logging out of the game returns you
  to the login manager.

Both can be installed together; pick `--without-kms` to skip the second.

One thing may still get built from source on your machine: **wlroots
0.19**, which most distros don't package yet. On Arch it's built from the
AUR; elsewhere, from source with meson/ninja. That's wlroots only — not
CyberRealm itself.

## Your own world or avatar

Download `cyberrealm-creator-kit-*.tar.zst` from the same Releases page, open
it in the stock Godot 4.7.2 editor, build your level/avatar under `res://user/`,
then run `./export_user_pack.sh <name>`. The pack lands in
`~/.config/cyberrealm/user/` and the game mounts it at startup — no cloning, no
compiling. Details: `user/README.md` in the kit (`Game/source/user/README.md`
in the repo).

## Uninstall

```sh
./uninstall.sh
```

Removes everything `install.sh` created. System packages installed by it
are left alone (not removed).

## Multiplayer

LAN games need UDP 7777 (session) and UDP 9999 (discovery) reachable
between players; `install.sh` offers to open them in your firewall. File
sharing (drag & drop between players) additionally needs `sshd` running to
*receive* files — enable it yourself if you want that (`sudo systemctl
enable --now sshd`), it is not turned on automatically.

See the project's full README for everything else (gameplay, window
sharing, dedicated servers, troubleshooting).
