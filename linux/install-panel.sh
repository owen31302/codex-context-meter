#!/bin/bash
set -euo pipefail

source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
app_id=io.github.owen31302.CodexContextMeter.Panel
data_dir=${XDG_DATA_HOME:-"$HOME/.local/share"}
config_dir=${XDG_CONFIG_HOME:-"$HOME/.config"}
app_dir="$data_dir/codex-context-meter"
panel_config="$config_dir/cosmic/com.system76.CosmicPanel.Panel/v1/plugins_wings"

build_dir=$(mktemp -d)
trap 'rm -rf -- "$build_dir"' EXIT
wayland-scanner client-header "$source_dir/xdg-shell.xml" "$build_dir/xdg-shell-client.h"
wayland-scanner private-code "$source_dir/xdg-shell.xml" "$build_dir/xdg-shell-protocol.c"
cc -std=c11 -O2 -Wall -Wextra -Werror -I"$build_dir" \
    "$source_dir/panel-client.c" "$build_dir/xdg-shell-protocol.c" \
    -lwayland-client -o "$build_dir/panel-client"

install -d "$app_dir" "$data_dir/applications"
install -m644 "$source_dir/meter.py" "$source_dir/panel.py" "$source_dir/popup.py" "$source_dir/usage.py" "$source_dir/details.py" "$app_dir/"
install -m755 "$build_dir/panel-client" "$app_dir/panel-client"
cat > "$data_dir/applications/$app_id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Codex Context Meter
Comment=Remaining conversation context and account usage
Exec=/usr/bin/env PATH=$HOME/.local/bin:/usr/bin:/bin "$app_dir/panel-client" "$app_dir/panel.py"
Icon=utilities-system-monitor
Terminal=false
NoDisplay=true
X-CosmicApplet=true
EOF
/usr/bin/python3 - "$panel_config" "$app_id" <<'PY'
from pathlib import Path
import sys
from tempfile import NamedTemporaryFile

panel = Path(sys.argv[1])
app_id = sys.argv[2]
original = panel.read_text()
if f'"{app_id}"' not in original:
    status_area = '    "com.system76.CosmicAppletStatusArea",'
    if original.count(status_area) != 1:
        sys.exit("Could not locate the Status Area in the COSMIC top panel.")
    updated = original.replace(status_area, f'    "{app_id}",\n{status_area}')
    with NamedTemporaryFile(mode="w", dir=panel.parent, delete=False) as temp:
        temp.write(updated)
    Path(temp.name).replace(panel)
PY
