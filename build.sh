#!/usr/bin/env bash
# Build MicLevel.app.
# Usage: ./build.sh [install|package]
#   install: also copy the app to /Applications and launch it.
#   package: also write build/MicLevel-<version>.zip and its .sha256 file.
# Set UNIVERSAL=1 to build for Apple silicon and Intel. That needs full Xcode, not only the Command Line Tools.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="MicLevel"
APP_DIR="build/${APP_NAME}.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"

BUILD_ARGS=(-c release)
if [[ "${UNIVERSAL:-}" == "1" ]]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi

swift build "${BUILD_ARGS[@]}"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/${APP_NAME}" "$APP_DIR/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"

# If the icon is missing, generate it from scripts/make-icon.swift.
if [[ ! -f Resources/AppIcon.icns ]]; then
    swift scripts/make-icon.swift
fi
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"

# Ad-hoc signature so macOS can attach the microphone permission to the app.
codesign --force --sign - "$APP_DIR"

echo "Built $APP_DIR ($VERSION, $(lipo -archs "$APP_DIR/Contents/MacOS/${APP_NAME}"))"

case "${1:-}" in
    install)
        pkill -x "$APP_NAME" 2>/dev/null || true
        rm -rf "/Applications/${APP_NAME}.app"
        cp -R "$APP_DIR" /Applications/
        open "/Applications/${APP_NAME}.app"
        echo "Installed to /Applications/${APP_NAME}.app"
        ;;
    package)
        ZIP="build/${APP_NAME}-${VERSION}.zip"
        rm -f "$ZIP" "$ZIP.sha256"
        ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP"
        (cd build && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
        echo "Packaged $ZIP"
        cat "$ZIP.sha256"
        ;;
esac
