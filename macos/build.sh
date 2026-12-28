#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(pwd)"
build="$root/build"
app="$build/Codex Context Meter.app"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$build/objects" "$app/Contents/MacOS"
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -O -parse-as-library -target "$arch-apple-macos14.0" \
    -sdk "$sdk" -module-cache-path "$build/module-cache" -lsqlite3 \
    Sources/*.swift -o "$build/objects/CodexMeter-$arch" &
  if [[ "$arch" == arm64 ]]; then arm_pid=$!; else intel_pid=$!; fi
done
wait "$arm_pid"
wait "$intel_pid"
xcrun lipo -create "$build/objects/CodexMeter-arm64" "$build/objects/CodexMeter-x86_64" \
  -output "$app/Contents/MacOS/CodexMeter"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign "${CODE_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
xcrun lipo "$app/Contents/MacOS/CodexMeter" -verify_arch arm64 x86_64
if [[ "${1:-}" == "--dmg" ]]; then
  staging="$(mktemp -d "$build/dmg.XXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  ditto "$app" "$staging/Codex Context Meter.app"
  ln -s /Applications "$staging/Applications"
  version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
  hdiutil create -ov -volname 'Codex Context Meter' -srcfolder "$staging" -fs HFS+ -format UDZO \
    "$build/Codex Context Meter $version Universal.dmg"
fi
