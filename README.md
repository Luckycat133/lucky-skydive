# Lucky Skydive

**English** | [简体中文](README.zh-CN.md)

[![macOS SwiftPM CI](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml/badge.svg)](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B%20%7C%20Liquid%20Glass%2026%2F27-0A84FF)](docs/ARCHITECTURE.md)

An open-source, bring-your-own-key (BYOK) & local-first native macOS Swift / SwiftUI / AppKit / Metal clean-room recreation of **Skydive** — a real-time voice, vision, screen-annotation, and computer-use desktop agent designed for macOS 26/27 Liquid Glass with automatic macOS 14–15 fallback.

> Independent clean-room open-source project — not affiliated with Apple or OpenAI. See [DISCLAIMER.md](DISCLAIMER.md).

> **Showcase Demo (Coming Soon):** Add a short screen recording or GIF at `docs/assets/demo.gif` (or link a GitHub Release video) to preview 120Hz drawing, window-scoped CUA grounding, and dual-track voice.

> **Why Lucky Skydive?**
> Bring **any** multimodal model — local Apple Silicon MLX / Ollama, OpenRouter `:free`, Anthropic Claude, OpenAI-compatible gateways, or native OpenAI Realtime / Gemini Live WebSockets. Client-side emulation (`ModelCapabilityEmulator`, simulated full-duplex voice, and local multi-turn context) bridges OpenAI-exclusive capabilities so every model gets the complete Skydive experience.

## Highlights

- **CUA-Grade Window-First Capture & Zero-Drift Click/Drawing Grounding**:
  - **Window-scoped capture by default**: captures only the active target window via `SCContentFilter(desktopIndependentWindow:)` with `ignoreShadowsSingleWindow = true` (0 px drop-shadow coordinate shift), filters out transparent background overlays (`.accessory` processes), and exposes `list_windows`, `select_window`, `set_window_frame`, `capture_scope("window" | "desktop")`, and **2× upscaled `inspect_region` + `from_zoom` click re-mapping**.
  - **Live snapshot-bound `AXUIElement` handles & background delivery**: retains live `AXUIElement` references per `[#id]`, re-queries live `AXPosition`/`AXSize` right before clicking (`0.0 px` drift via `DesktopInput.executeAtDesktopPoint`), executes background-first AX (`AXPress` / `AXShowMenu` / `AXSetValue`) + `CGEvent.postToPid` clicks/keystrokes without stealing focus or cursor, and reads raw verbatim menu bars (`list_menus` + `invoke_menu`, no translation tables).
  - **Visual grounding (`NORM1000` + Interior Coordinate Grid + `VisualTextSnapper`)**: auto-switches Gemini & Qwen-VL families to `0..1000` normalized coordinates with faint 100-unit interior hairline gridlines + 200-unit intersection labels (`SetOfMarksAnnotator`), plus semantic `click X Y "label"` snapping (0 ms AX + ~125 ms pre-warmed local-crop Apple Vision OCR).
  - **Smooth 120Hz Freehand Drawing & Visual Completion Gate**: continuous dense-sampled `performSmoothDrag` (`stroke / drag X1 Y1 X2 Y2 [X3 Y3 ...]` with tolerant space/comma/paren coordinate parsing) + post-draw visual verification before trusting `done` + deferred coordinate-only mid-batch layout guard.
- **Lean Agent-Driven Harness (15 Core Tools) & High-Hit-Rate Prompt Caching**:
  - Slimmed **15 core tools** (+ 3 on-demand screen-annotation tools) alongside opt-in pipelined SSE line-command mode (`fast_line_stream`) — every user request goes directly to the model with zero regex command hijacking or silent model swapping.
  - Byte-static `systemPrompt` (`includeVolatileGeometry: false`), `.sortedKeys` JSON serialization, Anthropic **3-breakpoint `cache_control: ephemeral`** (`claude-sonnet-5-5` default with Adaptive Thinking), OpenAI sticky `prompt_cache_key`, and Freefall-style `8 → 4` chunked rolling image pool.
  - Execution-time `focus_app` activation polling (including macOS Sequoia/Tahoe/26–27 Cryptex apps like Safari and localized app display names), structured `AXStateDelta.compactTreeUpdate` diffs, `160×160` `LocalROIFingerprint` post-click checks, UTF-16 safe chunked Unicode typing, and **no artificial step caps** (**172/172** unit tests, 0 warnings).
- **Dual-Track "Talk While Working" Voice + Generic OpenAI-Compatible STT**:
  - Speak naturally **while** Skydive runs desktop actions in the background: a parallel image-free voice companion responds to status checks/chit-chat in ~1s and routes mid-run steering cleanly without blocking the desktop loop, backed by CoreAudio HAL `-10868` device pre-check + `AVCaptureSession` fallback, async mic startup, and typing-induced VAD suppression.
  - Pair **any** non-realtime LLM with any OpenAI-compatible `/v1/audio/transcriptions` speech-to-text endpoint (local **Qwen3-ASR**, `whisper.cpp`, Whisper API, or Apple on-device offline fallback), or switch directly to native **OpenAI Realtime GA WebSocket** / **Google Gemini Live WebSocket**.
