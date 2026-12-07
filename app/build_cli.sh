#!/bin/bash
# Build the Swift extractor's test CLI (app/build/wrapped-cli) with swiftc alone:
# Command Line Tools are enough, no Xcode or SwiftPM needed.
#
#   bash app/build_cli.sh
set -euo pipefail

APP="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$APP/build"
ARCH="$(uname -m)"

swiftc -swift-version 5 -O -target "$ARCH-apple-macos13" -module-name WrappedCLI \
  "$APP"/Sources/Extractor/*.swift "$APP/Sources/ExtractorCLI/main.swift" \
  -lsqlite3 -o "$APP/build/wrapped-cli"

echo "Built $APP/build/wrapped-cli"
