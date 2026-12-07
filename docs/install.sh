#!/bin/bash
# iMessage Wrapped 2026: one-line install.
#
#   curl -fsSL https://texts26.xyz/install | bash
#
# What this does, start to finish:
#   1. Downloads the latest iMessage-Wrapped.dmg from the project's GitHub releases.
#   2. Copies "iMessage Wrapped.app" into /Applications (or ~/Applications if you can't write there).
#   3. Checks the app's code signature, cleans up, and opens the app.
#
# Files that curl downloads aren't marked as "downloaded from the internet", so macOS doesn't
# show the "Apple could not verify" warning. Nothing else on your Mac is changed, and this
# script never asks for your password. Source: https://github.com/carsonwangg/imessage-wrapped
set -euo pipefail

APP_NAME="iMessage Wrapped.app"
APP_ID="app.wrapped.imessage"
DMG_URL="https://github.com/carsonwangg/imessage-wrapped/releases/latest/download/iMessage-Wrapped.dmg"
DEST="${IMW_INSTALL_DIR:-/Applications}"   # IMW_INSTALL_DIR and IMW_NO_OPEN are for testing

msg()  { printf '%s\n' "$*"; }
fail() { printf 'Install failed: %s\n' "$*" >&2; exit 1; }

# Everything runs inside main, called on the last line, so a half-downloaded script does nothing.
main() {
  [ "$(uname -s)" = "Darwin" ] || fail "iMessage Wrapped only runs on a Mac."
  major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$major" -ge 13 ] 2>/dev/null || fail "it needs macOS 13 or later (this Mac has $(sw_vers -productVersion))."

  if [ -z "${IMW_INSTALL_DIR:-}" ] && [ ! -w "$DEST" ]; then
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
  fi

  WORK="$(mktemp -d "${TMPDIR:-/tmp}/imessage-wrapped.XXXXXX")"
  MNT="$WORK/mnt"
  cleanup() {
    hdiutil detach -quiet "$MNT" 2>/dev/null || true
    rm -rf "$WORK"
  }
  trap cleanup EXIT

  msg "Downloading iMessage Wrapped..."
  curl -fL --progress-bar -o "$WORK/app.dmg" "$DMG_URL" || fail "couldn't download it. Check your connection and try again."

  mkdir -p "$MNT"
  hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$WORK/app.dmg" || fail "couldn't open the download."
  [ -d "$MNT/$APP_NAME" ] || fail "the download doesn't contain the app."

  # Make sure it's the real app before installing it.
  codesign --verify --deep --strict "$MNT/$APP_NAME" 2>/dev/null || fail "the app's signature doesn't check out."
  id="$(codesign -dv "$MNT/$APP_NAME" 2>&1 | sed -n 's/^Identifier=//p')"
  [ "$id" = "$APP_ID" ] || fail "unexpected app identifier ($id)."

  # Quit an older copy if it's open, then replace it.
  if [ -z "${IMW_NO_OPEN:-}" ] && pgrep -xq iMessageWrapped; then
    osascript -e "tell application id \"$APP_ID\" to quit" >/dev/null 2>&1 || true
    sleep 1
  fi
  TARGET="$DEST/$APP_NAME"
  if [ -d "$TARGET" ]; then
    rm -rf "$TARGET" || fail "couldn't replace the copy already in $DEST."
  fi

  msg "Installing to $DEST..."
  ditto "$MNT/$APP_NAME" "$TARGET" || fail "couldn't copy the app to $DEST."

  if [ -n "${IMW_NO_OPEN:-}" ]; then
    msg "Installed (not opened)."
    exit 0
  fi

  msg "Opening iMessage Wrapped. It will ask for Full Disk Access and show you which switch to turn on."
  open "$TARGET"
}

main "$@"
