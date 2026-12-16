#!/bin/sh
# Build Freefall.app and FixtureApp.app into app/build/.
#
#   scripts/bundle.sh                  release build, local signing preference or ad-hoc
#   FREEFALL_CONFIG=debug scripts/bundle.sh debug build (faster, smaller disk use)
#   FREEFALL_SIGN_ID="Developer ID Application: Name (TEAMID)" scripts/bundle.sh
#                                      Developer ID signature with hardened runtime
#                                      and a secure timestamp (ready to notarize)
#
# Notarization is a separate, manual step (xcrun notarytool); this script never
# uploads anything.
set -eu
. "$(dirname "$0")/native.sh"
cd "$(dirname "$0")/.."

CONFIG="${FREEFALL_CONFIG:-release}"
SIGN_ID="${FREEFALL_SIGN_ID:-}"
TIMESTAMP=--timestamp
# A local opt-in must never select a different key after certificate rotation.
# Explicit Developer ID release builds keep their secure timestamp.
if [ -z "$SIGN_ID" ] && local_id=$(git config --local --get freefall.developmentSigningIdentity 2>/dev/null); then
  if ! security find-identity -v -p codesigning |
      awk -v id="$local_id" '$2 == id && /"Apple Development: / { found = 1 } END { exit !found }'; then
    echo "Configured Apple Development identity unavailable. Check Keychain or unset freefall.developmentSigningIdentity." >&2
    exit 1
  fi
  SIGN_ID="$local_id"
  TIMESTAMP=--timestamp=none
  echo "==> local Apple Development signing (no timestamp service)"
fi
OUT="build"

echo "==> swift build -c $CONFIG (FreefallApp, FixtureApp, freefall-client)"
swift build -c "$CONFIG" --product FreefallApp
swift build -c "$CONFIG" --product FixtureApp
swift build -c "$CONFIG" --product freefall-client
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

make_app() {
  name="$1"; exe="$2"; plist="$3"; ents="$4"; icon="${5:-}"
  app="$OUT/$name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$BIN/$exe" "$app/Contents/MacOS/$name"
  if [ "$name" = Freefall ]; then ditto Resources/Notices "$app/Contents/Resources/Notices"; fi
  if [ "$name" = Freefall ] && [ "${FREEFALL_RTC:-0}" = 1 ]; then
    frameworks="$app/Contents/Frameworks"
    mkdir -p "$frameworks"
    for framework in WebRTC CTranscribe; do
      ditto "$BIN/$framework.framework" "$frameworks/$framework.framework"
      if [ -n "$SIGN_ID" ]; then
        codesign --force --options runtime "$TIMESTAMP" --sign "$SIGN_ID" "$frameworks/$framework.framework"
      else
        codesign --force --sign - "$frameworks/$framework.framework"
      fi
    done
    cp .native/M158/WebRTC.xcframework/LICENSE "$app/Contents/Resources/WebRTC-LICENSE"
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$app/Contents/MacOS/$name"
  fi
  cp "$plist" "$app/Contents/Info.plist"
  if [ -n "$icon" ]; then
    cp "$icon" "$app/Contents/Resources/$(basename "$icon")"
  fi
  printf 'APPL????' > "$app/Contents/PkgInfo"
  if [ -n "$SIGN_ID" ]; then
    codesign --force --options runtime "$TIMESTAMP" --entitlements "$ents" --sign "$SIGN_ID" "$app"
  elif [ "$name" = Freefall ] && [ "${FREEFALL_RTC:-0}" = 1 ]; then
    # Local ad-hoc binaries have no shared Team ID with dynamic frameworks.
    codesign --force --entitlements "$ents" --sign - "$app"
  else
    codesign --force --options runtime --entitlements "$ents" --sign - "$app"
  fi
  codesign --verify --strict "$app"
  echo "    built $app ($(codesign -dv "$app" 2>&1 | grep -E '^(Identifier|Signature)' | tr '\n' ' '))"
}

mkdir -p "$OUT"
make_app "Freefall" FreefallApp Resources/Freefall-Info.plist Resources/Freefall.entitlements Resources/AppIcon.icns
make_app "FixtureApp" FixtureApp Resources/FixtureApp-Info.plist Resources/FixtureApp.entitlements
# Headless client next to the apps, same signature.
cp "$BIN/freefall-client" "$OUT/freefall-client"
if [ "${FREEFALL_RTC:-0}" = 1 ]; then
  install_name_tool -add_rpath '@executable_path/Freefall.app/Contents/Frameworks' "$OUT/freefall-client"
fi
if [ -n "$SIGN_ID" ]; then
  codesign --force --options runtime "$TIMESTAMP" --sign "$SIGN_ID" "$OUT/freefall-client"
elif [ "${FREEFALL_RTC:-0}" = 1 ]; then
  codesign --force --sign - "$OUT/freefall-client"
else
  codesign --force --options runtime --sign - "$OUT/freefall-client"
fi

codesign --verify --deep --strict "$OUT/Freefall.app"
"$OUT/freefall-client" --help >/dev/null
plutil -lint "$OUT/Freefall.app/Contents/Info.plist" "$OUT/FixtureApp.app/Contents/Info.plist" >/dev/null
echo "==> done: $OUT/Freefall.app $OUT/FixtureApp.app $OUT/freefall-client"
if [ -z "$SIGN_ID" ]; then
  echo "    ad-hoc signed; set FREEFALL_SIGN_ID to sign with a Developer ID (then notarize with xcrun notarytool)"
fi
