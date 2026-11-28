#!/bin/sh
# Regenerates App/Resources/AppIcon.icns from the monster sprite. Needs a built app.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
"$ROOT/build/bmd.app/Contents/MacOS/bmd" --icon "$WORK/icon-1024.png" >/dev/null
SET="$WORK/AppIcon.iconset"
mkdir "$SET"
for size in 16 32 128 256 512; do
  sips -z $size $size "$WORK/icon-1024.png" --out "$SET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$WORK/icon-1024.png" --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$ROOT/App/Resources/AppIcon.icns"
cp "$WORK/icon-1024.png" "$ROOT/App/Resources/AppIcon-1024.png"
echo "wrote $ROOT/App/Resources/AppIcon.icns"
