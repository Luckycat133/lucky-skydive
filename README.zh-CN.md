# Lucky Skydive

[English](README.md) | **简体中文**

**面向 macOS 的原生 Liquid Glass 桌面智能体（洁净室开源复刻）** — 支持自由接入任意云端/本地模型（BYOK & Local-First），集视觉桌面操作、屏幕批注、拟双工语音对话、借用焦点归还与双层安全守卫于一身。

[![macOS SwiftPM CI](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml/badge.svg)](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **独立开源声明**：本项目为独立的洁净室开源实现，与 Apple 或 OpenAI 无关联，不包含任何闭源二进制或专有素材。详见 [DISCLAIMER.md](DISCLAIMER.md)。

---

## 核心特性

- **原生 macOS 液态玻璃交互（跨版本兼容）**
  - macOS 26 / 27 自动启用原生 `NSGlassEffectView` / `.glassEffect(...)`；macOS 14 / 15 与 Xcode 16 自动平滑降级至 `NSVisualEffectView` + `.regularMaterial`。
  - 顶部悬浮胶囊、实时五柱麦克风声波、点击/批注透明覆层、一键复制回复与异常内联恢复（**Retry** / **Switch Model & Retry**）。
- **广泛的模型兼容与软件级特性模拟**
  - 原生支持 **OpenAI 兼容接口**（OpenRouter、Ollama、LM Studio、MLX、vLLM、各类本地网关）、**Anthropic Messages**、以及 **OpenAI Realtime WebSocket**。
  - **自动降级兼容**：遇到不支持原生 `tools` 的接口自动切换提示词 `<tool_call>` 工具调用；支持 `<think>` 推理强度提示词模拟、`[0..1]` 归一化坐标自适应，以及账号级配额耗尽（HTTP 429）快速失败并提示重置时间。
  - **局部高清放大镜（`inspect_region`）+ 紧凑 AX 元素索引**：即使本地或免费视觉模型在 `1024px` 缩略图下看不清小按钮，也能按区域 1:1 裁剪 Retina 画面并附带 `[rN]` 无障碍控件坐标精准点击。
- **拟双工语音与中途纠偏**
  - 对接本地 `qwen-asr` 语音转写 + macOS 多语种语音播报（自动匹配中/英/日/韩系统音色）+ `2.4×` 回声门限防自激打断。
  - 支持任务执行中随时语音或打字纠偏（`SteeringMailbox` 合并注入下一轮），以及随时切入队列等待。
- **原生桌面控制与安全守卫**
  - 支持点击、输入、快捷键、滚动、原生应用聚焦（`focus_app`）、桌面图形/文字批注与 **借用焦点自动归还**（唤醒提交后自动把焦点还给上一个应用）。
  - 双层 `SafetyGuardian` 安全拦截 + **连按两次 `Escape` 硬件级紧急停止**。

---

## 快速开始

### 环境要求
- macOS 15+（推荐 Apple Silicon；macOS 26+ 解锁原生 Liquid Glass）
- Xcode 16+ / Swift 6.1+（或 Xcode 26+ / Swift 6.2+）

### 1. 环境自检（推荐）
```bash
git clone https://github.com/Luckycat133/lucky-skydive.git
cd lucky-skydive
./scripts/doctor.sh
```

### 2. 编译、测试并安装到 `~/Applications/Skydive.app`
```bash
swift test
./scripts/bundle_app.sh --install
open ~/Applications/Skydive.app
```

> **签名提示**：为避免每次重新打包后 macOS 重复要求授予辅助功能 / 录屏权限，建议先运行 `./scripts/setup_local_signing_cert.sh` 创建本地签名证书；`bundle_app.sh` 默认 `auto` 会自动发现该证书，也可通过 `--sign <identity>` 或环境变量 `SKYDIVE_SIGN_IDENTITY` 显式指定。

### 3. 授予 macOS 权限
首次运行请在「系统设置 → 隐私与安全性」中开启：
- **辅助功能（Accessibility）** — 读取控件树与执行键鼠操作
- **录屏与系统录音（Screen Recording）** — 截取桌面视觉画面
- **麦克风（Microphone）** — 语音对话与中途语音纠偏

---

## 推荐模型组合

详见完整实测指南：[docs/MODEL_COMBOS.md](docs/MODEL_COMBOS.md)

| 场景 | 视觉 / 规划模型 | 语音转写 (ASR) | 实测体验说明 |
| :--- | :--- | :--- | :--- |
| **高性价比云端** | OpenAI / Claude / Gemini 兼容端点 | 本地 `qwen-asr` 或 Realtime | 响应快、工具调用稳定，推荐搭配 `1280px` 截图 |
| **100% 本地离线（Apple Silicon）** | 本地 MLX / Ollama / LM Studio 视觉模型（如 Qwen3/4-VL、Gemma-4） | 本地 `qwen-asr` | 自动启用 `1024px / 0.62` JPEG 压缩与 `50s/95s` 宽松慢连接阈值，实测提速约 1.8× |
| **零成本云端免费额度** | OpenRouter `:free` 视觉模型 + 本地兜底 | 本地 `qwen-asr` | 触达每日配额时快速失败并给出重置时刻，可在浮窗一键切换至本地模型重试 |

---

## 社区共创与文档导航

- 架构设计：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- 模型组合与实测参数：[docs/MODEL_COMBOS.md](docs/MODEL_COMBOS.md)
- 共创路线图与新手任务：[docs/ROADMAP.md](docs/ROADMAP.md)
- 常见问题与排障手册：[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
- 贡献指南：[CONTRIBUTING.md](CONTRIBUTING.md)
- 安全策略与隐私规范：[SECURITY.md](SECURITY.md)
- 行为准则：[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- 更新日志：[CHANGELOG.md](CHANGELOG.md)

欢迎在 [GitHub Discussions](https://github.com/Luckycat133/lucky-skydive/discussions) 分享你的本地/云端模型组合实测数据，或提交 Issue / PR 一起打磨！
