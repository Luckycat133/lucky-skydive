#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Skydive.app"
BUNDLE_SCRIPT="$ROOT_DIR/scripts/bundle_app.sh"

FORCE_BUILD="false"
VERSION="0.1.0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build)
      FORCE_BUILD="true"
      shift
      ;;
    --version)
      [[ $# -ge 2 ]] || {
        echo "Error: --version requires a value." >&2
        echo "Usage: $0 [--build] [--version <version>]" >&2
        exit 1
      }
      VERSION="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--build] [--version <version>]" >&2
      exit 1
      ;;
  esac
done

if ! { [[ "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] && [[ "$VERSION" != *".."* ]]; }; then
  echo "Error: invalid version '$VERSION'. Expected [A-Za-z0-9][A-Za-z0-9._+-]* without '..'." >&2
  exit 1
fi

if [[ "$FORCE_BUILD" == "true" || ! -d "$APP_BUNDLE" ]]; then
  echo "==> Building Skydive.app bundle..."
  "$BUNDLE_SCRIPT"
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "Error: app bundle not found at $APP_BUNDLE" >&2
  exit 1
fi

mkdir -p "$DIST_DIR"
STAGE_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

ditto "$APP_BUNDLE" "$STAGE_DIR/Skydive.app"
ln -s /Applications "$STAGE_DIR/Applications"

DMG_PATH="$DIST_DIR/Lucky-Skydive-${VERSION}.dmg"
rm -f "$DMG_PATH"

hdiutil create \
  -volname "Skydive" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "==> Created DMG: $DMG_PATH"
echo "==> SHA-256: $SHA256"
