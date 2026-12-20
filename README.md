# Lucky Skydive

**English** | [简体中文](README.zh-CN.md)

[![macOS SwiftPM CI](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml/badge.svg)](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-15%2B%20%7C%20Liquid%20Glass%2026%2F27-0A84FF)](docs/ARCHITECTURE.md)

An open-source, bring-your-own-key (BYOK) & local-first native macOS Swift / SwiftUI / AppKit / Metal clean-room recreation of **Skydive** — a real-time voice, vision, screen-annotation, and computer-use desktop agent designed for macOS 26/27 Liquid Glass with automatic fallback on macOS 15.

> Independent clean-room open-source project — not affiliated with Apple or OpenAI. See [DISCLAIMER.md](DISCLAIMER.md).

> **Why Lucky Skydive?**
> Bring **any** multimodal model — local Apple Silicon MLX / Ollama, OpenRouter `:free`, Anthropic Claude, OpenAI-compatible gateways, or native OpenAI Realtime / Gemini Live WebSockets. Client-side emulation (`ModelCapabilityEmulator`, simulated full-duplex voice, and local multi-turn context) bridges OpenAI-exclusive capabilities so every model gets the complete Skydive experience.

## Highlights

- **Simulated Full-Duplex Voice + Native Realtime APIs**:
  - Pair **any** non-realtime LLM with 100% free local **Qwen3-ASR** (`--idle-unload-minutes 10`) + automatic CJK/EN/JA/KO `LocalVoiceSpeaker` + echo-guarded `MicrophoneMeter` instant barge-in + live `GlassMicrophoneWaveform` + mid-batch steering interruption.
  - Have an OpenAI or Gemini API key? Switch directly to native **OpenAI Realtime GA WebSocket** or **Google Gemini Live WebSocket**.
- **Model-Agnostic OpenAI-Feature Emulation (`ModelCapabilityEmulator`)**:
  - Automatic prompt-injected `<tool_call>` fallback for endpoints that reject native JSON `tools`.
  - Prompt-level reasoning-effort emulation (`<think>` separation) for models without wire `reasoning_effort` / `thinking`.
  - Automatic unit-normalized `[0..1]` coordinate adaptation, strict `:free`-only OpenRouter failover, and fast daily-quota reset-time diagnostics.
- **Native macOS 26/27 Liquid Glass & 5 Runtime Metal Shaders**:
  - 6-petal icy-cyan `BlossomSurface.metal`, `ParachuteCanopy.metal`, `DockMotionBlur.metal`, `ReceiptPaper.metal`, `SubmittedInk.metal`, bright 3-state Dock tile, crisp 6-petal Menu Bar template icon, `BorrowedFocusController` focus return, and native `focus_app` Space switching.
- **Defense-in-Depth Safety (`SafetyGuardian`)**:
  - Double-press `Escape` instant kill-switch, instant physical mouse/keyboard takeover, 0 ms Layer-1 rules, Smart Risk-Gated Layer-2 AI decision model, and owner-only `0600` credential storage.

## Quick Start

```bash
git clone https://github.com/Luckycat133/lucky-skydive.git
cd lucky-skydive

# 0. Optional: verify your macOS toolchain and local model/ASR endpoints
./scripts/doctor.sh

# 1. Verify tests (including Apple Silicon Metal shader compilation)
swift test

# 2. Create a persistent local signing cert once (prevents macOS TCC resets across rebuilds)
./scripts/setup_local_signing_cert.sh

# 3. Build, sign with certificate-anchored Designated Requirement, and install
./scripts/bundle_app.sh --install
open ~/Applications/Skydive.app
```

Grant **Screen Recording**, **Accessibility**, and **Microphone** to `~/Applications/Skydive.app` **once** — subsequent rebuilds with `./scripts/bundle_app.sh --install` keep those permissions permanently.

## Supported Model & Voice Combinations

See **[docs/MODEL_COMBOS.md](docs/MODEL_COMBOS.md)** for full recipes, copy-paste configs, and measured latencies:

| Stack | Cost | Voice | Notes |
| --- | --- | --- | --- |
| **Local MLX / Ollama / LM Studio + Local Qwen3-ASR** | **$0 (Offline)** | Simulated Full-Duplex | Auto-tuned `1024px` captures & `.localModel` latency thresholds |
| **OpenRouter `:free` Vision + Local Qwen3-ASR** | **$0 (Free tier)** | Simulated Full-Duplex | Strict `:free`-only failover + daily quota reset diagnostics |
| **OpenAI-Compatible Vision / Proxy + Local Qwen3-ASR** | Free / BYOK | Simulated Full-Duplex | `/v1/models` catalog discovery & per-model effort clamping |
| **Anthropic Claude (`claude-sonnet-4` / `3.5`) + Qwen3-ASR** | BYOK | Simulated Full-Duplex | Extended `thinking`, multimodal attachments, strict role alternation |
| **OpenAI Realtime GA / Google Gemini Live** | BYOK | **Native Full-Duplex WS** | Live bidirectional audio + throttled screen frames + FIFO tools |

