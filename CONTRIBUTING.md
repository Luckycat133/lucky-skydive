# Contributing to Lucky Skydive

Thank you for helping improve **Lucky Skydive**! Whether you are fixing a macOS edge case, tuning a local MLX / Ollama / OpenRouter `:free` model recipe, refining Liquid Glass UI, or tightening `SafetyGuardian`, your contributions are welcome.

## Prerequisites

- **macOS 15+** (macOS 26/27 recommended for full Liquid Glass `NSGlassEffectView` / `.glassEffect`)
- **Apple Silicon** (recommended for Metal shaders and local MLX / Qwen3-ASR)
- **Xcode 16+** / Swift 6 toolchain (package builds in Swift 5 language mode)

## Local Development Workflow

```bash
# 1. Clone and run the full unit test suite (including Apple Silicon Metal shader checks)
git clone https://github.com/Luckycat133/lucky-skydive.git
cd lucky-skydive
swift test

# 2. (First time only) Create a trusted local code-signing cert so macOS TCC
#    permissions survive rebuilds without repeated prompts
./scripts/setup_local_signing_cert.sh

# 3. Build release .app bundle, sign, verify Designated Requirement, and install
./scripts/bundle_app.sh --install
open ~/Applications/Skydive.app
```

## Architecture & Module Boundaries

Keep new code in its owning target and prefer focused helper files over growing existing large files:

- `Sources/SkydiveSupport`: hotkeys, XPC protocols, attachments, shared errors/timestamps
- `Sources/SkyPermissions`: TCC checks, System Settings guided drag-and-drop companion, `FolderGuidePanel`
- `Sources/AccessibilitySupport`: `AXUIElement` tree inspection, `AXTreeCache`, `FocusTracker`, `WindowPinResolver`
- `Sources/DesktopCapture`: `ScreenCaptureKit` capture, `MultiDisplayComposer`, `DesktopAudioEngine`, `LocalQwenASRClient`, `LocalVoiceSpeaker`, `DesktopRecording`
- `Sources/DesktopControl`: `DesktopAction` & DSL/JSON parsers, `DesktopInput`, `DesktopDrawingOverlay`, `SkydiveCursorOverlay`
- `Sources/SkydiveTransceiver`: `VisionTurnClient`, `ConversationHistoryManager`, `ModelCapabilityEmulator`, `RealtimeVoiceTransport`, `SafetyGuardian`, `TaskStore`, `SessionDiagnosticsCore`
- `Sources/Skydive`: AppKit/SwiftUI Liquid Glass HUD, `DesktopSession`, `BorrowedFocusController`, `MacAppFocusController`, Metal shaders, Onboarding & Practice Lab
- `Sources/SkydiveHelper`: background XPC shortcut LaunchAgent

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full diagram and dataflow.

## Adding or Tuning Model Combinations

Want to improve compatibility for a new local or cloud model (e.g., Ollama, LM Studio, MLX, vLLM, OpenRouter `:free`, Gemini, Anthropic, OpenAI)?

1. Add or verify capability rules in `Sources/SkydiveTransceiver/ModelCapabilityEmulator.swift` or `Sources/SkydiveTransceiver/EngineProfile.swift`.
2. **Default presets rule**: Never add paid models as default OpenRouter presets, and never hardcode personal localhost ports or API keys in source, tests, or docs.
3. Add deterministic unit tests using mock `URLProtocol` (never require live paid cloud APIs in `swift test`).
4. Document your tested combination and measured latency in [docs/MODEL_COMBOS.md](docs/MODEL_COMBOS.md) or submit a **Model Compatibility** issue using our template.

## Pull Request Checklist

- [ ] `swift test` passes with **0 failures** and **0 new compiler warnings**
- [ ] New behavior or bugfixes include targeted regression unit tests
- [ ] No hardcoded API keys, local user paths, private ports, or personal certificate names
- [ ] `SafetyGuardian` guardrails remain fail-closed and unbypassed
- [ ] Docs (`README.md`, `CHANGELOG.md`, `docs/`) updated when user-facing behavior changes

## Hygiene & Security Checks

- Run `./scripts/doctor.sh` before filing issues to verify toolchain and endpoint hygiene.
- Keep all credentials in `0600` `~/Library/Application Support/Skydive/credentials.json` or environment variables.
- Confirm no personal paths, private endpoints, or unverified benchmark numbers enter docs or tests.
- See [Community Launch Kit](docs/COMMUNITY_LAUNCH.md) for non-hype release & announcement templates.
