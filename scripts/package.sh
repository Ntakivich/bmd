#!/bin/sh
# Packages bmd.app for handing out directly (outside the App Store): a disk image to drag the
# app from, a zip, and their SHA-256 for the download page.
#
# Not notarised (that needs a paid Apple Developer account), so on first launch macOS refuses
# to open it; docs/INSTALL.md says what the person installing it has to do. Create a signing
# identity first (scripts/make-signing-identity.sh), or every update will ask for Full Disk
# Access again.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${BMD_OUT:-$ROOT/build}"
"$ROOT/scripts/build-app.sh" "$@"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OUT/bmd.app/Contents/Info.plist")"
STAGE="$(mktemp -d)"
ditto "$OUT/bmd.app" "$STAGE/bmd.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/docs/INSTALL.md" "$STAGE/Read me first.txt"
cp "$ROOT/LICENSE" "$STAGE/License.txt"
hdiutil create -quiet -ov -volname "bmd $VERSION" -srcfolder "$STAGE" -format UDZO "$OUT/bmd-$VERSION.dmg"
ditto -c -k --keepParent "$OUT/bmd.app" "$OUT/bmd-$VERSION.zip"
( cd "$OUT" && shasum -a 256 "bmd-$VERSION.dmg" "bmd-$VERSION.zip" > "bmd-$VERSION.sha256" )
echo "packaged $OUT/bmd-$VERSION.dmg"
cat "$OUT/bmd-$VERSION.sha256"
