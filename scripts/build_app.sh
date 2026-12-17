#!/bin/bash
# Builds "Watch Tower.app" into ./build.
#   ./scripts/build_app.sh            build only
#   ./scripts/build_app.sh --install  build, copy to /Applications and open it
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift isn't installed. Run: xcode-select --install   (or install Xcode), then try again."
  exit 1
fi

echo "Building Watch Tower (release)…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/Watch Tower.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/WatchTower" "$APP/Contents/MacOS/WatchTower"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature so macOS treats it as one consistent app.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "Note: codesign failed; the app should still run."

echo "Built: $(pwd)/$APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x WatchTower 2>/dev/null || true
  rm -rf "/Applications/Watch Tower.app"
  cp -R "$APP" "/Applications/Watch Tower.app"
  echo "Installed to /Applications/Watch Tower.app"
  open "/Applications/Watch Tower.app"
else
  echo "Run it with:  open \"$APP\"   (or re-run with --install to put it in /Applications)"
fi
