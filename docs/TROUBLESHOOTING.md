# Troubleshooting Guide

Quick answers to the most common setup, permissions, voice, and model-combination issues on macOS.

Before opening an issue, run the secret-free self-check script and paste its output:

```bash
./scripts/doctor.sh
```

---

## 1. macOS Keeps Asking for Accessibility / Screen Recording After Rebuilds

**Cause:** Ad-hoc signatures change the binary `CDHash` on every rebuild, causing macOS TCC to invalidate previous approvals.

**Fix:** Create a persistent self-signed local certificate once, then build with `./scripts/bundle_app.sh --install`:

```bash
./scripts/setup_local_signing_cert.sh
./scripts/bundle_app.sh --install
```

If an old broken entry is stuck in **System Settings → Privacy & Security → Accessibility** or **Screen Recording**, select `Skydive`, click `–` to remove it, and drag `~/Applications/Skydive.app` back into the list once.

---

## 2. Build Fails on macOS 15 / Xcode 16 (`NSGlassEffectView` or `.glassEffect`)

Lucky Skydive automatically guards macOS 26/27 Liquid Glass SDK symbols behind `#if compiler(>=6.2)` and `#if compiler(>=6.4)`, falling back gracefully to `NSVisualEffectView` / `.regularMaterial` on macOS 14–15 & Xcode 16.

Make sure you are on the latest `main` branch and running **Swift 6.1+ / Xcode 16.4+**:

```bash
git pull origin main
swift test
```

---

## 3. Local Model (Ollama / LM Studio / MLX) Is Slow or Shows "Slow connection"

- Ensure your Base URL uses `http://127.0.0.1:<port>/v1` (or `localhost`).
- Lucky Skydive automatically detects on-device local models and:
  1. Scales screenshots to `1024 px / 0.62` JPEG (cutting 35B Apple Silicon MLX turn latency from ~31 s to ~18 s while keeping menu bar text readable).
  2. Applies `.localModel` connection thresholds (`50 s` degraded / `95 s` slow).
- If a dense toolbar button is small, the model can invoke `inspect_region` to zoom into that area at full clarity with an indexed `[rN]` Accessibility table.

---

## 4. Text-Only Model Returns HTTP 400 (`does not support image` / `vision`)

Lucky Skydive includes automatic **Accessibility-Only fallback** (`ModelCapabilityEmulator.shouldFallbackToTextOnlyVision`). When an OpenAI-compatible or local model rejects `image_url`, Skydive strips screenshots, switches to macOS Accessibility tree + `focus_app` + keyboard/shortcut mode, and retries automatically.

For full visual clicking and screen annotations, switch to a vision-capable model (see [MODEL_COMBOS.md](MODEL_COMBOS.md)).

---

## 5. OpenRouter `:free` Hits HTTP 429 Daily Quota

OpenRouter enforces an account-wide daily request cap on `:free` models (`free-models-per-day`).
- Lucky Skydive detects account-wide daily limits immediately, skips useless retries, and displays the local reset clock (`resets at HH:MM`).
- Click **Switch to `<local profile>` & Retry** directly in the Composer notice pill to continue your task immediately on a local model without retyping your prompt.

---

## 6. Local Qwen3-ASR Voice Does Not Transcribe or Drops Audio

- Verify `qwen-asr` is installed and reachable (`./scripts/doctor.sh` should show `REACHABLE (HTTP 405)` on `http://127.0.0.1:8990/v1/audio/transcriptions`), or enable **Auto-Start Local Qwen3-ASR Server** in **Settings → Local Mac**.
- Grant **Microphone** permission to `~/Applications/Skydive.app` in **System Settings → Privacy & Security → Microphone**.
- AirPods HFP (24 kHz) and USB mics (44.1 / 48 kHz) are automatically resampled to 16 kHz PCM16 with `.inputRanDry`-safe buffering.

---

## 7. Emergency Stop & Focus Issues

- **Press `Escape` twice** anywhere on macOS to immediately stop active automation and release all held keys/mouse buttons.
- Move the physical mouse or press any key to pause and take back control immediately.
- If an action targets the wrong app after summoning Skydive, verify **Accessibility** permission is granted so `BorrowedFocusController` can restore your previous frontmost app before Step 1 runs.
