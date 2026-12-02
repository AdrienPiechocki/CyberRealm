# cyberrealm.rpm

A binary RPM: installs the same pre-built release tarball published on
GitHub Releases (see `../README.md`), through `dnf`/`rpm` instead of the
generic `install.sh`. Does not compile CyberRealm — only downloads the
already-built release and repackages it.

## Build

```bash
./build.sh 0.0.1          # downloads the v0.0.1 release tarball
# or, reusing a tarball you already have:
./build.sh 0.0.1 /path/to/cyberrealm-v0.0.1-linux-x86_64.tar.zst
```

Produces `../../dist/cyberrealm-0.0.1-1.*.x86_64.rpm`. Needs `rpmbuild`
(package `rpm-build` on Fedora/RHEL).

## Install

```bash
sudo dnf install ./cyberrealm-0.0.1-1.*.x86_64.rpm
```

`wlroots 0.19` isn't packaged by Fedora/RHEL — `%post` builds it from
source on first install (needs the `meson`/`ninja-build`/`gcc-c++`
dependencies declared in the spec, pulled in automatically by `dnf`).

## After install

Per-desktop integrations (KWin/GNOME/Hyprland) can't be installed to every
user's `$HOME` by the package itself — run once, as yourself:

```bash
cyberrealm-install-integrations
```
