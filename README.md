# Skydive (macOS Native Open-Source Recreation)

An open-source, bring-your-own-key (BYOK) native macOS Swift / SwiftUI / AppKit / Metal recreation of **Skydive** — a real-time voice, vision, screen-annotation, and computer-use desktop agent.

## Architecture

Structured into eight Swift Package Manager targets mirroring the modular architecture analyzed via [REA (`morluto/rea`)](https://github.com/morluto/rea):

| Target | Responsibility |
| --- | --- |
| `SkydiveSupport` | Global `CarbonHotKey` registration, XPC shortcut agent/client protocols (`SkydiveShortcutAgent` / `SkydiveShortcutClient`), AVAS latency timestamps, shared types |
| `SkyPermissions` | Screen Recording, Accessibility, and Microphone permission checks, System Settings deep-links, live polling, and setup guide UI |
| `AccessibilitySupport` | `AXUIElement` tree inspection, pruning/flattening transformations, focused window & selected text tracking, Secure Input detection |
| `DesktopCapture` | `ScreenCaptureKit` live display streaming & snapshot encoding, multi-display discovery, `AVAudioEngine` microphone PCM16 streaming + voice envelope meter, local `AVAssetWriter` MP4 session recording |
| `DesktopControl` | Skydive line-DSL & JSON tool parser, `CGEvent` smooth logarithmic cursor/keyboard/symbolic-hotkey executor, pre-click review pacing (`ClickPacing`), full-screen transparent vector/Liquid-Glass/ink overlay (`DesktopDrawingOverlay`), animated agent cursor & click ripples (`SkydiveCursorOverlay`) |
| `SkydiveTransceiver` | Multi-provider transports (**OpenAI Realtime WebSocket**, **Google Gemini Live WebSocket**, **OpenAI-Compatible Vision/Chat** for OpenAI / OpenRouter / Ollama / LM Studio, **Anthropic Claude**), Keychain credential storage, Skydive system prompt, `SafetyGuardian` pre-execution checks, SQLite3 persistent task & VFS memory store (`memory.md`, `preferences.md`, `task<N>/notes.md`) |
| `Skydive` | Main native macOS app: Metal Blossom Liquid-Glass shader (`BlossomSurface.metal`), three-state floating Glass Composer (`orb` / `collapsed` / `expanded`), Activity Platter stack (`GuardianCard`, `ClickPausePill`, notices), global `PhysicalInputMonitor` (instant mouse/keyboard revocation + double-`Escape` hard stop), Menu Bar, 5-tab Settings, Session Inspector & AVAS Timing Log, Memory & Notes Editor, Onboarding |
| `SkydiveHelper` | Background XPC LaunchAgent daemon holding global shortcut wake/launch registration |

## Safety & Control

- **Double-press `Escape`** at any time to immediately halt active sessions and release all held keys and mouse buttons.
- **Physical input takeover**: moving your physical mouse or typing while Skydive is operating instantly pauses automation and returns control to you.
- **Safety Guardian**: inspects sensitive actions (Secure Input / password fields, destructive shell patterns, deletion hotkeys, sensitive apps) and surfaces a `GuardianCard` for explicit one-time approval or blocking.
- **Pre-Click Review Pacing**: optional configurable countdown before clicks (`Tab` to continue immediately, `Esc` to cancel).

## Build & Package

Requires macOS 15+ and Xcode / Swift 6 toolchain.

```bash
# Build via SwiftPM
swift build -c release

# Or package a signed Skydive.app bundle (with embedded SkydiveHelper.app)
chmod +x scripts/bundle_app.sh
./scripts/bundle_app.sh
open dist/Skydive.app
```

## Supported Model Providers

Configure any provider in **Settings → Providers** (API keys are stored securely in macOS Keychain):

1. **OpenAI-Compatible Vision** (`https://api.openai.com/v1`, OpenRouter, or local Ollama / LM Studio / MLX servers)
2. **OpenAI Realtime API** (`wss://api.openai.com/v1/realtime` — live bidirectional voice + tools)
3. **Google Gemini Live API** (`BidiGenerateContent` WebSocket — live bidirectional voice + screen frames + tools)
4. **Anthropic Claude** (`https://api.anthropic.com/v1/messages` — vision + computer-use tools)
