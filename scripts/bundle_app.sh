#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Skydive.app"
HELPER_BUNDLE="$APP_BUNDLE/Contents/SharedSupport/SkydiveHelper.app"

SIGN_IDENTITY="${SKYDIVE_SIGN_IDENTITY:-auto}"
INSTALL_TO_USER_APPS="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign)
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --install)
      INSTALL_TO_USER_APPS="true"
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--sign <identity>] [--install]" >&2
      exit 1
      ;;
  esac
done

echo "==> Building Skydive and SkydiveHelper (release)..."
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

echo "==> Rendering procedural 6-petal cloud Blossom app icon..."
ICON_WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$ICON_WORK_DIR"' EXIT
swift "$ROOT_DIR/scripts/generate_app_icon.swift" "$ICON_WORK_DIR/SkydiveAppIcon.icns"
cp "$ICON_WORK_DIR/SkydiveAppIcon.icns" "$APP_BUNDLE/Contents/Resources/SkydiveAppIcon.icns"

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
    <key>CFBundleIconFile</key>
    <string>SkydiveAppIcon</string>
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
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Skydive uses your microphone so you can control your Mac with your voice.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Skydive observes your screen to help guide and automate tasks on your Mac.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Skydive uses on-device speech recognition as an offline fallback when local voice transcription is unavailable.</string>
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

plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null
plutil -lint "$HELPER_BUNDLE/Contents/Info.plist" >/dev/null

# Auto-discover a persistent signing identity so TCC permissions survive rebuilds.
if [[ "$SIGN_IDENTITY" == "auto" ]]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if echo "$IDENTITIES" | grep -Fq '"Skydive Local Signing"'; then
    SIGN_IDENTITY="Skydive Local Signing"
  elif DEV_ID="$(echo "$IDENTITIES" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)" && [[ -n "$DEV_ID" ]]; then
    SIGN_IDENTITY="$DEV_ID"
  elif APPLE_DEV="$(echo "$IDENTITIES" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1)" && [[ -n "$APPLE_DEV" ]]; then
    SIGN_IDENTITY="$APPLE_DEV"
  elif LOCAL_CERT="$(echo "$IDENTITIES" | sed -n 's/.*"\([^"]*Local Signing[^"]*\)".*/\1/p' | head -n 1)" && [[ -n "$LOCAL_CERT" ]]; then
    SIGN_IDENTITY="$LOCAL_CERT"
  else
    SIGN_IDENTITY="-"
  fi
fi

sign_target() {
  local target="$1"
  local entitlements="$2"
  local bundle_id="$3"

  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --entitlements "$entitlements" "$target"
  else
    # Explicit certificate-anchored Designated Requirement (no cdhash) so macOS TCC
    # permissions (Screen Recording, Accessibility, Microphone) persist across rebuilds.
    # Escape backslashes and double quotes in SIGN_IDENTITY for the requirement expression.
    local escaped_identity="${SIGN_IDENTITY//\\/\\\\}"
    escaped_identity="${escaped_identity//\"/\\\"}"
    local req="designated => identifier \"$bundle_id\" and certificate leaf[subject.CN] = \"$escaped_identity\""
    # Note: --timestamp=none is intentional for local/offline developer signing certs.
    codesign --force --options runtime --timestamp=none \
      --entitlements "$entitlements" \
      --requirements "=$req" \
      --sign "$SIGN_IDENTITY" "$target" 2>/dev/null \
    || codesign --force --timestamp=none \
      --entitlements "$entitlements" \
      --requirements "=$req" \
      --sign "$SIGN_IDENTITY" "$target"
  fi
}

echo "==> Codesigning with identity: $SIGN_IDENTITY"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "    ⚠️  Ad-hoc signing in use! Run ./scripts/setup_local_signing_cert.sh once"
  echo "       so macOS TCC permissions survive rebuilds without re-approval."
fi

sign_target "$HELPER_BUNDLE" "$ROOT_DIR/Entitlements/SkydiveHelper.entitlements" "com.skydive.clone.helper"
sign_target "$APP_BUNDLE" "$ROOT_DIR/Entitlements/Skydive.entitlements" "com.skydive.clone"

codesign --verify --deep --strict --verbose=1 "$APP_BUNDLE"
echo "==> Designated Requirement:"
codesign -dr - "$APP_BUNDLE" 2>&1 || true

echo "==> Bundled successfully at: $APP_BUNDLE"

if [[ "$INSTALL_TO_USER_APPS" == "true" ]]; then
  DEST="$HOME/Applications/Skydive.app"
  mkdir -p "$HOME/Applications"
  STAGING="$HOME/Applications/.Skydive.staging.app"
  rm -rf "$STAGING"
  ditto "$APP_BUNDLE" "$STAGING"
  rm -rf "$DEST"
  mv "$STAGING" "$DEST"
  codesign --verify --deep --strict --verbose=1 "$DEST"
  echo "==> Installed atomically to: $DEST"
fi
