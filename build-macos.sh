#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

app="${1:-dist/SnipLite.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cache="$(mktemp -d)"
trap 'rm -rf "$cache"' EXIT
sdk="$(xcrun --sdk macosx --show-sdk-path)"
for arch in arm64 x86_64; do
    xcrun swiftc -sdk "$sdk" -target "$arch-apple-macos14.0" \
        -module-cache-path "$cache/modules" -O macOS/*.swift -o "$cache/SnipLite-$arch"
done
xcrun lipo -create "$cache/SnipLite-arm64" "$cache/SnipLite-x86_64" -output "$app/Contents/MacOS/SnipLite"
cp macOS/Info.plist "$app/Contents/Info.plist"
/usr/bin/sips -s format icns app.ico --out "$app/Contents/Resources/SnipLite.icns" >/dev/null
codesign --force --sign - "$app"
