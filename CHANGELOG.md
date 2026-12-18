# Changelog

All notable changes to this project will be documented in this file.

## [0.1.0] - 2026-12-18

### Added
- Standalone native macOS Swift/SwiftUI/AppKit/Metal recreation of Skydive across 8 modular SwiftPM targets (`SkydiveSupport`, `SkyPermissions`, `AccessibilitySupport`, `DesktopCapture`, `DesktopControl`, `SkydiveTransceiver`, `Skydive`, `SkydiveHelper`).
- Four runtime-compiled Apple Silicon Metal shaders:
  - `BlossomSurface.metal`: 6-petal organic Liquid-Glass Blossom with Snell refraction, swirling cobalt/cyan pools, and centered rounded Skydive arrow reactive to speech & working states.
  - `ParachuteCanopy.metal`: 7-cell 3D ram-air silk parachute canopy & suspension lines for Twilight-Sky Onboarding.
  - `DockMotionBlur.metal`: 21-tap directional Gaussian shutter blur shader.
  - `ReceiptPaper.metal`: 3D folding/creased thermal receipt mesh with serrated tear edges and ink texture projection for interactive Onboarding practice.
- Three-state minimal macOS 26/27 Liquid Glass Composer (`orb`, `collapsed`, `expanded`) with top-anchored auto-height `LauncherPanel`, Activity Platter stack (`GuardianCard`, `ClickPausePill`, `QueuedTasksPlatter`, notices, assistant reply), Menu Bar, 5-tab native grouped Settings, Session Inspector with AVAS latency timings, SQLite3 Memory & Notes editor with one-click resume, and Twilight-Sky Onboarding.
- **Local Qwen3-ASR Voice Mode** (`LocalQwenASRClient`, `WAVAudioEncoder`, `VoiceUtteranceAccumulator` with 350ms pre-roll & trailing silence commit, optional `LocalVoiceSpeaker` with barge-in interrupt) so non-realtime models like `gemini-4-hydrogen` and OpenRouter `:free` support 100% free local voice control.
- **Two-Layer Safety Guardian**: 0ms deterministic Layer 1 (`SafetyGuardian`) + Layer 2 Semantic AI Decision Model (`GuardianDecisionClient`, default `gemini-4-auto` on local gateway) auditing mutating actions for prompt injection, irreversible side effects, credential exposure, and goal misalignment.
- **Full-screen Overlay & Ink Upgrades**: native `NSGlassEffectView` platters, 60fps animated `InkMotion` playback with glowing `InkCursor` nib, ink `selection` copy/cut/paste, and per-annotation hover-revealed clickable `GlassCloseSurface` (`×`).
- **Multi-Display Thumbnail Strip** (`MultiDisplayComposer`) compositing secondary display thumbnails along the bottom with a red active-mouse outline and `switch_display` / thumbnail-click switching.
- **Multi-Task Priority Queue & Crash Recovery** in SQLite (`TaskStore`): queues new prompts while working, auto-promotes FIFO on completion, and recovers interrupted `.active` tasks to `.paused` on startup.
- **Persistent Local Code Signing** (`scripts/setup_local_signing_cert.sh` + updated `scripts/bundle_app.sh --install`): certificate-anchored Designated Requirement eliminating macOS TCC permission resets across rebuilds, with atomic installation to `~/Applications/Skydive.app`.
- **Interactive Onboarding Keyboard & 5-Exercise Practice Lab**: live reactive Mac keyboard visualizer (`OnboardingKeyboardView`), plus 5 interactive mini-app practice exercises (`OnboardingExpenseForm` paired live with 3D `ReceiptPaper`, `OnboardingCalendar`, `OnboardingDuplicates`, `OnboardingPoster`, `OnboardingPodcast`) also accessible standalone via Menu Bar → **Practice Lab…** (`⌘P`).
- **Composer Flight Physics, Dynamic Dock Tile & Comet Cursor**: horizontal magnetic drag-and-snap (`Left`/`Center`/`Right`), vertical swipe collapse/expand, `TitleShimmer` metallic sheen on active task titles, submit recoil pulse, `GlassDockTileController`, and velocity-angled smear/comet-trail `SkydiveCursorMotion` with idle timer auto-stop.
- **Session Inspector & Diagnostics Suite**: 3-tab Inspector (`Event Stream`, `Context Window`, `Latency & Health`) with inline clickable screenshot thumbnails, `SlowConnectionDetector`, Avg/P95 AVAS latency cards, one-click Session ID copy, and secret-redacted JSON/JSONL diagnostics export (`SessionDiagnosticsExporter`).
- **Live Wallpaper Appearance Preview, `BlossomMotion` Physics, `PeriodSubstitutionGuard` & `PromptMetadata`**: live desktop wallpaper preview card in Settings → Appearance, pointer-reactive `BlossomMotion` with continuous swirl phase, runtime code-signing introspection in Settings → General, cross-chunk double-space period guard in `DesktopInput`, and structured `<turn_metadata>` injection per vision turn.
