#!/bin/bash
# Builds build/Kea.app. Use: scripts/build-app.sh [debug|release]
# KEA_OUT=/some/where/Kea.app puts it somewhere else (test copies, so a running Kea is left alone).
#
# Signing: a "Developer ID Application" certificate in your keychain is used when there is one, so every build has
# the same signature and the Keychain keeps trusting Kea (no "Kea wants to use your confidential information"
# after each build or update). Without one, the build is signed for this Mac only.
#   KEA_SIGN_ID="Developer ID Application: …"  pick the identity ("-" signs for this Mac only)
#   KEA_KEYCHAIN=/path/to.keychain-db           where that identity lives (the release workflow's own keychain)
#   KEA_TIMESTAMP=1                             ask Apple's time server too (needed to notarize)
# Release stamps (set by the release workflow):
#   KEA_VERSION=0.2.0  KEA_BUILD=42  KEA_UPDATES=on   (updates stay off in builds made on a Mac)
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
PLIST="$APP/Contents/Info.plist"
if [ -n "${KEA_VERSION:-}" ]; then /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $KEA_VERSION" "$PLIST"; fi
if [ -n "${KEA_BUILD:-}" ]; then /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $KEA_BUILD" "$PLIST"; fi
if [ "${KEA_UPDATES:-}" = "on" ]; then /usr/libexec/PlistBuddy -c "Add :KeaUpdates string on" "$PLIST"; fi
# Bundled plugins, if any: each in its own folder.
if [ -d Plugins ]; then find Plugins -mindepth 1 -maxdepth 1 -type d -exec cp -R {} "$APP/Contents/Resources/Plugins/" \; ; fi
if [ -f Resources/Kea.icns ]; then cp Resources/Kea.icns "$APP/Contents/Resources/Kea.icns"; fi

# Signing refuses files that carry Finder data. Some synced folders add it to the app folder.
xattr -cr "$APP" 2>/dev/null || true
xattr -dr com.apple.FinderInfo "$APP" 2>/dev/null || true

if [ -n "${KEA_SIGN_ID:-}" ]; then
  SIGN="$KEA_SIGN_ID"
else
  SIGN="$(security find-identity -v -p codesigning ${KEA_KEYCHAIN:+"$KEA_KEYCHAIN"} 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -n 1)"
  SIGN="${SIGN:--}"
fi
FLAGS=(--force --sign "$SIGN")
if [ "$SIGN" != "-" ]; then
  # The hardened runtime, which notarizing needs.
  FLAGS+=(--options runtime)
  if [ "${KEA_TIMESTAMP:-}" = "1" ]; then FLAGS+=(--timestamp); else FLAGS+=(--timestamp=none); fi
  if [ -n "${KEA_KEYCHAIN:-}" ]; then FLAGS+=(--keychain "$KEA_KEYCHAIN"); fi
fi
# Inside first, then the app that holds it.
codesign "${FLAGS[@]}" --identifier app.kea.desktop.cli "$APP/Contents/Helpers/kea"
codesign "${FLAGS[@]}" --entitlements Resources/Kea.entitlements "$APP"
codesign --verify --deep --strict "$APP"
if [ "$SIGN" = "-" ]; then
  echo "Signed for this Mac only."
else
  echo "Signed by $SIGN"
fi
mkdir -p "$(dirname "$OUT")"
rm -rf "$OUT"
ditto "$APP" "$OUT"
echo "Built $OUT"
