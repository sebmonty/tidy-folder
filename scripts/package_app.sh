#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

swift build -c release

APP_NAME="Tidy Folder"
APP_DIR="$ROOT_DIR/build/0.5.5/${APP_NAME}.app"
EXECUTABLE="$ROOT_DIR/.build/release/TidyFolder"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$EXECUTABLE" "$APP_DIR/Contents/MacOS/TidyFolder"
cp Branding/TidyFolder.icns "$APP_DIR/Contents/Resources/"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>TidyFolder</string>
  <key>CFBundleIdentifier</key>
  <string>local.tidy-folder</string>
  <key>CFBundleIconFile</key>
  <string>TidyFolder.icns</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Tidy Folder</string>
  <key>CFBundleDisplayName</key>
  <string>Tidy Folder</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.5.5</string>
  <key>CFBundleVersion</key>
  <string>11</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Tidy Folder asks Finder to empty your Trash only after you confirm.</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHumanReadableCopyright</key>
  <string>Local personal file utility.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_DIR"
codesign --verify --strict "$APP_DIR"
echo "Built $APP_DIR"
