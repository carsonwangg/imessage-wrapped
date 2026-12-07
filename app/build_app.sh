#!/bin/bash
# Build "iMessage Wrapped.app" with only Apple's Command Line Tools (no Xcode needed).
#
#   app/build_app.sh               release build, Apple Silicon + Intel (universal)
#   app/build_app.sh --arm64       release build, Apple Silicon only (smaller)
#   app/build_app.sh --dev         development build: reads WRAPPED_DB / WRAPPED_CONTACTS /
#                                  WRAPPED_NOW / WRAPPED_TZ and may read the fake fixtures
#
# Output: app/build/iMessage Wrapped.app, signed ad hoc with the hardened runtime. Two processes,
# two sandboxes:
#   Contents/MacOS/iMessageWrapped        the window   (app.entitlements: no Messages access)
#   Contents/XPCServices/...reader.xpc    the reader   (reader.entitlements: no network)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
OUT="$HERE/build"
APP="$OUT/iMessage Wrapped.app"
ARCHS=(arm64 x86_64)
DEV=0
for a in "$@"; do
  case "$a" in
    --dev) DEV=1 ;;
    --arm64) ARCHS=(arm64) ;;
    *) echo "Unknown option: $a" >&2; exit 64 ;;
  esac
done

/usr/bin/python3 -I "$ROOT/web/build.py" >/dev/null          # web/src -> template.html (CSP-locked)

rm -rf "$APP"
XPC="$APP/Contents/XPCServices/app.wrapped.imessage.reader.xpc"
UNI="$APP/Contents/Helpers/Uninstall iMessage Wrapped.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$XPC/Contents/MacOS" "$UNI/Contents/MacOS" "$OUT/obj"

FLAGS=(-swift-version 5 -Osize -wmo -gnone -Xlinker -dead_strip -Xlinker -x -Xlinker -S)
ENT="$HERE/Resources/app.entitlements"
RENT="$HERE/Resources/reader.entitlements"
if [ "$DEV" = 1 ]; then
  FLAGS+=(-D DEBUG)
  # Development only: the reader may also read the fake fixtures.
  RENT="$OUT/obj/reader-dev.entitlements"
  /usr/bin/python3 -I - "$HERE/Resources/reader.entitlements" "$RENT" "$ROOT/fixtures/fake/" <<'PY'
import plistlib, sys
src, dst, fx = sys.argv[1:]
d = plistlib.load(open(src, "rb"))
d["com.apple.security.temporary-exception.files.absolute-path.read-only"] = [fx]
plistlib.dump(d, open(dst, "wb"))
PY
fi

BINS=(); RBINS=(); UBINS=()
for arch in "${ARCHS[@]}"; do
  swiftc "${FLAGS[@]}" -target "$arch-apple-macos13" -module-name iMessageWrapped \
    "$HERE"/Sources/App/*.swift "$HERE"/Sources/Shared/*.swift -o "$OUT/obj/app-$arch"
  swiftc "${FLAGS[@]}" -lsqlite3 -target "$arch-apple-macos13" -module-name WrappedReader \
    "$HERE"/Sources/Reader/*.swift "$HERE"/Sources/Shared/*.swift "$HERE"/Sources/Extractor/*.swift -o "$OUT/obj/reader-$arch"
  swiftc "${FLAGS[@]}" -target "$arch-apple-macos13" -module-name Uninstaller \
    "$HERE"/Sources/Uninstaller/*.swift -o "$OUT/obj/uninstall-$arch"
  BINS+=("$OUT/obj/app-$arch"); RBINS+=("$OUT/obj/reader-$arch"); UBINS+=("$OUT/obj/uninstall-$arch")
done
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/iMessageWrapped"
lipo -create "${RBINS[@]}" -output "$XPC/Contents/MacOS/WrappedReader"
lipo -create "${UBINS[@]}" -output "$UNI/Contents/MacOS/Uninstall"
cp "$HERE/Resources/Reader-Info.plist" "$XPC/Contents/Info.plist"
cp "$HERE/Resources/Uninstall-Info.plist" "$UNI/Contents/Info.plist"

cp "$HERE/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/template.html" "$APP/Contents/Resources/template.html"
[ -f "$HERE/Resources/AppIcon.icns" ] && cp "$HERE/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Sign inside-out: the helpers first, then the app around them.
codesign --force --sign - --options runtime --timestamp=none --entitlements "$RENT" "$XPC"
codesign --force --sign - --options runtime --timestamp=none "$UNI"     # not sandboxed; takes no input
codesign --force --sign - --options runtime --timestamp=none --entitlements "$ENT" "$APP"
codesign --verify --strict "$APP"

echo "Built: $APP"
echo "Size:  $(du -sk "$APP" | cut -f1) KB on disk ($(lipo -archs "$APP/Contents/MacOS/iMessageWrapped"))"
