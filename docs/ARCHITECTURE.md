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
        Capture["ScreenCaptureKit + MultiDisplayComposer"]
        AX["UIElementTreeInspector + AXTreeCache"]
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
| `AccessibilitySupport` | `UIElementTree.swift`, `FocusTracker.swift` | TTL-cached `AXUIElement` snapshots, Secure Input detection, window pinning |
| `DesktopCapture` | `ScreenCaptureEngine.swift`, `MultiDisplayComposer.swift`, `DesktopAudioEngine.swift`, `LocalQwenASRClient.swift` | ScreenCaptureKit streaming, multi-display thumbnail strip, `.inputRanDry`-safe PCM16 resampling, Qwen3-ASR + language-aware TTS |
| `DesktopControl` | `DesktopAction.swift`, `DesktopInput.swift`, `DesktopDrawingOverlay.swift`, `SkydiveCursorOverlay.swift` | 15 actions (incl. `focus_app`, `switch_display`, `task`, `vfs`, `ink`), smooth logarithmic pointer motion, glass overlays |
| `SkydiveTransceiver` | `SkydiveTransport.swift`, `ConversationHistoryManager.swift`, `ModelCapabilityEmulator.swift`, `RealtimeVoiceTransport.swift`, `SafetyGuardian.swift`, `TaskStore.swift`, `SessionDiagnosticsCore.swift` | Multi-provider HTTP/WebSocket transports, OpenAI-feature emulation, Two-Layer Safety Guardian, SQLite persistence, transport-aware latency diagnostics |
| `Skydive` | `DesktopSession.swift` (+ `Actions`, `GuardedActions`, `MemoryAndCrop`, `VisionLoop`, `Voice`), `BorrowedFocusController.swift`, `MacAppFocusController.swift`, `GlassComposerView.swift`, `ComposerFlightPhysics.swift` (+ `FlightCarrier`, `SubmittedInk`), `OnboardingWelcomeDemoStage.swift` (+ `CADViewport`, `Overlays`), `OnboardingPracticeLab.swift` (+ `ExpenseAndCalendar`, `DuplicatesAndPoster`, `PodcastFlyerVideo`), `GlassMicrophoneWaveform.swift`, 5 `.metal` shaders | Native macOS 26/27 Liquid Glass UI, Metal rendering, Onboarding, Practice Lab, Inspector, Settings |
| `SkydiveHelper` | `main.swift` | Background XPC LaunchAgent for global launcher wake shortcut |

## Key Engineering Invariants

- **Strict Lock Hierarchy in `DesktopAudioEngine`**: `engineLock → lock → converterLock`. The CoreAudio capture tap (`handleInputBuffer`) never acquires `engineLock`, eliminating stop/tap deadlocks.
- **Guaranteed History Integrity in `VisionTurnClient`**: `defer { if !committed ... }` rolls back uncommitted messages and deferred tool results on every network, retry-sleep cancellation, fallback, or JSON parse failure; Anthropic turns strictly alternate `user`/`assistant` roles.
- **Fail-Closed Safety**: Layer-1 rules run at 0 ms; Layer-2 semantic checks default to `smart_risk` with fail-closed behavior on unknown focus, parse errors, or timeouts; physical input or double-`Escape` always wins immediately.
