#!/bin/bash
# Rebuild app/Resources/AppIcon.icns from make_icon.swift. Only needed when the icon changes;
# the .icns is checked in so normal builds don't redraw it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
swiftc -O "$HERE/make_icon.swift" -o "$SET/../draw"
# Every size up to 512 px. The 1024 px version (512@2x) is left out: it alone would be
# ~95 KB, and macOS scales the 512 up in the rare places that use it.
for n in 16 32 128 256 512; do
  "$SET/../draw" "$n" "$SET/icon_${n}x${n}.png"
  [ "$n" = 512 ] || "$SET/../draw" $((n * 2)) "$SET/icon_${n}x${n}@2x.png"
done
iconutil -c icns "$SET" -o "$HERE/../Resources/AppIcon.icns"
rm -rf "$(dirname "$SET")"
echo "Wrote app/Resources/AppIcon.icns ($(du -k "$HERE/../Resources/AppIcon.icns" | cut -f1) KB)"
