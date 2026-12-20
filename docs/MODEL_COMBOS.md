# Model Combinations & Recipes Guide

**Lucky Skydive** is model-agnostic by design. Rather than locking you into a single proprietary realtime server, Skydive emulates OpenAI-exclusive features in client code (`ModelCapabilityEmulator`, simulated full-duplex voice with `LocalQwenASRClient` + `LocalVoiceSpeaker`, and local multi-turn `ConversationHistoryManager`) so **any** multimodal LLM can see your screen, speak back with barge-in interruption, annotate overlays, and control macOS safely.

## Quick Comparison Matrix

| Combination | Cost | Voice Mode | Typical Turn Latency | Best For |
| --- | --- | --- | --- | --- |
| **Local MLX / Ollama Vision + Local Qwen3-ASR** | **$0 (100% offline)** | Simulated Full-Duplex (Qwen3-ASR + macOS TTS barge-in) | `15–35 s` (35B MLX) / `6–15 s` (7B–14B) | Full privacy, zero cloud quota limits, offline Mac control |
| **OpenRouter `:free` Vision + Local Qwen3-ASR** | **$0 (daily free quota)** | Simulated Full-Duplex (Qwen3-ASR + macOS TTS barge-in) | `4–12 s` | Free cloud vision without local GPU RAM usage |
| **OpenAI-Compatible Gateway / Proxy + Local Qwen3-ASR** | Free / BYOK | Simulated Full-Duplex | `5–12 s` | Fast cloud reasoning + custom model catalogs (`/v1/models`) |
| **Anthropic Claude (`claude-sonnet-4` / `3.5-sonnet`) + Local Qwen3-ASR** | BYOK | Simulated Full-Duplex | `4–10 s` | High-precision multi-step computer use & extended thinking |
| **OpenAI Realtime API (`gpt-realtime`)** | BYOK | **Native Full-Duplex WebSocket** | `< 1.5 s` audio / `2–4 s` tools | Lowest-latency live voice + vision conversation |
| **Google Gemini Live API (`BidiGenerateContent`)** | BYOK | **Native Full-Duplex WebSocket** | `< 1.5 s` audio / `2–4 s` tools | Native multimodal live voice + batched `functionResponses` |

---

## Recipe 1: 100% Free & Offline Apple Silicon Stack

Run everything locally with zero API keys and zero cloud cost:

1. **Vision + Control LLM**: Start any local OpenAI-compatible multimodal server (e.g. Ollama `http://127.0.0.1:11434/v1`, LM Studio `http://127.0.0.1:1234/v1`, or MLX server):
   - Recommended models: `qwen4-35b-a3b`, `qwen2.5-vl`, `gemma-4` vision variants, or any OpenAI-compatible VLM.
   - Skydive honors your exact capture resolution and JPEG quality configured in **Settings → Models** without silently downscaling, automatically switches Gemini & Qwen-VL families to their native `NORM1000` (`0..1000`) coordinate space, and applies relaxed `.localModel` latency thresholds (`50 s` degraded / `95 s` slow) with no artificial step or `max_tokens` caps.
   - For small sidebar/toolbar buttons, models can emit `click X Y "label"` (or `click_mouse(target_text:)`) for 0 ms AX + ~125 ms local-crop Apple Vision OCR snapping, or invoke `inspect_region(x, y, width, height)` for a 1:1 Retina crop + `[rN]` Accessibility index.
2. **Local or Cloud Voice (Generic OpenAI-Compatible STT)**:
   - Configure any OpenAI-compatible `/v1/audio/transcriptions` server in **Settings → Voice** (local `qwen-asr`, `whisper.cpp`, OpenAI Whisper, etc., with custom model name and optional API key) or fall back automatically to Apple on-device speech recognition.
   - Enable **Speak replies locally** in **Settings → Voice**. Skydive streams sentences live as they arrive, selects a matching macOS Chinese/English/Japanese/Korean voice, and applies acoustic energy + hallucination + echo-guard filtering so you can talk while tasks run without false triggers.
