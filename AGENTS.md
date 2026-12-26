# Skydive (Open-Source Native macOS Recreation)

基于 REA (`morluto/rea`) 对 macOS 原生 `Skydive.app` 架构逆向分析后独立复刻的原生 Swift / AppKit / SwiftUI / Metal 桌面实时语音与屏幕控制 Agent 应用（BYOK / 本地模型兼容）。

## 模块划分

- `Sources/SkydiveSupport`: 全局热键 (`CarbonHotKey`)、XPC 协议 (`SkydiveShortcutAgent` / `SkydiveShortcutClient`)、时间戳与 AVAS 延迟遥测、统一错误类型。
- `Sources/SkyPermissions`: macOS Screen Recording、Accessibility、Microphone、Automation 权限检测、实时轮询与引导面板。
- `Sources/AccessibilitySupport`: `AXUIElement` 树采集、裁剪/扁平化变换、差分计算、焦点窗口与选中文本追踪、Secure Input 检测。
- `Sources/DesktopCapture`: `ScreenCaptureKit` 实时画面采集与多屏缩略图合成、帧节律控制、`SetOfMarksAnnotator`、`VisualTextSnapper`、`AVAudioEngine` 48kHz/16kHz 麦克风采集、`LocalQwenASRClient` / `AppleOfflineSpeechRecognizer` 离线语音识别、语音频谱包络测量、本地 `AVAssetWriter` 会话录制。
- `Sources/DesktopControl`: Skydive 完整动作模型与行指令/JSON 解析器、`CGEvent` 平滑光标/键盘/系统热键执行引擎、点击前确认 (`ClickPacing`)、全屏透明矢量与 Liquid Glass 标注叠层 (`DesktopDrawingOverlay`)、栅格墨迹播放 (`RasterInkSurface` / `InkMotion`)、独立动态 Agent 光标 (`SkydiveCursorOverlay`)。
- `Sources/SkydiveTransceiver`: 多后端实时/流式引擎协议（OpenAI Realtime WebSocket、OpenAI 兼容 Vision/Chat、Gemini Live WebSocket、Anthropic Messages）、`ModelCatalogClient` / `ModelCapabilityEmulator`、`ConversationHistoryManager`、`FastLineCommandProtocol`、`SteeringMailbox`、`SessionDiagnosticsCore` / `SessionOrchestration`、Skydive 系统提示词、高危操作安全守卫 (`SafetyGuardian`)、SQLite 任务与长期记忆存储 (`TaskStore` / `AdaptiveMemoryStore`: `memory.md` / `preferences.md` / `task<N>/notes.md`)。
- `Sources/Skydive`: 主应用入口 (`SkydiveApp.swift`)、Blossom Liquid Glass Metal 着色器与视图、三态悬浮玻璃指令栏 (`GlassComposer` / `LauncherPanel`)、活动胶囊栈 (`ActivityPlatter` / `GuardianCard` / `ClickPausePill`)、`GlassMicrophoneWaveform`、全局物理输入监控与双击 `Escape` 急停 (`PhysicalInputMonitor`)、焦点归还与切换 (`BorrowedFocusController` / `MacAppFocusController`)、菜单栏、五页设置中心、实时通信日志与延迟检视器 (`WebSocketLogWindow`)、记忆笔记浏览器 (`SkydiveNotesWindow`)、引导向导与扩展模块（详见 `docs/ARCHITECTURE.md`）。
- `Sources/SkydiveHelper`: 后台常驻 LaunchAgent，通过 XPC 维护全局唤醒快捷键并在主程序未运行时按需拉起。

## 约定

- `Package.swift` 使用 Swift 5 语言模式搭配 Swift 6 工具链，目标平台 macOS 15+。
- 签名与权限清单位于 `Entitlements/Skydive.entitlements` 与 `Entitlements/SkydiveHelper.entitlements`（由 `scripts/bundle_app.sh` 挂载）。
- 所有敏感凭据默认通过 `0600` 权限的 `~/Library/Application Support/Skydive/credentials.json` 与环境变量回退读写，绝不硬编码私有端点或个人密钥。
- 构建与打包脚本见 `scripts/bundle_app.sh`、`scripts/package_dmg.sh`（支持 `[--build] [--version <version>]`）与 `scripts/doctor.sh`（支持 `SKYDIVE_APP_PATH`）。
