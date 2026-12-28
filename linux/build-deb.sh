#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "Usage: bash linux/build-deb.sh VERSION OUTPUT_DIRECTORY" >&2
    exit 2
fi

version=$1
dpkg --validate-version "$version"
output_dir=$2
arch=$(dpkg --print-architecture)
source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
package=codex-context-meter
app_id=io.github.owen31302.CodexContextMeter.Panel
staging=$(mktemp -d)
trap 'rm -rf -- "$staging"' EXIT

install -d "$staging/DEBIAN" "$staging/usr/bin" "$staging/usr/lib/$package" \
    "$staging/usr/share/applications" "$staging/usr/share/doc/$package"
bash "$source_dir/build-panel-client.sh" "$staging/usr/lib/$package/panel-client"
for file in meter.py panel.py popup.py usage.py details.py; do
    install -m644 "$source_dir/$file" "$staging/usr/lib/$package/"
done
install -m755 "$source_dir/debian/codex-context-meter-panel" "$staging/usr/bin/"
install -m644 "$source_dir/debian/$app_id.desktop" "$staging/usr/share/applications/"
install -m644 "$source_dir/xdg-shell.xml" "$staging/usr/share/doc/$package/"

cat > "$staging/DEBIAN/control" <<CONTROL
Package: $package
Version: $version
Architecture: $arch
Section: utils
Priority: optional
Maintainer: Owen <owen31302@users.noreply.github.com>
Depends: libc6 (>= 2.34), libwayland-client0 (>= 1.20), python3 (>= 3.12), python3-gi, python3-cairo, python3-gi-cairo, gir1.2-gtk-4.0, fonts-open-sans, fonts-noto-cjk, xdg-utils
Homepage: https://github.com/owen31302/codex-context-meter
Description: Codex context and quota meter for the COSMIC panel
 View the active Codex conversation's context usage and account quota.
 Open the panel applet for recent conversations and local usage history.
CONTROL

mkdir -p "$output_dir"
dpkg-deb --build --root-owner-group "$staging" "$output_dir/${package}_${version}_${arch}.deb"
