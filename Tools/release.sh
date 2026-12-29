#!/bin/bash
# Signs, notarizes and zips the app built by Tools/build.sh. Nothing is uploaded to GitHub.
#
#   Tools/release.sh              → Build/release/Nams-Adventures-macOS.zip
#   Tools/release.sh --sign-only  → stop after signing, to test the app under the hardened runtime
#
# The version comes from bundleVersion in ProjectSettings/ProjectSettings.asset.
# Needs a "Developer ID Application" certificate (override with SIGN_ID) and a notarytool
# keychain profile (default "notary", override with NOTARY_PROFILE), created once with:
#   xcrun notarytool store-credentials notary --apple-id <apple id> --team-id <team id>
set -euo pipefail
cd "$(dirname "$0")/.."
die() { echo "error: $*" >&2; exit 1; }

SRC="Build/Nam's Adventures.app"
OUT="Build/release"
APP="$OUT/Nam's Adventures.app"
ZIP="$OUT/Nams-Adventures-macOS.zip"
ENTITLEMENTS="Tools/NamsAdventures.entitlements"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ && !id { id = $2 } END { print id }')}"
VERSION="$(awk '/^  bundleVersion:/ { print $2 }' ProjectSettings/ProjectSettings.asset)"
[[ -d "$SRC" ]] || die "$SRC not found. Run Tools/build.sh first."
[[ -n "$SIGN_ID" ]] || die "no Developer ID Application certificate found"
[[ -n "$VERSION" ]] || die "couldn't read bundleVersion"

# Work on a copy, so the Unity build stays as it is.
rm -rf "$APP" "$ZIP"
mkdir -p "$OUT"
ditto "$SRC" "$APP"
xattr -cr "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"

echo "Signing Nam's Adventures $VERSION"
sign() { codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$@"; }
# Inside out: libraries, then plug-in bundles, then the app itself.
find "$APP/Contents" -type f -name '*.dylib' -print0 | while IFS= read -r -d '' f; do sign "$f"; done
find "$APP/Contents/PlugIns" -type d -name '*.bundle' -print0 | while IFS= read -r -d '' f; do sign "$f"; done
sign --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
[[ "${1:-}" != "--sign-only" ]] || exit 0

echo "Notarizing"
UPLOAD="$OUT/notarize.zip"
ditto -c -k --keepParent "$APP" "$UPLOAD"
RESULT="$(xcrun notarytool submit "$UPLOAD" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
rm -f "$UPLOAD"
echo "$RESULT"
if ! grep -q 'status: Accepted' <<<"$RESULT"; then
  ID="$(awk '/^ *id:/ && !id { id = $2 } END { print id }' <<<"$RESULT")"
  [[ -z "$ID" ]] || xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
  die "notarization failed"
fi
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"

ditto -c -k --keepParent "$APP" "$ZIP"   # zipped after stapling, so the ticket ships with the app
shasum -a 256 "$ZIP"
