# cyberrealm.deb

A binary .deb: installs the same pre-built release tarball published on
GitHub Releases (see `../README.md`), through `dpkg`/`apt` instead of the
generic `install.sh`. Does not compile CyberRealm — only downloads the
already-built release and repackages it.

## Build

```bash
./build.sh 0.0.1          # downloads the v0.0.1 release tarball
# or, reusing a tarball you already have:
./build.sh 0.0.1 /path/to/cyberrealm-v0.0.1-linux-x86_64.tar.zst
```

Produces `../../dist/cyberrealm_0.0.1_amd64.deb`. Needs `dpkg-deb`
(package `dpkg-dev` on Debian/Ubuntu).

## Install

```bash
sudo apt install ./cyberrealm_0.0.1_amd64.deb
```

`wlroots 0.19` isn't packaged by Debian/Ubuntu — `postinst` builds it from
source on first install (needs the `build-essential`/`meson`/`ninja-build`
dependencies declared in `control`, pulled in automatically by `apt`).

## After install

Per-desktop integrations (KWin/GNOME/Hyprland) can't be installed to every
user's `$HOME` by the package itself — run once, as yourself:

```bash
cyberrealm-install-integrations
```
