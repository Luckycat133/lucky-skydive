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
- [x] macOS SwiftPM CI (`macos-15` Xcode 16 + local Xcode 26/27 compatibility, 100+ unit tests)

---

## Active Co-Creation Tracks

### 1. Model Compatibility & Benchmarks (`model-compat`)
- [ ] Expand [MODEL_COMBOS.md](MODEL_COMBOS.md) with community-tested setups (Ollama Qwen2.5-VL / Qwen3-VL / Gemma-4, LM Studio, llama.cpp, vLLM, Claude, Gemini, GPT)
- [ ] Per-model preset hints (recommended capture resolution, JPEG quality, tool-emulation toggle, default latency thresholds)
- [ ] Automated offline golden-fixture harness testing tool-call parsing across diverse OSS model response quirks

### 2. Visual Grounding & Desktop Precision (`ui-liquid-glass`)
- [x] `inspect_region` Retina zoom crop + compact `[rN]` AX element index
- [ ] Multi-display thumbnail peek & explicit display switching UX
- [ ] Richer drag-and-drop / clipboard image & file attachment pipeline with text-only model fallback
- [ ] Optional multi-task queue platter & conversation history drawer

### 3. Voice & Full-Duplex Ergonomics (`voice-duplex`)
- [ ] Additional local ASR backends (e.g., `whisper.cpp` HTTP server, Apple `SFSpeechRecognizer` offline fallback)
- [ ] Pluggable local TTS backends (Kokoro / Piper / Edge-free native voices) alongside macOS `AVSpeechSynthesizer`
- [ ] Configurable push-to-talk vs. hands-free VAD sensitivity slider in Settings

### 4. Safety, Diagnostics & Packaging (`safety-guardian`)
- [x] `scripts/doctor.sh` secret-free environment & endpoint self-check CLI
- [x] Inline `Retry` and `Switch Model & Retry` failure recovery in Composer
- [ ] Target-region thumbnail preview inside `SafetyGuardian` approval cards
- [ ] Signed DMG / Homebrew Cask packaging guide for first tagged release (`v0.1.0` → `v0.2.0`)

---

## Good First Issues for Contributors

1. **Test a new local or free model combo**: Run `./scripts/doctor.sh`, test your model in Lucky Skydive, and submit a **Model Compatibility Report** issue or a PR updating [docs/MODEL_COMBOS.md](MODEL_COMBOS.md).
2. **Add a parser edge-case unit test**: Found a local model that wraps `<tool_call>` JSON in slightly unusual XML/Markdown? Add a fixture to `Tests/SkydiveCoreTests/` and harden `ModelCapabilityEmulator.swift`.
3. **Improve localization or accessibility labels**: Audit VoiceOver / AX labels in `Sources/Skydive/UI/`.
4. **Add a new local ASR/TTS adapter**: Follow the architecture in [docs/ARCHITECTURE.md](ARCHITECTURE.md) and open a focused PR.
