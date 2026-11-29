#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Ilya’s Thermal Suite"
EXEC_NAME="IlyasThermalSuite"
DEST_APP="/Applications/${APP_NAME}.app"
BUILD_OUT="$ROOT/.build/app-bundle"

echo "[1/5] Building Universal Binary (ARM64 + x86_64) release (Swift 6 + C/IOKit)..."
cd "$ROOT"
swift build -c release --arch arm64 --arch x86_64 -Xcc -O3

BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${EXEC_NAME}"
echo "Binary: $BIN_PATH ($(du -h "$BIN_PATH" | cut -f1))"

echo "[2/5] Running live hardware telemetry self-test..."
"$BIN_PATH" --self-test

echo "[3/5] Generating native macOS AppIcon.icns..."
rm -rf "$BUILD_OUT"
mkdir -p "$BUILD_OUT/icon.iconset"
swift "$ROOT/tools/IconGen.swift" "$BUILD_OUT/icon_1024.png"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$BUILD_OUT/icon_1024.png" --out "$BUILD_OUT/icon.iconset/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z $sz2 $sz2 "$BUILD_OUT/icon_1024.png" --out "$BUILD_OUT/icon.iconset/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$BUILD_OUT/icon.iconset" -o "$BUILD_OUT/AppIcon.icns"

echo "[4/5] Assembling .app bundle..."
APP_STAGE="$BUILD_OUT/${APP_NAME}.app"
mkdir -p "$APP_STAGE/Contents/MacOS" "$APP_STAGE/Contents/Resources"
cp "$BIN_PATH" "$APP_STAGE/Contents/MacOS/${EXEC_NAME}"
strip -x "$APP_STAGE/Contents/MacOS/${EXEC_NAME}"
cp "$BUILD_OUT/AppIcon.icns" "$APP_STAGE/Contents/Resources/AppIcon.icns"

cat > "$APP_STAGE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>IlyasThermalSuite</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.ilyasthermalsuite</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Ilya’s Thermal Suite</string>
    <key>CFBundleDisplayName</key>
    <string>Ilya’s Thermal Suite</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.2.0</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "[5/5] Installing to ${DEST_APP} & signing..."
rm -rf "$DEST_APP"
cp -R "$APP_STAGE" "$DEST_APP"
codesign --force --deep --sign - "$DEST_APP"

echo "Done! Installed at: $DEST_APP ($(du -sh "$DEST_APP" | cut -f1))"
