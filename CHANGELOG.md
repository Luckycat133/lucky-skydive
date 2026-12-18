# Changelog

All notable changes to this project will be documented in this file.

## [0.1.0] - 2026-12-18

### Added
- Initial standalone native macOS Swift/SwiftUI/AppKit/Metal recreation of Skydive across 8 modular SwiftPM targets (`SkydiveSupport`, `SkyPermissions`, `AccessibilitySupport`, `DesktopCapture`, `DesktopControl`, `SkydiveTransceiver`, `Skydive`, `SkydiveHelper`).
- Metal Liquid-Glass Blossom shader (`BlossomSurface.metal`) reactive to real-time microphone speech envelopes and agent execution states.
- Three-state floating Glass Composer (`orb`, `collapsed`, `expanded`), Activity Platter stack (`GuardianCard`, `ClickPausePill`, notices, assistant reply), Menu Bar, 5-tab Settings, Session Inspector with AVAS latency timings, SQLite3 Memory & Notes editor, and guided Onboarding.
- `ScreenCaptureKit` live capture & snapshots, `AVAudioEngine` bidirectional PCM16 voice capture/playback, and optional local MP4 session recording.
- `DesktopControl` CUA executor with 600pt logarithmic cursor speed presets, symbolic hotkeys, full-screen transparent vector/Liquid-Glass/ink overlays, animated agent cursor ripples, and global `PhysicalInputMonitor` (instant user takeover + double-`Escape` hard stop).
- Multi-provider BYOK & local model support: OpenAI Realtime WebSocket, Google Gemini Live WebSocket, OpenAI-compatible Vision/Chat (OpenAI / OpenRouter / Ollama / LM Studio), and Anthropic Claude.
- Packaging script (`scripts/bundle_app.sh`) and entitlements for `Skydive.app` + embedded `SkydiveHelper.app`.
