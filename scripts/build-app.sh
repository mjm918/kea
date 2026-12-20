#!/bin/bash
# Builds build/Kea.app. Use: scripts/build-app.sh [debug|release]
# KEA_OUT=/some/where/Kea.app puts it somewhere else (test copies, so a running Kea is left alone).
# Signs for this Mac only by default. To sign with your own identity: KEA_SIGN_ID="Developer ID Application: …"
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"

swift build -c "$CONFIG" --product Kea
swift build -c "$CONFIG" --product kea-cli
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

# The app is put together and signed outside this folder: the Documents folder keeps adding Finder data
# to new folders here, and signing refuses it. The signed app is then copied into build/.
OUT="${KEA_OUT:-build/Kea.app}"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Kea.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Plugins"
cp "$BIN/Kea" "$APP/Contents/MacOS/Kea"
# The command-line tool is named kea. It lives in Helpers because Kea and kea are the same name on a Mac disk.
cp "$BIN/kea-cli" "$APP/Contents/Helpers/kea"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Bundled plugins, if any: each in its own folder.
if [ -d Plugins ]; then find Plugins -mindepth 1 -maxdepth 1 -type d -exec cp -R {} "$APP/Contents/Resources/Plugins/" \; ; fi
if [ -f Resources/Kea.icns ]; then cp Resources/Kea.icns "$APP/Contents/Resources/Kea.icns"; fi

# Signing refuses files that carry Finder data. Some synced folders add it to the app folder.
xattr -cr "$APP" 2>/dev/null || true
xattr -dr com.apple.FinderInfo "$APP" 2>/dev/null || true

SIGN="${KEA_SIGN_ID:--}"
codesign --force --sign "$SIGN" "$APP/Contents/Helpers/kea"
codesign --force --sign "$SIGN" "$APP"
mkdir -p "$(dirname "$OUT")"
rm -rf "$OUT"
ditto "$APP" "$OUT"
echo "Built $OUT"
