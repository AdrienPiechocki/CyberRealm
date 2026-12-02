#!/usr/bin/env bash
# Builds cyberrealm-<version>-1.x86_64.rpm via rpmbuild, from a CyberRealm
# release tarball (downloaded from GitHub Releases, or already present
# locally).
#
# Usage: ./build.sh <version> [path-to-tarball]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

VERSION="${1:?Usage: $0 <version> [path-to-tarball]}"
TARBALL="${2:-}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/SOURCES" "$WORK/BUILD" "$WORK/RPMS" "$WORK/SRPMS" "$WORK/BUILDROOT" "$WORK/SPECS"

if [[ -z "$TARBALL" ]]; then
    TARBALL="$WORK/SOURCES/cyberrealm-v$VERSION-linux-x86_64.tar.zst"
    URL="https://github.com/AdrienPiechocki/CyberRealm/releases/download/v$VERSION/cyberrealm-v$VERSION-linux-x86_64.tar.zst"
    echo "build: downloading $URL ..."
    curl -fL -o "$TARBALL" "$URL"
else
    cp -f "$TARBALL" "$WORK/SOURCES/cyberrealm-v$VERSION-linux-x86_64.tar.zst"
fi

cp -f "$SCRIPT_DIR/../common/ensure-wlroots.sh" "$WORK/SOURCES/ensure-wlroots.sh"
cp -f "$REPO_DIR/packaging/aur/cyberrealm-install-integrations" "$WORK/SOURCES/cyberrealm-install-integrations"
# rpm (re)defines %{version} from the spec's own "Version:" tag when it
# processes it, which happens *after* command-line --define macros are
# set — so a plain `--define "version ..."` alone is silently overridden
# back to whatever "Version:" says in the spec file. Rewrite that tag
# directly instead.
sed "s/^Version:\(\s*\).*/Version:\1$VERSION/" "$SCRIPT_DIR/cyberrealm.spec" > "$WORK/SPECS/cyberrealm.spec"

echo "build: running rpmbuild ..."
rpmbuild -bb \
    --define "_topdir $WORK" \
    "$WORK/SPECS/cyberrealm.spec"

mkdir -p "$REPO_DIR/dist"
cp -v "$WORK"/RPMS/*/cyberrealm-*.rpm "$REPO_DIR/dist/"
echo "build: done — see $REPO_DIR/dist/"
