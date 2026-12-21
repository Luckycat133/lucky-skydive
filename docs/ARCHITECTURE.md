# Architecture Overview

**Lucky Skydive** is a clean-room native macOS Swift / SwiftUI / AppKit / Metal recreation organized into 8 Swift Package Manager targets.

## High-Level Dataflow

```mermaid
flowchart LR
    User["User (Voice / Keyboard / Drag-Drop)"] --> Composer["GlassComposerView + GlassMicrophoneWaveform"]
    Composer --> Session["DesktopSession + BorrowedFocusController"]

    subgraph Voice["Full-Duplex Voice Layer"]
        Mic["DesktopAudioEngine (24/44.1/48kHz -> 16kHz PCM16)"] --> VAD["MicrophoneMeter (Echo-Guarded Barge-In)"]
        VAD --> ASR["LocalQwenASRClient (Qwen3-ASR)"]
        TTS["LocalVoiceSpeaker (Auto CJK/EN/JA/KO)"] --> VAD
    end

    ASR --> Session
    Session --> TTS

    subgraph Perception["macOS Perception"]
        Capture["ScreenCaptureKit + MultiDisplayComposer + SetOfMarksAnnotator"]
        Snapper["VisualTextSnapper (0ms AX + ~125ms Local-Crop Vision OCR)"]
        AX["UIElementTreeInspector (Electron AX + Multi-Window)"]
        Apps["MacAppFocusController (Running Apps)"]
    end

    Perception --> Session

    subgraph Transceiver["Model-Agnostic Transceiver"]
        Vision["VisionTurnClient + ConversationHistoryManager"]
        Emulator["ModelCapabilityEmulator (Prompt Tools / Effort / Coords)"]
        Realtime["RealtimeVoiceTransceiver (OpenAI GA / Gemini Live)"]
        Guardian["Two-Layer SafetyGuardian + GuardianDecisionClient"]
        Store["TaskStore (SQLite3 Queue + VFS Memory)"]
    end

    Session --> Vision
    Session --> Realtime
    Vision --> Emulator
    Session --> Guardian
    Session --> Store

    subgraph Control["Desktop Execution & Overlays"]
        Input["DesktopInput (CGEvent Smooth Motion + Hotkeys)"]
        Overlay["DesktopDrawingOverlay (NSGlassEffectView + InkMotion)"]
        Cursor["SkydiveCursorOverlay (Dart + Ripples)"]
    end

    Guardian --> Input
    Session --> Overlay
    Session --> Cursor
```

## Module Map

| Target | Key Files | Responsibility |
| --- | --- | --- |
| `SkydiveSupport` | `GlobalShortcut.swift`, `XPCProtocol.swift`, `SkydiveAttachments.swift`, `SessionTimestamp.swift` | Hotkeys, XPC interfaces, attachment downscaling/truncation, AVAS timing primitives |
| `SkyPermissions` | `PermissionManager.swift`, `SystemSettingsAccessoryWindow.swift`, `FolderGuidePanel.swift` | Screen Recording / Accessibility / Microphone checks, docked Liquid Glass drag-to-approve companion |
| `AccessibilitySupport` | `UIElementTree.swift`, `MenuBarNavigator.swift`, `FocusTracker.swift`, `IndexedElementTable.swift` | TTL-cached single-window & multi-window `AXUIElement` snapshots (Electron `AXManualAccessibility`) with `LiveAXElementHandle` live-frame re-query & `AXSetValue`, `AXPictureMapping`, raw verbatim `MenuBarNavigator` (`list_menus` + `invoke_menu`), `AXStateDelta` diffs, regular-app `WindowPinResolver`, `setWindowFrame` |
| `DesktopCapture` | `ScreenCaptureEngine.swift`, `SetOfMarksAnnotator.swift`, `VisualTextSnapper.swift`, `FrameChangeFingerprint.swift`, `MultiDisplayComposer.swift`, `DesktopAudioEngine.swift`, `LocalQwenASRClient.swift` | Default shadow-free single-window (`ignoreShadowsSingleWindow = true`) + on-demand full-desktop `ScreenCaptureKit` capture, `NORM1000`/pixel rulers, `SecureFieldMask`, 0 ms AX + pre-warmed local-crop Apple Vision OCR text snapping, `160×160` `LocalROIFingerprint`, `.inputRanDry`-safe PCM16 resampling, generic OpenAI-compatible STT + language-aware TTS |
| `DesktopControl` | `DesktopAction.swift`, `DesktopInput.swift`, `DesktopDrawingOverlay.swift`, `SkydiveCursorOverlay.swift` | 27-tool CUA action set (`clickElement`, `setValue`, `clickZoom`, `listWindows`, `selectWindow`, `captureScope`, `setWindowFrame`, `listMenus`, `invokeMenu`, `typeInto`, `clickLabel`, `focus_app`, `inspect_region`, `switch_display`, `task`, `vfs`, `ink`), exact desktop-point + zoom-to-desktop mapping (`mapZoomPointToDesktop`), UTF-16 safe chunked typing, smooth pointer motion, glass overlays |
| `SkydiveTransceiver` | `SkydiveTransport.swift`, `FastLineCommandProtocol.swift`, `ConversationHistoryManager.swift`, `ModelCapabilityEmulator.swift`, `RealtimeVoiceTransport.swift`, `SafetyGuardian.swift`, `TaskStore.swift`, `AdaptiveMemoryStore.swift` | True SSE streaming + Fast Line-Command protocol (zero regex bypasses or hidden sidecar routers), `NORM1000` / `<tool_call>` / `<think>` emulation, Two-Layer Safety Guardian, SQLite persistence |
| `Skydive` | `DesktopSession.swift`, `DesktopSession+Voice.swift`, `PhysicalInputMonitor.swift`, `BorrowedFocusController.swift`, `GlassComposerView.swift`, `SettingsWindow.swift`, `SkydiveL10n.swift`, 5 `.metal` shaders | Window-first uncapped session orchestration, 2× `inspect_region` zoom crops, synthetic-echo-safe physical input takeover, native macOS 26/27 Liquid Glass UI (`en`/`zh-Hans`/`ja`/`ko`), Metal rendering, Onboarding, Practice Lab, Inspector, Sky-style Settings |
| `SkydiveHelper` | `main.swift` | Background XPC LaunchAgent for global launcher wake shortcut |

## Key Engineering Invariants

- **Strict Lock Hierarchy in `DesktopAudioEngine`**: `engineLock → lock → converterLock`. The CoreAudio capture tap (`handleInputBuffer`) never acquires `engineLock`, eliminating stop/tap deadlocks.
- **Guaranteed History Integrity in `VisionTurnClient`**: `defer { if !committed ... }` rolls back uncommitted messages and deferred tool results on every network, retry-sleep cancellation, fallback, or JSON parse failure; Anthropic turns strictly alternate `user`/`assistant` roles.
- **Fail-Closed Safety**: Layer-1 rules run at 0 ms; Layer-2 semantic checks default to `smart_risk` with fail-closed behavior on unknown focus, parse errors, or timeouts; physical input or double-`Escape` always wins immediately.
