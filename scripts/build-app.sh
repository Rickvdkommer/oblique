#!/bin/bash
# Builds Oblique.app into ./build and signs it with the Apple Development identity.
# Usage: scripts/build-app.sh [--open]
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Oblique
BIN="$(swift build -c release --show-bin-path)"
APP="build/Oblique.app"

if [[ "${1:-}" == "--open" ]]; then
  pkill -x Oblique 2>/dev/null && sleep 0.5 || true
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Oblique" "$APP/Contents/MacOS/Oblique"
cp resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f resources/AppIcon.icns ]]; then
  cp resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
if [[ -z "$IDENTITY" ]]; then
  echo "No Apple Development signing identity found" >&2
  exit 1
fi
codesign --force --timestamp=none --sign "$IDENTITY" "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--open" ]]; then
  open "$APP"
fi
