#!/bin/sh
# Builds build/bmd.app from the Swift packages, without Xcode.
#   scripts/build-app.sh            release build, sandboxed, ad-hoc signed
#   scripts/build-app.sh --no-sandbox   same, but without the App Sandbox (for local debugging)
#   BMD_OUT=/some/folder                build there instead of build/ (leaves the app in use alone)
#
# Signed with the identity from scripts/make-signing-identity.sh when there is one, so that
# permissions given to bmd (Full Disk Access) survive updates; ad hoc otherwise.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${BMD_OUT:-$ROOT/build}/bmd.app"
IDENTITY="${BMD_SIGNING:-$HOME/.config/bmd-signing}"
SANDBOX=1
case "${1:-}" in
  "") ;;
  --no-sandbox) SANDBOX=0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

cd "$ROOT/App"
LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT
# A failed build must not go on to package the previous binary.
if ! swift build -c release > "$LOG" 2>&1; then
  grep -E "error" "$LOG" >&2 || cat "$LOG" >&2
  rm -f "$LOG"
  echo "build failed" >&2
  exit 1
fi
grep -E "warning: unre|Build complete" "$LOG" || true
rm -f "$LOG"
# Asked of SwiftPM, not searched for: a search could pick up a stale binary of another build.
BIN="$(swift build -c release --show-bin-path)/bmd"
[ -x "$BIN" ] || { echo "build failed: executable not found" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN" "$APP/Contents/MacOS/bmd"
cp "$ROOT/App/Support/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/App/Resources/Fonts/"*.ttf "$ROOT/App/Resources/Fonts/"*OFL.txt "$APP/Contents/Resources/Fonts/"
cp "$ROOT/Packages/BMDCore/Sources/BMDCore/Resources/"*.json "$ROOT/Packages/BMDCore/Sources/BMDCore/Resources/"*LICENSE.txt "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/bmd-LICENSE.txt"
cp "$ROOT/App/Resources/Credits.html" "$APP/Contents/Resources/"
[ -f "$ROOT/App/Resources/AppIcon.icns" ] && cp "$ROOT/App/Resources/AppIcon.icns" "$APP/Contents/Resources/"

# The hardened runtime keeps other programs from loading their code into bmd and borrowing its
# access (Full Disk Access, the granted disk). It changes nothing about the identity macOS remembers.
set -- --force --options runtime
[ "$SANDBOX" = 1 ] && set -- "$@" --entitlements "$ROOT/App/Support/bmd.entitlements"
if [ -f "$IDENTITY/bmd.keychain-db" ]; then
  # The identity lives in its own keychain, outside the login keychain's search list. codesign
  # only looks in that list, so it gets a home folder of its own whose list holds just this one.
  KEYCHAIN="$IDENTITY/bmd.keychain-db"
  mkdir -p "$IDENTITY/home/Library/Preferences"
  HOME="$IDENTITY/home" security list-keychains -d user -s "$KEYCHAIN"
  HOME="$IDENTITY/home" security unlock-keychain -p "$(cat "$IDENTITY/password")" "$KEYCHAIN"
  HASH="$(HOME="$IDENTITY/home" security find-certificate -c "bmd signing" -Z "$KEYCHAIN" | awk '/SHA-1/{print $3}')"
  HOME="$IDENTITY/home" codesign "$@" --keychain "$KEYCHAIN" --sign "$HASH" "$APP" 2>&1 | grep -v "replacing existing" || true
  SIGNED="lasting identity"
else
  codesign "$@" --sign - "$APP" >/dev/null 2>&1
  SIGNED="ad hoc: macOS forgets permissions with every build, see scripts/make-signing-identity.sh"
fi
codesign --verify --strict "$APP" || { echo "signing failed" >&2; exit 1; }
echo "built $APP (sandbox: $SANDBOX, signed: $SIGNED)"