## Architecture

Structured into eight Swift Package Manager targets inspired by [REA (`morluto/rea`)](https://github.com/morluto/rea) — see **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** for the full Mermaid diagram and module invariants:

| Target | Responsibility |
| --- | --- |
| `SkydiveSupport` | Global `CarbonHotKey`, XPC shortcut protocols, AVAS timestamps, `ComposerAttachment` queue, `SessionUsageSummary` |
| `SkyPermissions` | Screen Recording / Accessibility / Microphone checks, docked Liquid Glass drag-to-approve companion, `FolderGuidePanel`, matched-geometry flying transitions |
| `AccessibilitySupport` | TTL-cached `AXTreeCache`, `AXUIElement` tree pruning, Secure Input detection, `WindowPinResolver` |
| `DesktopCapture` | `ScreenCaptureKit` streaming, `MultiDisplayComposer`, `.inputRanDry`-safe `DesktopAudioEngine`, `LocalQwenASRClient`, language-aware `LocalVoiceSpeaker`, `DesktopRecording` |
| `DesktopControl` | 23 actions (`focus_app`, `inspect_region`, `switch_display`, `task`, `vfs`, `ink`, `toggle_voice_over`, etc.), smooth logarithmic `DesktopInput`, `DesktopDrawingOverlay`, `SkydiveCursorOverlay` |
| `SkydiveTransceiver` | `VisionTurnClient`, `ConversationHistoryManager`, `ModelCapabilityEmulator`, `RealtimeVoiceTransceiver`, Two-Layer `SafetyGuardian`, SQLite3 `TaskStore`, transport-aware `SlowConnectionDetector` |
| `Skydive` | Liquid Glass Composer (`GlassComposerView` + `ActivityPlatters`, `Controls`, `GuardianCard`), `GlassMicrophoneWaveform`, `DesktopSession` (+ `Actions`, `GuardedActions`, `MemoryAndCrop`, `VisionLoop`, `Voice` extensions) + `BorrowedFocusController` + `MacAppFocusController`, `ComposerFlightPhysics` (+ `DockArtwork`, `FlightCarrier`, `SubmittedInk`), `OnboardingPracticeLab` (+ `DuplicatesAndPoster`, `ExpenseAndCalendar`, `Flyer`, `PodcastFlyerVideo`, `VideoSearch`), `OnboardingWelcomeDemoStage` (+ `CADViewport`, `Overlays`), `SettingsWindow` (+ `RuntimeDiagnostics`, `Tabs`), `DesktopDrawingOverlay` (+ `DisplayBoard`, `DrawingCanvasView`, `GlassClosePanel`), 5 Metal shaders, Inspector, Notes (verified via `Tests/SkydiveCoreTests`, 118 tests across 15 test files) |
| `SkydiveHelper` | Background XPC LaunchAgent daemon for global launcher shortcut |

## Safety & Control

- **Double-press `Escape`**: immediately halts active sessions and releases all held keys/mouse buttons.
- **Physical input takeover**: moving your mouse or typing instantly pauses automation and returns control.
- **Two-Layer Safety Guardian**: 0 ms deterministic Layer 1 + configurable Smart Risk-Gated Layer-2 AI auditor (`Settings → General`).
- **Local `0600` Credentials**: stored in `~/Library/Application Support/Skydive/credentials.json` with environment variable fallback — see **[SECURITY.md](SECURITY.md)**.

## Community & Co-Creation

Contributions, model recipes, and bug reports are warmly welcome!

- **[Contributing Guide](CONTRIBUTING.md)** — dev setup, module boundaries, adding model adapters, PR checklist
- **[Co-Creation Roadmap](docs/ROADMAP.md)** — REA parity tracker, model-combo matrix, and Good First Issues
- **[Model Combinations Guide](docs/MODEL_COMBOS.md)** — share your local MLX / Ollama / cloud model recipes via the **Model Compatibility** issue template
- **[Architecture Overview](docs/ARCHITECTURE.md)** — module diagram and concurrency/safety invariants
- **[Troubleshooting Guide](docs/TROUBLESHOOTING.md)** — permissions, local signing cert, Ollama/MLX, voice & quota fixes
- **[Environment Doctor](scripts/doctor.sh)** — secret-free diagnostic script for GitHub Issues
- **[Disclaimer](DISCLAIMER.md)** · **[Changelog](CHANGELOG.md)** · **[Code of Conduct](CODE_OF_CONDUCT.md)** · **[Security Policy](SECURITY.md)** · **[MIT License](LICENSE)**
