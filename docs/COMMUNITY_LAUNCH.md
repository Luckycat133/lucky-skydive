# Lucky Skydive — Community Launch Kit

Draft launch posts for `Luckycat133/lucky-skydive`. Keep claims grounded in verified repo behavior; do not publish until release artifacts and demo media are ready.

## X / Twitter (EN)

Built Lucky Skydive: an open-source, clean-room macOS desktop agent in Swift / AppKit / SwiftUI / Metal (BYOK + local-first).

- Window-scoped ScreenCaptureKit capture (shadow-free, zero-drift AX + NORM1000/OCR snapping)
- 15 core CUA tools + 3-breakpoint Anthropic caching / OpenAI sticky keys / Qwen XML tool parsing
- Dual-track "talk while working" voice + generic OpenAI-compatible STT (Qwen3-ASR / whisper.cpp)
- Double-Escape kill-switch + two-layer SafetyGuardian

Repo: https://github.com/Luckycat133/lucky-skydive

## X / Twitter (ZH)

开源了 Lucky Skydive：面向 macOS 的原生 Swift / Liquid Glass 桌面智能体（洁净室复刻，支持本地模型与 BYOK）。

- 默认单窗口无阴影截屏 + 活体 AX 句柄与 NORM1000/OCR 坐标吸附
- 15 个核心 CUA 工具 + Qwen XML 工具解析与显式 Instant 无思考模式
- 边说边干的双轨语音 + 兼容 OpenAI 接口的本地 ASR（Qwen3-ASR / whisper.cpp）
- 连按两次 Escape 急停 + 双层 SafetyGuardian

仓库：https://github.com/Luckycat133/lucky-skydive

## Reddit — r/LocalLLaMA

**Title:** Lucky Skydive – Native macOS Swift desktop/vision agent that runs with local MLX, Ollama, and Qwen3-ASR

Sharing an open-source macOS 14+/26+ Liquid Glass desktop agent built in Swift (8 SPM targets) for people testing local VLMs on Apple Silicon.

What works out of the box:
- Local MLX / Ollama / LM Studio + OpenAI-compatible `/v1/audio/transcriptions` (e.g., Qwen3-ASR, whisper.cpp) for offline voice + vision loops
- Qwen3/Qwen4 XML tool-call parsing and explicit `reasoning_effort: "none"` for Instant turns
- Window-scoped capture (`ignoreShadowsSingleWindow`) + `NORM1000` grid + local-crop Apple Vision OCR snapping
- No hardcoded step caps; `0600` local credential storage and double-Escape kill-switch

Repo: https://github.com/Luckycat133/lucky-skydive

## Reddit — r/macapps

**Title:** [Open Source] Lucky Skydive – Clean-room native macOS voice & screen-control agent with Liquid Glass UI

Lucky Skydive is a MIT-licensed Swift/AppKit/SwiftUI/Metal recreation of a Skydive-style desktop agent for macOS (with automatic fallback from macOS 26/27 Liquid Glass to macOS 14–15).

Highlights:
- Background-first AX actions + non-stealing cursor-restoring clicks, plus borrowed-focus return
- 120Hz smooth freehand drawing overlay with post-draw visual verification
- Persistent local signing cert script (`./scripts/setup_local_signing_cert.sh`) so TCC permissions survive rebuilds
- Two-layer SafetyGuardian + physical input takeover

Repo: https://github.com/Luckycat133/lucky-skydive

## Hacker News

**Title:** Show HN: Lucky Skydive – Native macOS voice + vision desktop agent in Swift

Hi HN — I've been building Lucky Skydive, an open-source Swift/AppKit/SwiftUI/Metal desktop agent for macOS with BYOK and local-model support (MLX, Ollama, OpenRouter `:free`, Anthropic, OpenAI, Gemini).

Key engineering details:
- ScreenCaptureKit window-scoped capture with shadow removal and live `AXUIElement` re-querying to reduce coordinate drift.
- Grounding via `NORM1000` coordinates, interior coordinate grids, `inspect_region` 2x crops, and `VisualTextSnapper` (AX + pre-warmed local Apple Vision OCR).
- 15 core CUA tools with prompt/KV cache hygiene (byte-static system prompt, sorted JSON keys, 3-breakpoint Anthropic ephemeral caching, rolling `8 -> 4` image pool).
- Dual-track voice companion so status checks and steering don't block ongoing actions, plus double-Escape emergency stop.

Repo: https://github.com/Luckycat133/lucky-skydive
Feedback welcome on local VLM grounding accuracy and multi-display edge cases.
