#!/bin/bash
# Makes the app icon from Resources/Kea.icon (its layers) and the drawings in scripts/render-icon.swift:
#   Resources/Assets.car  the icon with a light, a dark and a clear look
#   Resources/Kea.icns    a small one for tools that only know the old kind
#   docs/icon.png         for the README
# Needs Xcode 26 or later. The results are in the repo, so building Kea does not need this.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ICON=Resources/Kea.icon
ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"

cp scripts/render-icon.swift "$WORK/main.swift"
swiftc -O -o "$WORK/render" Sources/Kea/UI/KeaMark.swift "$WORK/main.swift"
mkdir -p "$ICON/Assets" "$WORK/out"
"$WORK/render" parts "$ICON/Assets"
xcrun actool "$ICON" --compile "$WORK/out" --app-icon Kea --output-partial-info-plist "$WORK/part.plist" \
  --platform macosx --minimum-deployment-target 26.0 --errors --warnings --output-format human-readable-text >/dev/null
cp "$WORK/out/Assets.car" "$WORK/out/Kea.icns" Resources/
"$ICTOOL" "$ICON" --export-image --output-file "$WORK/dark.png" --platform macOS --rendition Dark --width 512 --height 512 --scale 2 >/dev/null
"$WORK/render" framed "$WORK/dark.png" docs/icon.png
echo "Made Resources/Assets.car, Resources/Kea.icns and docs/icon.png"