- **Native macOS 26/27 Liquid Glass, 5 Runtime Metal Shaders & Full Localization**:
  - 6-petal icy-cyan `BlossomSurface.metal`, `ParachuteCanopy.metal`, `DockMotionBlur.metal`, `ReceiptPaper.metal`, `SubmittedInk.metal`, bright 3-state Dock tile, crisp 6-petal Menu Bar template icon, full multi-language UI & menus (`English`, `简体中文`, `日本語`, `한국어`), calm Sky-style Settings, `BorrowedFocusController` focus return, and native `focus_app` Space switching.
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

# 4. Optional: package a distributable compressed DMG with SHA-256 checksum
./scripts/package_dmg.sh
```

Grant **Screen Recording**, **Accessibility**, and **Microphone** to `~/Applications/Skydive.app` **once** — subsequent rebuilds with `./scripts/bundle_app.sh --install` keep those permissions permanently.

## Supported Model & Voice Combinations

See **[docs/MODEL_COMBOS.md](docs/MODEL_COMBOS.md)** for full recipes, copy-paste configs, and measured latencies:

| Stack | Cost | Voice | Notes |
| --- | --- | --- | --- |
| **Local MLX / Ollama / LM Studio + Local Qwen3-ASR** | **$0 (Offline)** | Simulated Full-Duplex | Auto-tuned `1024px` captures & `.localModel` latency thresholds |
| **OpenRouter `:free` Vision + Local Qwen3-ASR** | **$0 (Free tier)** | Simulated Full-Duplex | Strict `:free`-only failover + daily quota reset diagnostics |
| **OpenAI-Compatible Vision / Proxy + Local Qwen3-ASR** | Free / BYOK | Simulated Full-Duplex | `/v1/models` catalog discovery & per-model effort clamping |
| **Anthropic Claude (`claude-sonnet-5-5`) + Qwen3-ASR** | BYOK | Dual-Track Duplex | Adaptive Thinking, 3-breakpoint ephemeral prompt caching, strict role alternation |
| **OpenAI Realtime GA / Google Gemini Live** | BYOK | **Native Full-Duplex WS** | Live bidirectional audio + throttled screen frames + FIFO tools |

## Architecture

Structured into eight Swift Package Manager targets inspired by [REA (`morluto/rea`)](https://github.com/morluto/rea) — see **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** for the full Mermaid diagram and module invariants:

| Target | Responsibility |
| --- | --- |
| `SkydiveSupport` | Global `CarbonHotKey`, XPC shortcut protocols, AVAS timestamps, `ComposerAttachment` queue, `SessionUsageSummary` |
| `SkyPermissions` | Screen Recording / Accessibility / Microphone checks, docked Liquid Glass drag-to-approve companion, `FolderGuidePanel`, matched-geometry flying transitions |
| `AccessibilitySupport` | TTL-cached `AXTreeCache`, `AXUIElement` tree pruning, Secure Input detection, `WindowPinResolver` |
| `DesktopCapture` | `ScreenCaptureKit` streaming, `MultiDisplayComposer`, `SetOfMarksAnnotator` (with `NORM1000` / pixel rulers & `SecureFieldMask`), `VisualTextSnapper` (0 ms AX + pre-warmed local-crop Apple Vision OCR), `.inputRanDry`-safe `DesktopAudioEngine`, generic OpenAI-compatible STT client, `LocalVoiceSpeaker`, `DesktopRecording` |
| `DesktopControl` | 15 core CUA actions (+ 3 on-demand annotation tools), foreground/background `DesktopInput` with 120Hz smooth multi-point `performSmoothDrag` & `CGEvent.postToPid` non-stealing clicks/keys, `DesktopDrawingOverlay`, `SkydiveCursorOverlay` element highlight pulse |
| `SkydiveTransceiver` | `VisionTurnClient` (true SSE streaming, 3-breakpoint Anthropic / sticky OpenAI caching, `8 → 4` rolling image pool), `FastLineCommandProtocol` (`stroke`/`drag` multi-point), `ConversationHistoryManager`, `ModelCapabilityEmulator` (`NORM1000` / `<tool_call>` / `<think>`), `RealtimeVoiceTransceiver`, Two-Layer `SafetyGuardian`, hardened SQLite3 `TaskStore`, `AdaptiveMemoryStore` |
| `Skydive` | Liquid Glass Composer & Platters, `GlassMicrophoneWaveform`, `ConversationHistoryView`, `DesktopSession` (dual-track voice companion + post-draw visual completion gate) + `BorrowedFocusController` + `MacAppFocusController` (Cryptex & localized apps), 5 Metal shaders, localized Sky-style Settings (`en`/`zh-Hans`/`ja`/`ko`), Inspector, Notes, 13-step Onboarding & 7 Practice mini-apps (**172/172** unit tests) |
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
