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
# Passwords from Apple Passwords (and other password managers), passkeys included: the Mac hands them to Kea only
# when Kea.app holds its password extension, and Apple runs that only with its AutoFill permission. The permission
# comes as two provisioning profiles from the Apple developer account that owns the signing certificate:
#   1. Identifiers: register app.kea.desktop and app.kea.desktop.passwords, each with "AutoFill Credential Provider".
#   2. Profiles: make a "Developer ID" profile for each, with the Developer ID Application certificate.
#   3. Save them as Resources/Profiles/Kea.provisionprofile and Resources/Profiles/KeaPasswords.provisionprofile.
# With both files there the extension is built in. Without them Kea is built as before, without it.
#   KEA_PROFILES=/folder        look for the two files somewhere else
#   KEA_PASSWORDS_EXT=bare      build the extension in without the permission (it won't run; for checking the build)
# Release stamps (set by the release workflow):
#   KEA_VERSION=0.2.0  KEA_BUILD=42  KEA_UPDATES=on   (updates stay off in builds made on a Mac)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"

PROFILES="${KEA_PROFILES:-Resources/Profiles}"
EXT_MODE=off
if [ -f "$PROFILES/Kea.provisionprofile" ] && [ -f "$PROFILES/KeaPasswords.provisionprofile" ]; then EXT_MODE=on; fi
if [ "${KEA_PASSWORDS_EXT:-}" = "bare" ]; then EXT_MODE=bare; fi

swift build -c "$CONFIG" --product Kea
swift build -c "$CONFIG" --product kea-cli
if [ "$EXT_MODE" != off ]; then swift build -c "$CONFIG" --product KeaPasswords; fi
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
if [ "$EXT_MODE" != off ]; then
  EXT="$APP/Contents/PlugIns/KeaPasswords.appex"
  mkdir -p "$EXT/Contents/MacOS"
  cp "$BIN/KeaPasswords" "$EXT/Contents/MacOS/KeaPasswords"
  cp Resources/KeaPasswords-Info.plist "$EXT/Contents/Info.plist"
  # An extension carries its app's version.
  for key in CFBundleShortVersionString CFBundleVersion; do
    /usr/libexec/PlistBuddy -c "Set :$key $(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST")" "$EXT/Contents/Info.plist"
  done
fi
# Bundled plugins, if any: each in its own folder.
if [ -d Plugins ]; then find Plugins -mindepth 1 -maxdepth 1 -type d -exec cp -R {} "$APP/Contents/Resources/Plugins/" \; ; fi
# The icon. Made by scripts/make-icon.sh.
cp Resources/Assets.car Resources/Kea.icns "$APP/Contents/Resources/"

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
# with_grants <profile> <entitlements> <bundle id> <out>: the entitlements, plus the app id, team and AutoFill
# permission the profile grants. Stops when the profile is for another app or lacks the permission.
with_grants() {
  local profile="$1" base="$2" id="$3" out="$4" decoded value
  decoded="$(mktemp)"
  security cms -D -i "$profile" > "$decoded" 2>/dev/null || { echo "error: $profile is not a provisioning profile." >&2; exit 1; }
  cp "$base" "$out"
  value="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "$decoded" 2>/dev/null || true)"
  case "$value" in
    *."$id") ;;
    *) echo "error: $profile is for \"$value\", not for $id." >&2; exit 1 ;;
  esac
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $value" "$out"
  value="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.team-identifier" "$decoded" 2>/dev/null || true)"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $value" "$out"
  value="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.authentication-services.autofill-credential-provider" "$decoded" 2>/dev/null || true)"
  if [ "$value" != "true" ]; then
    echo "error: $profile does not grant AutoFill Credential Provider. Turn it on for $id in the developer account and make the profile again." >&2
    exit 1
  fi
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.authentication-services.autofill-credential-provider bool true" "$out"
  rm -f "$decoded"
}

APP_RIGHTS=Resources/Kea.entitlements
EXT_RIGHTS=Resources/KeaPasswords.entitlements
if [ "$EXT_MODE" = on ]; then
  if [ "$SIGN" = "-" ]; then echo "error: the provisioning profiles need the Developer ID Application certificate they were made for." >&2; exit 1; fi
  APP_RIGHTS="$STAGE/Kea.entitlements"
  EXT_RIGHTS="$STAGE/KeaPasswords.entitlements"
  with_grants "$PROFILES/Kea.provisionprofile" Resources/Kea.entitlements app.kea.desktop "$APP_RIGHTS"
  with_grants "$PROFILES/KeaPasswords.provisionprofile" Resources/KeaPasswords.entitlements app.kea.desktop.passwords "$EXT_RIGHTS"
  cp "$PROFILES/Kea.provisionprofile" "$APP/Contents/embedded.provisionprofile"
  cp "$PROFILES/KeaPasswords.provisionprofile" "$APP/Contents/PlugIns/KeaPasswords.appex/Contents/embedded.provisionprofile"
fi

# Inside first, then the app that holds it.
codesign "${FLAGS[@]}" --identifier app.kea.desktop.cli "$APP/Contents/Helpers/kea"
if [ "$EXT_MODE" != off ]; then codesign "${FLAGS[@]}" --entitlements "$EXT_RIGHTS" "$APP/Contents/PlugIns/KeaPasswords.appex"; fi
codesign "${FLAGS[@]}" --entitlements "$APP_RIGHTS" "$APP"
codesign --verify --deep --strict "$APP"
if [ "$SIGN" = "-" ]; then
  echo "Signed for this Mac only."
else
  echo "Signed by $SIGN"
fi
case "$EXT_MODE" in
  on) echo "With the password extension: Apple Passwords can hand its passwords and passkeys to this Kea." ;;
  bare) echo "With the password extension, without Apple's AutoFill permission: it is there but will not run." ;;
esac
mkdir -p "$(dirname "$OUT")"
rm -rf "$OUT"
ditto "$APP" "$OUT"
echo "Built $OUT"