3. **Layer-2 Safety Guardian**:
   - Point **Settings → General → Safety Guardian** to a small fast local model (or choose `Rules Only` for 0 ms deterministic Layer-1 safety if RAM is tight).

---

## Recipe 2: Zero-Cost Cloud Vision (OpenRouter `:free` + Local Qwen3-ASR)

1. Create a free API key at [openrouter.ai](https://openrouter.ai) and paste it in **Settings → Providers** for an `openrouter/*:free` profile:
   - `nvidia/nemotron-3.5-super-vl:free`
   - `google/gemma-4-31b-it:free`
   - `nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free`
2. **Built-in `:free` protections**:
   - Skydive automatically retries transient `429`/`502`/`503` blips and fails over **strictly within `:free` vision slugs** — never silently escalating to paid models.
   - If your OpenRouter account reaches its account-wide daily free quota (`free-models-per-day`), Skydive detects it immediately, skips redundant retries, shows the local reset time (`resets at HH:MM`), and prompts you to switch to a local profile.
   - If a `:free` endpoint rejects native JSON `tools` with HTTP `400`/`404`/`422`, `ModelCapabilityEmulator` automatically switches to **Prompt-Injected Tool Emulation** (`<tool_call>` / ` ```skydive ` DSL) so the model still controls macOS cleanly.

---

## Recipe 3: BYOK Flagship (OpenAI Realtime / Gemini Live / Anthropic Claude)

- **OpenAI Realtime GA**: Select provider `OpenAI Realtime`, enter your OpenAI API key, and click the microphone button for native bidirectional 24 kHz PCM16 audio + throttled `input_image` frames + FIFO tool execution.
- **Google Gemini Live**: Select provider `Gemini Live`, enter your Gemini API key, and speak directly over `BidiGenerateContent` WebSocket with batched `functionResponses`.
- **Anthropic Claude**: Select provider `Anthropic`, enter your Anthropic API key (`claude-sonnet-4` gets native extended `thinking`; `claude-3-5-sonnet` automatically omits unsupported `thinking` and uses software-emulated reasoning guidance).

---

## How Client-Side Emulation Bridges Model Gaps

| Feature | Native OpenAI / Skydive | Lucky Skydive Emulation for Any Model |
| --- | --- | --- |
| Live bidirectional voice & barge-in | WebRTC / Realtime WebSocket | `DesktopAudioEngine` + `LocalQwenASRClient` + echo-guarded `MicrophoneMeter` + language-aware `LocalVoiceSpeaker` + instant mid-batch steering interruption |
| Native JSON `tools` schema | Required by server | Auto-fallback to `<tool_call>` + ` ```skydive ` DSL when upstream returns 400/404/422 tool-unsupported |
| `reasoning_effort` / `thinking` | Wire parameter | Calibrated prompt-level `<think>` guidance + clean `<think>` extraction to Session Inspector |
| Coordinate conventions | Exact picture pixels | Automatic `NORM1000` (`0..1000`) coordinate space for Gemini/Qwen-VL, `[0..1]` adaptation, plus `VisualTextSnapper` 0 ms AX + ~125 ms local-crop Apple Vision OCR text-center snapping |
| Multi-turn stateful thread | Server session | Local `VisionTurnClient` + `ConversationHistoryManager` with single-live-frame pruning, dangling `tool_call_id` repair, Anthropic strict role alternation, and `defer`-guaranteed rollback |
| App switching across macOS Spaces | OS/accessibility heuristics | Native `focus_app` tool matching display name & bundle ID (e.g., `Codex` → `com.openai.codex`) + `BorrowedFocusController` focus return |
| Fine-grained UI precision on 4K/5K | Full-res server vision | `inspect_region` Retina crop + compact `[rN]` `IndexedElementTable` + one-click **Retry / Switch Model & Retry** failure recovery |
| Mid-inference voice/text steering | Realtime stream interrupt | Unified `SteeringMailbox` coalescing text/voice interjections with `queueReminder` into the next turn boundary |

---

## Share Your Working Combo!

Tested a great local MLX, Ollama, vLLM, or cloud model combination? Open a **Model Compatibility Report** issue or submit a PR adding your recipe to this guide!
