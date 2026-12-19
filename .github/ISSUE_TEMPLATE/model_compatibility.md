---
name: Model Compatibility / Combo Report
about: Share a tested local or cloud model combination or report a provider compatibility quirk
title: "[Model] "
labels: model-compat
---

## Model & Stack Details
- **Provider / Server**: (e.g., Ollama, LM Studio, MLX, OpenRouter `:free`, Anthropic, OpenAI, Custom OpenAI-compatible)
- **Model ID**: (e.g., `qwen4-35b-a3b`, `google/gemma-4-31b-it:free`)
- **Voice Stack**: (None / Local Qwen3-ASR `0.6b` or `1.7b` / Native Realtime)
- **Layer-2 Safety Guardian Model**: (Disabled / Rules Only / Model ID)

## Observed Results
- **Vision & Screenshot Reading**: (Works / Partial / Fails)
- **Tool Calling**: (Native JSON `tools` / Prompt-Emulated `<tool_call>` fallback / Failed)
- **Reasoning Effort / `<think>` handling**:
- **Typical Turn Latency**: (e.g., `8s` on M4 Max)

## Error Payload or Notes (Redacted)
Paste any sanitized HTTP error or suggestions for `ModelCapabilityEmulator` / `docs/MODEL_COMBOS.md`.

## Environment Doctor Output
Run `./scripts/doctor.sh` (secret-free) and paste the output below:
```text

```
