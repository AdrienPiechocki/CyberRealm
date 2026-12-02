# cyberrealm-bin (AUR-style PKGBUILD)

A binary package: installs the same pre-built release tarball that
`package.sh` / `.github/workflows/release.yml` publish (see
`../README.md`), through `pacman` instead of the generic `install.sh`.
Does not compile CyberRealm — only downloads the already-built release.

## Build & install

Without cloning the repo: every GitHub release also carries a
`cyberrealm-bin-<version>-PKGBUILD.tar.gz` bundle (PKGBUILD + the files it
needs, `pkgver` already set, `.SRCINFO` already generated) — download it
from the release page, extract it, and:

```bash
makepkg -si
```

Or, from a clone of this repo:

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

The downloadable bundle above is produced automatically by CI
(`bundle.sh`, called from `.github/workflows/release.yml`) on every `v*`
tag — `pkgver` and `.SRCINFO` are already right there, nothing to do.

This project isn't published to the actual AUR (aur.archlinux.org) — that
would need a separate, manual push to its own git remote:

1. Bump `pkgver` in `PKGBUILD` to match the new tag (without the leading
   `v`).
2. `updpkgsums` (downloads the release tarball to compute its checksum —
   wait for the GitHub Actions release build to finish first).
3. `makepkg --printsrcinfo > .SRCINFO`.
4. Push to `ssh://aur@aur.archlinux.org/cyberrealm-bin.git`.
