#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" -module-cache-path "$PWD/build/module-cache" -lsqlite3 \
  Sources/{Account,Storage,Model}.swift Tests/Checks.swift -o "$scratch/check"
"$scratch/check"
