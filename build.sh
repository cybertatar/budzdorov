#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="BudZdorov"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"
DMG_PATH="$ROOT_DIR/$APP_NAME.dmg"
BUILD_TMP="$ROOT_DIR/.build_tmp"

rm -rf "$APP_BUNDLE" "$BUILD_TMP" "$DMG_PATH"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$BUILD_TMP" "$ROOT_DIR/assets"

echo "Generating macOS icons..."
swift "$ROOT_DIR/scripts/make_icons.swift" \
  "$ROOT_DIR/Resources/icon_source.png" \
  "$RESOURCES_DIR/AppIcon.icns" \
  "$RESOURCES_DIR/MenuBarIcon.png" \
  "$ROOT_DIR/assets/logo.png"

echo "Compiling $APP_NAME..."
swiftc \
  -O \
  -framework AppKit \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework SoundAnalysis \
  -framework UniformTypeIdentifiers \
  "$ROOT_DIR/Sources/main.swift" \
  -o "$MACOS_DIR/$APP_NAME"

cp "$ROOT_DIR/Resources/bud_zdorov.mp3" "$RESOURCES_DIR/bud_zdorov.mp3"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleExecutable</key>
    <string>BudZdorov</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.daniil.budzdorov</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Будь здоров</string>
    <key>CFBundleDisplayName</key>
    <string>Будь здоров</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Приложению нужен доступ к микрофону, чтобы распознавать чих локально на устройстве и запускать звук «Будь здоров».</string>
</dict>
</plist>
PLIST

echo "Signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Building $DMG_PATH..."
DMG_STAGE="$BUILD_TMP/dmg_stage"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"

TMPDIR=/tmp hdiutil create \
  -volname "Будь здоров" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

rm -rf "$BUILD_TMP"

echo "Done:"
echo "  App: $APP_BUNDLE"
echo "  DMG: $DMG_PATH"
