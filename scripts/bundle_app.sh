#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Skydive.app"
HELPER_BUNDLE="$APP_BUNDLE/Contents/SharedSupport/SkydiveHelper.app"

echo "Building Skydive and SkydiveHelper (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" \
         "$APP_BUNDLE/Contents/Resources" \
         "$APP_BUNDLE/Contents/Library/LaunchAgents" \
         "$HELPER_BUNDLE/Contents/MacOS"

cp "$BIN_DIR/Skydive" "$APP_BUNDLE/Contents/MacOS/Skydive"
cp "$BIN_DIR/SkydiveHelper" "$HELPER_BUNDLE/Contents/MacOS/SkydiveHelper"

# Copy SwiftPM resource bundle if generated
if [ -d "$BIN_DIR/Skydive_Skydive.bundle" ]; then
    cp -R "$BIN_DIR/Skydive_Skydive.bundle" "$APP_BUNDLE/Contents/Resources/"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Skydive</string>
    <key>CFBundleExecutable</key>
    <string>Skydive</string>
    <key>CFBundleIdentifier</key>
    <string>com.skydive.clone</string>
    <key>CFBundleName</key>
    <string>Skydive</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Skydive uses your microphone so you can control your Mac with your voice.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Skydive observes your screen to help guide and automate tasks on your Mac.</string>
</dict>
</plist>
PLIST

cat > "$HELPER_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>SkydiveHelper</string>
    <key>CFBundleIdentifier</key>
    <string>com.skydive.clone.helper</string>
    <key>CFBundleName</key>
    <string>SkydiveHelper</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSBackgroundOnly</key>
    <true/>
</dict>
</plist>
PLIST

cat > "$APP_BUNDLE/Contents/Library/LaunchAgents/SkydiveHelper.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>BundleProgram</key>
    <string>Contents/SharedSupport/SkydiveHelper.app/Contents/MacOS/SkydiveHelper</string>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>Label</key>
    <string>com.skydive.clone.agent</string>
    <key>MachServices</key>
    <dict>
        <key>com.skydive.clone.agent</key>
        <true/>
    </dict>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --sign - --entitlements "$ROOT_DIR/Entitlements/SkydiveHelper.entitlements" "$HELPER_BUNDLE"
codesign --force --sign - --entitlements "$ROOT_DIR/Entitlements/Skydive.entitlements" "$APP_BUNDLE"

echo "Bundled successfully at: $APP_BUNDLE"
