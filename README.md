# Skydive (macOS Native Open-Source Recreation)

An open-source, bring-your-own-key (BYOK) & local-first native macOS Swift / SwiftUI / AppKit / Metal recreation of **Skydive** — a real-time voice, vision, screen-annotation, and computer-use desktop agent designed for macOS 26/27 Liquid Glass.

## Architecture

Structured into eight Swift Package Manager targets mirroring the modular architecture analyzed via [REA (`morluto/rea`)](https://github.com/morluto/rea):

| Target | Responsibility |
| --- | --- |
| `SkydiveSupport` | Global `CarbonHotKey` registration, XPC shortcut agent/client protocols (`SkydiveShortcutAgent` / `SkydiveShortcutClient`), AVAS latency timestamps, `ComposerAttachment` / `ComposerAttachmentQueue` (1280px JPEG downscaling, 16 KB UTF-8 text excerpts), `SessionUsageSummary`, shared types |
| `SkyPermissions` | Screen Recording, Accessibility, and Microphone permission checks, System Settings deep-links, live polling, official-style docked Liquid Glass `SystemSettingsAccessoryWindow` with `NSDraggingSource` draggable `Skydive` app tile, matched-geometry cross-window flying transition (`SystemSettingsAccessoryTransitionController` + `PermissionRowSourceRegistry` + `PermissionRowTransitionGeometry`), Liquid Glass `FolderGuidePanel` (`Privacy_AllFiles` / `Privacy_FilesAndFolders` + `FolderAccessPicker`), dynamically aligned `PermissionGuideArrowWindow`, Touch ID detection, and auto-advance across missing core permissions |
| `AccessibilitySupport` | `AXUIElement` tree inspection with TTL-backed focus-aware `AXTreeCache`, pruning/flattening transformations, focused window & selected text tracking, Secure Input detection, and `SkydiveWindowPin` / `WindowPinResolver` live bounds discovery |
| `DesktopCapture` | `ScreenCaptureKit` live display & window-pinned (`pinnedWindowID` with graceful full-display fallback) streaming & snapshot encoding, multi-display thumbnail strip composition (`MultiDisplayComposer`, red active mouse outline, 15s temporary peek with pointer-leave auto-clear & follow-mouse auto-retarget), `AVAudioEngine` PCM16 capture + VAD utterance accumulator + `LocalQwenASRClient` (`POST /v1/audio/transcriptions`) + optional local `AVSpeechSynthesizer` TTS, local `AVAssetWriter` MP4 session recording |
| `DesktopControl` | Skydive line-DSL & JSON tool parser (15 tools including `focus_app`, `switch_display`, & ink `selection`), `WindowPinCoordinateMapper`, `CGEvent` smooth logarithmic cursor/keyboard/symbolic-hotkey executor, pre-click review pacing (`ClickPacing`), full-screen transparent overlay (`DesktopDrawingOverlay`) with persistent per-display boards, native `NSGlassEffectView` platters, animated `InkMotion` playback + `InkCursor` nib, selection copy/cut/paste, per-annotation hover-revealed `GlassCloseSurface` (`×`), and cross-display animated agent cursor ripples (`SkydiveCursorOverlay`) |
| `SkydiveTransceiver` | Multi-provider transports (**OpenAI-Compatible Vision/Chat**, **Anthropic Claude** with multimodal image + `<attached_file>` attachment payloads, **OpenRouter `:free` Vision** with automatic `:free`-only failover & retry, **OpenAI Realtime GA WebSocket** with `input_image` + frame pruning, **Google Gemini Live WebSocket** with batched `functionResponses`, **Ollama / LM Studio / MLX** local servers), `ModelCapabilityEmulator` (automatic prompt-injected tool-calling fallback for non-tool endpoints, prompt-level reasoning-effort emulation, and unit-normalized `[0..1]` coordinate adaptation), owner-only `0600` credential store (`~/Library/Application Support/Skydive/credentials.json` + env fallback), Skydive system prompt, Two-Layer Smart Risk-Gated Safety Guardian + `GuardianApprovalGate`, single-live-frame vision history pruning, `SessionOrchestration`, `SessionDiagnosticsCore` (transport-aware `.visionTurn` / `.realtimeVoice` latency thresholds), SQLite3 persistent priority task queue, crash recovery, & VFS memory store (`memory.md`, `preferences.md`, `task<N>/notes.md`) |
| `Skydive` | Main native macOS app: five runtime-compiled Metal shaders (6-petal cloud `BlossomSurface.metal`, `ParachuteCanopy.metal`, `DockMotionBlur.metal`, `ReceiptPaper.metal`, `SubmittedInk.metal`), procedural 10-slice `SkydiveAppIcon.icns`, luminous twilight-sky 3-state Dock icon (`closed`/`open`/`running`) + analytic tangent-velocity Dock tile take-off/landing flight + swipe-up reveal, crisp custom 6-petal Menu Bar template icon, live `GlassMicrophoneWaveform` + simulated full-duplex voice (echo-guarded barge-in, language-aware `LocalVoiceSpeaker`, mid-batch steering interruption), three-state native macOS 26/27 Liquid Glass Composer (`orb` / `collapsed` / `expanded`) with quick Profile / Model / Reasoning Effort switcher + drag-and-drop/paste attachment chips, 7-level Reasoning Effort Gauge, Activity Platter stack (`GuardianCard` with `ComposerTerminalShieldBadge`, `ClickPausePill`, `QueuedTasksPlatter` with `"Run Next"`, `SlowConnectionPillView`, compact `UsageActivityPillView`, notices, assistant reply), global `PhysicalInputMonitor` (instant mouse/keyboard revocation + `Tab`-swallowing pre-click review + double-`Escape` hard stop), 5-tab native grouped Settings, 3-tab Session Inspector & AVAS Timing Log, Memory & Notes Editor with one-click task resume, and 13-step twilight-sky Onboarding with 3D Parachute + animated 4-phase prop-plane Welcome demo stage (`OnboardingWelcomeDemoStage`) + 7 interactive Practice mini-apps (**97/97** unit tests) |
| `SkydiveHelper` | Background XPC LaunchAgent daemon holding global shortcut wake/launch registration |

## Safety & Control

- **Double-press `Escape`** at any time to immediately halt active sessions and release all held keys and mouse buttons.
- **Physical input takeover**: moving your physical mouse or typing while Skydive is operating instantly pauses automation and returns control to you.
- **Two-Layer Safety Guardian**:
  - **Layer 1 (0ms Deterministic)**: blocks/confirms Secure Input (password/keychain fields), destructive shell patterns, deletion hotkeys, sensitive apps, and risky click targets.
  - **Layer 2 (Smart Risk-Gated Semantic AI Decision Model)**: audits mutating actions with a configurable OpenAI-compatible decision model in **Settings → General** (`Smart Risk` default with 20s verdict caching & fail-closed behavior on unknown focus, `Every Action`, or `Rules Only`) for prompt injection, irreversible external/financial actions, credential exposure, and goal misalignment, surfacing a clear `GuardianCard` for one-time approval or blocking.
- **Pre-Click Review Pacing**: optional configurable countdown before clicks (`Tab` to continue immediately, `Esc` to cancel).

## Persistent Code Signing (No Repeated macOS TCC Prompts)

Ad-hoc signed binaries (`codesign --sign -`) embed a per-build CDHash in their Designated Requirement, forcing macOS TCC to invalidate Screen Recording / Accessibility permissions on every rebuild.

`scripts/bundle_app.sh` automatically signs `Skydive.app` and `SkydiveHelper.app` with a certificate-anchored Designated Requirement (`identifier "com.skydive.clone" and certificate leaf[subject.CN] = "<Local Cert>"`) and supports atomic installation to `~/Applications/Skydive.app`:

```bash
# First time on a fresh Mac (optional if you already have a trusted local signing cert):
./scripts/setup_local_signing_cert.sh

# Build, sign with persistent certificate, verify DR, and install to ~/Applications/Skydive.app:
./scripts/bundle_app.sh --install
open ~/Applications/Skydive.app
```

Grant Screen Recording / Accessibility / Microphone to `~/Applications/Skydive.app` **once** — future rebuilds with `./scripts/bundle_app.sh --install` preserve those permissions permanently.

## Supported Model & Voice Providers

Configure any provider in **Settings → Providers** and **Settings → Local Mac** (API keys are stored locally in owner-only `0600` `~/Library/Application Support/Skydive/credentials.json` with environment variable fallback — no blocking Keychain ACL prompts across rebuilds):

1. **OpenAI-Compatible Vision / Chat** (`https://api.openai.com/v1` or any custom OpenAI-compatible endpoint / local proxy, with `/v1/models` catalog discovery & per-model `reasoning_effort` clamping)
2. **Anthropic Claude** (`https://api.anthropic.com/v1/messages` — vision + computer-use tools + extended `thinking` on supported models)
3. **OpenRouter `:free` Vision** (`https://openrouter.ai/api/v1`, `:free`-only default presets with bounded 429/502/503 backoff retry and automatic `:free`-only failover)
4. **Local OpenAI-Compatible Servers (Ollama / LM Studio / MLX)** (`http://127.0.0.1:11434/v1` or custom localhost port, including `<think>` separation and `<tool_call>` XML/JSON parsing)
5. **Local Qwen3-ASR Voice** (`http://127.0.0.1:8990/v1/audio/transcriptions` — 100% free local VAD utterance capture + speech-to-text with auto-start & 10-minute idle weight unloading paired with any non-realtime LLM, plus optional local `AVSpeechSynthesizer` spoken replies)
6. **OpenAI Realtime API** (`wss://api.openai.com/v1/realtime` — GA protocol live bidirectional voice + `input_image` screen frames + tools)
7. **Google Gemini Live API** (`BidiGenerateContent` WebSocket — live bidirectional voice + screen frames + batched `functionResponses`)
