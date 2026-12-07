#!/bin/bash
# Packs app/build/iMessage Wrapped.app into dist/iMessage-Wrapped.dmg: the window where you
# drag the app onto Applications. Run ./app/build_app.sh first. Finder lays out the window,
# so macOS may ask once to let Terminal control Finder.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="app/build/iMessage Wrapped.app"
VOL="iMessage Wrapped"
OUT="dist/iMessage-Wrapped.dmg"
[ -d "$APP" ] || { echo "Build the app first: ./app/build_app.sh"; exit 1; }
[ -e "/Volumes/$VOL" ] && { echo "Eject the mounted \"$VOL\" disk first."; exit 1; }

WORK="$(mktemp -d)"
trap 'hdiutil detach -quiet "/Volumes/$VOL" 2>/dev/null || true; rm -rf "$WORK"' EXIT

mkdir -p "$WORK/stage/.background"
ditto --norsrc --noextattr "$APP" "$WORK/stage/iMessage Wrapped.app"
ln -s /Applications "$WORK/stage/Applications"
cp app/Resources/dmg-background.tiff "$WORK/stage/.background/bg.tiff"   # made from app/tools/dmg-background.html

hdiutil create -quiet -srcfolder "$WORK/stage" -volname "$VOL" -fs HFS+ -format UDRW -size 12m "$WORK/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$WORK/rw.dmg"

osascript <<EOF
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:bg.tiff"
    set position of item "iMessage Wrapped.app" of container window to {160, 210}
    set position of item "Applications" of container window to {480, 210}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF

sync
hdiutil detach -quiet "/Volumes/$VOL"
mkdir -p dist
rm -f "$OUT"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT"
hdiutil verify -quiet "$OUT"
echo "Built: $OUT ($(du -h "$OUT" | cut -f1))"
