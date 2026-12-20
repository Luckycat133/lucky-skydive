# Lucky Skydive

[English](README.md) | **简体中文**

**面向 macOS 的原生 Liquid Glass 桌面智能体（洁净室开源复刻）** — 支持自由接入任意云端/本地模型（BYOK & Local-First），集视觉桌面操作、屏幕批注、拟双工语音对话、借用焦点归还与双层安全守卫于一身。

[![macOS SwiftPM CI](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml/badge.svg)](https://github.com/Luckycat133/lucky-skydive/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **独立开源声明**：本项目为独立的洁净室开源实现，与 Apple 或 OpenAI 无关联，不包含任何闭源二进制或专有素材。详见 [DISCLAIMER.md](DISCLAIMER.md)。

---

## 核心特性

- **三层零漂移点击定位（`NORM1000` + `VisualTextSnapper`）**
  - Gemini / Qwen-VL 系列自动切换原生 `0..1000` 归一化坐标系与对应 `100..900` 边沿标尺，彻底消除 16:9 宽屏纵向漂移。
  - 支持带文字目标的点击指令（`click X Y "按钮文字"` / `click_mouse(target_text:)`）：优先 **0 ms** 匹配多窗口辅助功能节点（已为 Electron 开启 `AXManualAccessibility`），未命中时用后台预热的局部裁剪 Apple Vision OCR（约 **125 ms**，含子串边界框提取）精准吸附到按钮文字中心。
- **快慢双脑分层 Harness、原生宏动作与无死板上限的执行循环**
  - 可选流式行指令模式（`fast_line_stream`）+ `FastSidecarRouter`（单步/复杂任务自动路由、后续轮次动态思考降档、低延迟旁路模型门禁）+ `WorkflowSkillStore`（高频确定性轨迹自动编译成 0 轮本地宏技能）。
  - 高层原生动作与执行期校验：`type_into`（文字吸附点击 + 焦点等待 + UTF-16 安全分段输入）、`invoke_menu`（0 ms 中英双语 `AXMenuBar` 原生菜单执行）、`focus_app` 窗口激活轮询断言、每步结构化 `AXStateDelta` 增量状态、点击点周围 `160×160` 局部 ROI 校验与连续 2 次无变化自动放大纠偏；已移除 25 步硬上限、`max_tokens: 1200` 截断与暗中降分辨率覆盖（**150/150** 单元测试）。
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
- macOS 14+（推荐 Apple Silicon；macOS 26+ 解锁原生 Liquid Glass）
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

> **签名提示**：为避免每次重新打包后 macOS 重复要求授予辅助功能 / 录屏权限，建议在「钥匙串访问」创建一张本地代码签名证书并通过环境变量 `SKYDIVE_SIGN_IDENTITY` 传入 `bundle_app.sh`。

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
