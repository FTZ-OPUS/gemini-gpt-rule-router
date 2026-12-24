#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="GPT分流助手"
BIN_NAME="GPTRouterHelper"
APP_DIR="$ROOT/dist/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "=== 1. Building Swift binary (arm64-apple-macos13.0) ==="
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

swiftc \
  -O \
  -target arm64-apple-macos13.0 \
  -framework SwiftUI \
  -framework AppKit \
  -framework Foundation \
  "$ROOT/src/Models.swift" \
  "$ROOT/src/NodeClassifier.swift" \
  "$ROOT/src/MihomoClient.swift" \
  "$ROOT/src/VergeConfigManager.swift" \
  "$ROOT/src/RouterViewModel.swift" \
  "$ROOT/src/ContentView.swift" \
  "$ROOT/src/AppMain.swift" \
  -o "$MACOS_DIR/$BIN_NAME"

echo "=== 2. Bundling Resources & Info.plist ==="
cp "$ROOT/resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
cp "$ROOT/resources/bundled_rules.json" "$RES_DIR/bundled_rules.json"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>GPT分流助手</string>
    <key>CFBundleExecutable</key>
    <string>GPTRouterHelper</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.gpt-router.helper</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>GPT分流助手</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.1</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

echo "=== 3. Ad-hoc codesigning ==="
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "=== Build succeeded: $APP_DIR ==="
ls -lh "$MACOS_DIR/$BIN_NAME" "$RES_DIR/AppIcon.icns" "$RES_DIR/bundled_rules.json"
