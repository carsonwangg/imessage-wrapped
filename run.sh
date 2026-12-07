#!/bin/bash
# iMessage Wrapped: build the Mac app and open it. Everything happens on this Mac.
#
#   ./run.sh                 build (Apple Silicon + Intel) and open the app
#   ./run.sh --arm64         smaller build for Apple Silicon only
#   ./run.sh --install       also copy it to /Applications (or ~/Applications)
#
# Needs only Apple's Command Line Tools (xcode-select --install), not Xcode.
# To remove the app later: open it and choose iMessage Wrapped > Uninstall iMessage Wrapped…
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD_ARGS=()
INSTALL=0
for a in "$@"; do
  case "$a" in
    --arm64) BUILD_ARGS+=(--arm64) ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $a" >&2; exit 64 ;;
  esac
done

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Apple's Command Line Tools aren't installed. Run: xcode-select --install" >&2
  exit 1
fi

bash "$HERE/app/build_app.sh" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} 2>&1 | grep -E '^(Built|Size):'
APP="$HERE/app/build/iMessage Wrapped.app"

if [ "$INSTALL" = 1 ]; then
  DEST=/Applications
  [ -w "$DEST" ] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  rm -rf "$DEST/iMessage Wrapped.app"
  ditto "$APP" "$DEST/iMessage Wrapped.app"
  APP="$DEST/iMessage Wrapped.app"
  echo "Installed: $APP"
fi

open "$APP"
echo
echo "The app asks for Full Disk Access the first time; it shows you the three steps."
