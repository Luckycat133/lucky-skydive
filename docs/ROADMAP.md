# Lucky Skydive Co-Creation Roadmap

Welcome contributors! Lucky Skydive is built to be an open, vendor-neutral macOS desktop agent that feels native on macOS Liquid Glass while working seamlessly with **any** cloud or local vision/voice model.

This roadmap tracks our clean-room feature parity, cross-model compatibility goals, and **Good First Issue** entry points.

---

## Current Baseline (`v0.1.0`)

- [x] Floating Liquid Glass Composer (`NSGlassEffectView` on macOS 26/27 + `NSVisualEffectView` fallback on macOS 14–15)
- [x] Multi-backend BYOK & Local Transport (OpenAI-compatible, Anthropic Messages, OpenAI Realtime WebSocket, Ollama / LM Studio / MLX / vLLM)
- [x] Automatic Protocol Emulation (`<tool_call>` prompt fallback, `<think>` effort emulation, `[0..1]` coordinate adaptation, daily-quota fast-fail)
- [x] Simulated Full-Duplex Voice (local `qwen-asr` + `LocalVoiceSpeaker` multi-language TTS + `2.4×` echo-guarded barge-in + mid-run voice steering)
- [x] Native macOS Desktop Control (`click`, `type_text`, `hotkey`, `scroll`, `focus_app`, `inspect_region` Retina crop + AX ref indexing, on-screen annotations)
- [x] Borrowed Focus Return (`BorrowedFocusController`), Double-`Escape` Hardware Emergency Stop, and Two-Layer `SafetyGuardian`
- [x] macOS SwiftPM CI (`macos-15` Xcode 16 + local Xcode 26/27 compatibility, **143/143** unit tests)
- [x] Zero-Drift Click Grounding (`NORM1000` auto-selected for Gemini/Qwen-VL + `VisualTextSnapper` 0 ms AX & ~125 ms pre-warmed local-crop Apple Vision OCR)
- [x] Fast Line-Command Streaming Harness (`fast_line_stream`) + true OpenAI SSE + live clause-by-clause TTS + uncapped autonomous loop
- [x] Full Multi-Language UI & Menus (`English`, `简体中文`, `日本語`, `한국어`) + Sky-style Settings + generic OpenAI-compatible STT (`/v1/audio/transcriptions`)

---

## Active Co-Creation Tracks

### 1. Model Compatibility & Benchmarks (`model-compat`)
- [x] Per-model preset catalog (`ModelPresetCatalog` + Settings → Providers **Add Preset…** for Ollama, LM Studio, MLX/vLLM, OpenRouter `:free`, Claude, OpenAI Realtime, Gemini Live)
- [x] Automated offline golden-fixture harness testing OSS tool-call parsing quirks (`<tool_call>`, `<function_call>`, `[TOOL_CALL]`, nested JSON fences, trailing commas, stringified `arguments`, `parameters` alias)
- [ ] Expand [MODEL_COMBOS.md](MODEL_COMBOS.md) with additional community-tested hardware & model reports

### 2. Visual Grounding & Desktop Precision (`ui-liquid-glass`)
- [x] `inspect_region` Retina zoom crop + compact `[rN]` AX element index
- [x] Drag-and-drop / clipboard image & file attachment pipeline with automatic text-only model degradation markers (`formatAttachmentsForTextOnlyModel`)
- [x] Conversation History & Multi-Task Queue window (`ConversationHistoryView`: Run Next, Resume, Cancel, Copy, Reuse Prompt)
- [ ] Multi-display thumbnail peek & explicit display switching UX

### 3. Voice & Full-Duplex Ergonomics (`voice-duplex`)
- [x] Apple on-device `SFSpeechRecognizer` offline fallback (`AppleOfflineSpeechRecognizer`) when local Qwen3-ASR is unavailable
- [x] Configurable VAD sensitivity threshold and silence commit window sliders in **Settings → Voice**, plus acoustic energy & silence-hallucination gates
- [x] Generic OpenAI-compatible `/v1/audio/transcriptions` STT support (works with `qwen-asr`, `whisper.cpp` HTTP server, Whisper API, etc., with custom model name & optional API key)
- [ ] Additional local TTS backends (Kokoro / Piper)

### 4. Safety, Diagnostics & Packaging (`safety-guardian`)
- [x] `scripts/doctor.sh` secret-free environment & endpoint self-check CLI
- [x] Inline `Retry` and `Switch Model & Retry` failure recovery in Composer
- [x] Target-region thumbnail preview & target app badge inside `SafetyGuardian` approval cards
- [x] Deterministic DMG packaging script (`scripts/package_dmg.sh`) with SHA-256 checksum
- [ ] Homebrew Cask & first signed tagged release (`v0.1.0` → `v0.2.0`)

---

## Good First Issues for Contributors

1. **Test a new local or free model combo**: Run `./scripts/doctor.sh`, test your model in Lucky Skydive, and submit a **Model Compatibility Report** issue or a PR updating [docs/MODEL_COMBOS.md](MODEL_COMBOS.md).
2. **Add a parser edge-case unit test**: Found a local model that wraps `<tool_call>` JSON in slightly unusual XML/Markdown? Add a fixture to `Tests/SkydiveCoreTests/` and harden `ModelCapabilityEmulator.swift`.
3. **Improve localization or accessibility labels**: Audit VoiceOver / AX labels in `Sources/Skydive/UI/`.
4. **Add a new local ASR/TTS adapter**: Follow the architecture in [docs/ARCHITECTURE.md](ARCHITECTURE.md) and open a focused PR.
