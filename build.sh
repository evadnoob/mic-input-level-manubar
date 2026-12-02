#!/usr/bin/env bash
# Build MicLevel.app. Usage: ./build.sh [install]
#   install: also copy the app to /Applications and launch it.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="MicLevel"
APP_DIR="build/${APP_NAME}.app"

swift build -c release

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/${APP_NAME}" "$APP_DIR/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"

# If the icon is missing, generate it from scripts/make-icon.swift.
if [[ ! -f Resources/AppIcon.icns ]]; then
    swift scripts/make-icon.swift
fi
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"

# Ad-hoc signature so macOS can attach the microphone permission to the app.
codesign --force --sign - "$APP_DIR"

echo "Built $APP_DIR"

if [[ "${1:-}" == "install" ]]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP_DIR" /Applications/
    open "/Applications/${APP_NAME}.app"
    echo "Installed to /Applications/${APP_NAME}.app"
fi
