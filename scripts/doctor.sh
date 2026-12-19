#!/usr/bin/env bash
set -euo pipefail

# Lucky Skydive Environment & Model-Combo Doctor
# Read-only diagnostic script for community users and GitHub Issue reports.
# Never reads or prints API keys, tokens, or personal credentials.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${SKYDIVE_APP_PATH:-$HOME/Applications/Skydive.app}"

echo "============================================================"
echo "  Lucky Skydive Environment Doctor (Safe for GitHub Issues)"
echo "============================================================"
echo ""

# 1. OS & Hardware
OS_NAME="$(sw_vers -productName 2>/dev/null || echo Unknown)"
OS_VER="$(sw_vers -productVersion 2>/dev/null || echo Unknown)"
OS_BUILD="$(sw_vers -buildVersion 2>/dev/null || echo Unknown)"
ARCH="$(uname -m 2>/dev/null || echo Unknown)"
RAM_GB="$(sysctl -n hw.memsize 2>/dev/null | awk '{printf "%.0f GB", $1/1024/1024/1024}' || echo Unknown)"

echo "## System"
echo "- macOS: ${OS_NAME} ${OS_VER} (${OS_BUILD})"
echo "- Architecture: ${ARCH}"
echo "- Memory: ${RAM_GB}"

OS_MAJOR="$(echo "$OS_VER" | cut -d. -f1)"
if [[ "$OS_MAJOR" =~ ^[0-9]+$ ]] && (( OS_MAJOR >= 26 )); then
  echo "- Liquid Glass UI: Native macOS ${OS_MAJOR} NSGlassEffectView enabled"
else
  echo "- Liquid Glass UI: macOS ${OS_VER} compatibility fallback (NSVisualEffectView)"
fi
echo ""

# 2. Toolchain
echo "## Toolchain"
if command -v swift >/dev/null 2>&1; then
  SWIFT_VER="$(swift --version 2>&1 | head -n 1)"
  echo "- Swift: ${SWIFT_VER}"
else
  echo "- Swift: NOT FOUND (install Xcode or Xcode Command Line Tools)"
fi

if command -v xcodebuild >/dev/null 2>&1; then
  XCODE_VER="$(xcodebuild -version 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
  echo "- Xcode: ${XCODE_VER:-Command Line Tools only}"
else
  echo "- Xcode: NOT FOUND"
fi
echo ""

# 3. Repository & App Bundle
echo "## Repository & App Bundle"
if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  GIT_SHA="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
  GIT_BRANCH="$(git -C "$ROOT_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
  DIRTY_COUNT="$(git -C "$ROOT_DIR" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
  echo "- Git: branch=${GIT_BRANCH}, commit=${GIT_SHA}, modified_files=${DIRTY_COUNT}"
fi

if [[ -d "$APP_BUNDLE" ]]; then
  SIGN_LINE="$(codesign -dvvv "$APP_BUNDLE" 2>&1 | grep -E '^Authority=' | head -n 1 || true)"
  IDENT_LINE="$(codesign -dvvv "$APP_BUNDLE" 2>&1 | grep -E '^Identifier=' | head -n 1 || true)"
  echo "- Installed App: found (${IDENT_LINE:-unsigned}; ${SIGN_LINE:-Authority=ad-hoc})"
  if pgrep -f "Skydive.app/Contents/MacOS/Skydive" >/dev/null 2>&1; then
    echo "- Running Process: active"
  else
    echo "- Running Process: stopped"
  fi
else
  echo "- Installed App: not installed at ~/Applications/Skydive.app (run ./scripts/bundle_app.sh --install)"
fi
echo ""

# 4. Standard Local Model & ASR Endpoints (Read-Only Probe, Safe Public Defaults Only)
probe_endpoint() {
  local label="$1"
  local url="$2"
  local code
  code="$(curl -sS -o /dev/null -w "%{http_code}" --connect-timeout 1 --max-time 2 "$url" 2>/dev/null || echo "000")"
  if [[ "$code" == "200" || "$code" == "401" || "$code" == "405" ]]; then
    echo "- ${label} (${url}): REACHABLE (HTTP ${code})"
  else
    echo "- ${label} (${url}): not running"
  fi
}

echo "## Local Model & Voice Endpoints (Standard Ports)"
probe_endpoint "Ollama" "http://127.0.0.1:11434/v1/models"
probe_endpoint "LM Studio" "http://127.0.0.1:1234/v1/models"
probe_endpoint "vLLM / MLX Server" "http://127.0.0.1:8000/v1/models"
probe_endpoint "Local Qwen-ASR" "http://127.0.0.1:8990/v1/audio/transcriptions"
echo ""

# 5. Helpful Next Steps
echo "## Quick Checklist"
echo "- Build & test: swift test && swift build --product Skydive"
echo "- Install app:  ./scripts/bundle_app.sh --install"
echo "- Permissions:  System Settings -> Privacy & Security -> Accessibility, Screen Recording, Microphone"
echo "- Model combos: see docs/MODEL_COMBOS.md"
echo ""
echo "Tip: You can safely copy everything above into a GitHub Issue or Model Compatibility report."
