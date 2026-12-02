# cyberrealm-bin (AUR-style PKGBUILD)

A binary package: installs the same pre-built release tarball that
`package.sh` / `.github/workflows/release.yml` publish (see
`../README.md`), through `pacman` instead of the generic `install.sh`.
Does not compile CyberRealm — only downloads the already-built release.

## Build & install

```bash
cd packaging/aur
makepkg -si
```

`wlroots0.19` is itself an AUR package (not in the official Arch repos) —
`makepkg -si` alone won't fetch it; build it first (see
https://aur.archlinux.org/packages/wlroots0.19) or use an AUR helper
(`yay -S cyberrealm-bin`, once this PKGBUILD is published there).

## After install

`pacman -S`/`-U` can't write to every user's `$HOME`, so the per-desktop
integrations (KWin script, GNOME Shell extension, Hyprland window rule)
aren't applied automatically. Run once, as yourself:

```bash
cyberrealm-install-integrations
```

Everything else — the `.desktop` launcher, the `cyberrealm` command, and
the "CyberRealm (KMS)" login-manager session — is installed system-wide by
the package itself.

## Releasing a new version

1. Bump `pkgver` in `PKGBUILD` to match the new tag (without the leading
   `v`).
2. `updpkgsums` (downloads the release tarball to compute its checksum —
   wait for the GitHub Actions release build to finish first).
3. `makepkg --printsrcinfo > .SRCINFO`.
