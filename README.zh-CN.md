# Lucky Skydive

[English](README.md) | **简体中文**

**面向 macOS 的原生 Liquid Glass 桌面智能体（洁净室开源复刻）** — 支持自由接入任意云端/本地模型（BYOK & Local-First），集视觉桌面操作、屏幕批注、拟双工语音对话、借用焦点归还与双层安全守卫于一身。

[![macOS SwiftPM CI](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml/badge.svg)](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **独立开源声明**：本项目为独立的洁净室开源实现，与 Apple 或 OpenAI 无关联，不包含任何闭源二进制或专有素材。详见 [DISCLAIMER.md](DISCLAIMER.md)。

---

## 核心特性

- **CUA 级单窗口优先截屏与零漂移点击定位**
  - **默认单窗口无阴影截屏**：默认仅截取当前目标应用窗口（`SCContentFilter(desktopIndependentWindow:)` + `ignoreShadowsSingleWindow = true`，彻底消除 macOS 窗口阴影偏移，并自动过滤后台透明叠层窗口）；支持 `list_windows` / `select_window` / `set_window_frame`、`capture_scope("window" | "desktop")` 按需切换全屏，以及 **2× 放大局部区域 `inspect_region` + `from_zoom` 精确坐标回映**。
  - **实时活体 `AXUIElement` 句柄与原文菜单直读**：每个 `[#id]` 保留活体 `AXUIElement`，点击前实时重查 `AXPosition`/`AXSize` 并直发 Quartz 桌面坐标（`0.0 px` 漂移）；提供 `set_value`（原生 `AXSetValue`）与 `list_menus` / `invoke_menu`（直接向模型透传应用原文菜单树，不做双语硬编码映射）。
  - **视觉坐标兜底（`NORM1000` + `VisualTextSnapper`）**：Gemini / Qwen-VL 自动使用原生 `0..1000` 坐标系，并支持 `click X Y "按钮文字"` 语义吸附（0 ms AX + 约 125 ms 预热局部 Apple Vision OCR）。
- **去过度封装的纯智能体驱动 Harness（无硬上限）**
  - 完整 27 工具 JSON 协议 + 可选流式行指令模式（`fast_line_stream`），已彻底移除替模型做决定的正则拦截、暗中切模型旁路和硬编码宏编译，所有操作交由智能体自主决策。
  - 保留 `focus_app` 窗口激活轮询断言、每步结构化 `AXStateDelta` 增量状态、`160×160` 局部 ROI 校验与 UTF-16 安全分段输入，无 25 步硬上限或暗中降质覆盖（**151/151** 单元测试）。
- **原生 macOS 液态玻璃交互与完整多语言界面**
  - macOS 26 / 27 自动启用原生 `NSGlassEffectView` / `.glassEffect(...)`；macOS 14 / 15 与 Xcode 16 自动平滑降级至 `NSVisualEffectView` + `.regularMaterial`。
  - 完整多语言覆盖（简体中文 / English / 日本語 / 한국어），包含设置页、菜单栏、右键菜单与悬浮条；Sky 风格分区设置页、一键复制回复与异常内联恢复。
- **不打断的双工语音与通用语音转写接口**
  - 支持任意 OpenAI 兼容 `/v1/audio/transcriptions` 语音转写服务（本地 Qwen3-ASR、`whisper.cpp`、云端 Whisper 等，支持可选 API Key 与自由填写模型名），外加 Apple 本地离线识别兜底。
  - 结合噪声逃逸 VAD、低能量门限、静音幻觉过滤与 `2.4×` 回声门限，做到后台执行操作的同时持续收音、不插话不误触发。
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

### 2. 编译、测试、安装或打包 DMG
```bash
swift test
./scripts/bundle_app.sh --install
open ~/Applications/Skydive.app

# 可选：生成带 SHA-256 校验码的分发 DMG
./scripts/package_dmg.sh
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
| **100% 本地离线（Apple Silicon）** | 本地 MLX / Ollama / LM Studio 视觉模型（如 Qwen3/4-VL、Gemma-4） | 任意本地 OpenAI 兼容 STT（如 `qwen-asr` / `whisper.cpp`） | 严格遵循你在设置页配置的截图分辨率与画质，无暗中降质与步数上限，搭配 `NORM1000` + 局部 OCR 吸附精准点击 |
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
