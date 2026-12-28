#!/bin/bash
set -euo pipefail

source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
build_dir=$(mktemp -d)
trap 'rm -rf -- "$build_dir"' EXIT

wayland-scanner client-header "$source_dir/xdg-shell.xml" "$build_dir/xdg-shell-client.h"
wayland-scanner private-code "$source_dir/xdg-shell.xml" "$build_dir/xdg-shell-protocol.c"
cc -std=c11 -O2 -Wall -Wextra -Werror -I"$build_dir" \
    "$source_dir/panel-client.c" "$build_dir/xdg-shell-protocol.c" \
    -lwayland-client -o "$1"
