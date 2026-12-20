#!/bin/bash
# Makes Resources/Kea.icns from the logo drawn in Sources/Kea/UI/KeaMark.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/Kea.iconset"
cp scripts/render-icon.swift "$WORK/main.swift"
swiftc -O -o "$WORK/render" Sources/Kea/UI/KeaMark.swift "$WORK/main.swift"
"$WORK/render" "$WORK/Kea.iconset"
iconutil -c icns -o Resources/Kea.icns "$WORK/Kea.iconset"
echo "Made Resources/Kea.icns"
