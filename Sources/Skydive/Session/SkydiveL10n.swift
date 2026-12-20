import Foundation

/// App-wide language preference matching macOS localization plus instant live switching.
public enum AppLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en
    case ja
    case ko

    public var id: String { rawValue }

    public var nativeDisplayName: String {
        switch self {
        case .system: return L10n.resolvedSystemLanguageCode == "zh-Hans" ? "跟随系统 (System)" : "System Default"
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    public var resolvedCode: String {
        switch self {
        case .system: return L10n.resolvedSystemLanguageCode
        default: return rawValue
        }
    }
}

/// Lightweight, zero-dependency localization table supporting English, Simplified Chinese,
/// Japanese, and Korean with live switching across Settings, HUD, Menu Bar, and Notes.
public enum L10n {
    public static var resolvedSystemLanguageCode: String {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        if preferred.hasPrefix("zh") { return "zh-Hans" }
        if preferred.hasPrefix("ja") { return "ja" }
        if preferred.hasPrefix("ko") { return "ko" }
        return "en"
    }

    public static func t(_ key: String, lang: AppLanguage) -> String {
        let code = lang.resolvedCode
        if let entry = table[key] {
            if let hit = entry[code] { return hit }
            if let en = entry["en"] { return en }
        }
        return key
    }

    private static let table: [String: [String: String]] = [
        // Settings Panes (7 Skydive-grade panes)
        "pane.general": ["en": "General", "zh-Hans": "通用", "ja": "一般", "ko": "일반"],
        "pane.voice": ["en": "Voice", "zh-Hans": "语音", "ja": "音声", "ko": "음성"],
        "pane.models": ["en": "Models", "zh-Hans": "模型", "ja": "モデル", "ko": "모델"],
        "pane.safety": ["en": "Safety", "zh-Hans": "安全", "ja": "安全性", "ko": "안전"],
        "pane.privacy": ["en": "Privacy & Capture", "zh-Hans": "隐私与采集", "ja": "プライバシーと収録", "ko": "개인정보 및 캡처"],
        "pane.appearance": ["en": "Shortcuts & Feel", "zh-Hans": "快捷键与外观", "ja": "ショートカットと外観", "ko": "단축키 및 모양"],
        "pane.diagnostics": ["en": "Diagnostics", "zh-Hans": "诊断与关于", "ja": "診断と情報", "ko": "진단 및 정보"],

        // Common buttons & alerts
        "btn.save": ["en": "Save", "zh-Hans": "保存", "ja": "保存", "ko": "저장"],
        "btn.open": ["en": "Open", "zh-Hans": "打开", "ja": "開く", "ko": "열기"],
        "btn.cancel": ["en": "Cancel", "zh-Hans": "取消", "ja": "キャンセル", "ko": "취소"],
        "btn.reset": ["en": "Reset", "zh-Hans": "清空", "ja": "リセット", "ko": "초기화"],
        "alert.resetMemory.title": ["en": "Reset Skydive's Memory?", "zh-Hans": "清空 Skydive 的记忆？", "ja": "Skydiveのメモリをリセットしますか？", "ko": "Skydive의 메모리를 초기화할까요?"],
        "alert.resetMemory.msg": [
            "en": "This permanently deletes shared notes, completed tasks, and session history on this Mac. Unfinished tasks are kept.",
            "zh-Hans": "这会永久清除本机上的共享笔记、已完成任务和历史记录。未完成的任务会保留。",
            "ja": "このMac上の共有ノート、完了済みタスク、履歴が完全に削除されます。未完了タスクは保持されます。",
            "ko": "이 Mac의 공유 메모, 완료된 작업 및 기록이 영구 삭제됩니다. 미완료 작업은 유지됩니다."
        ],

        // General pane
        "sec.language": ["en": "Language & App", "zh-Hans": "语言与应用", "ja": "言語とアプリ", "ko": "언어 및 앱"],
        "lbl.language": ["en": "Interface Language", "zh-Hans": "界面语言", "ja": "表示言語", "ko": "인터페이스 언어"],
        "lbl.showInDock": ["en": "Show Skydive in Dock (live 6-petal Blossom icon)", "zh-Hans": "在程序坞显示 Skydive（动态六瓣花图标）", "ja": "DockにSkydiveを表示（ライブアイコン）", "ko": "Dock에 Skydive 표시(라이브 아이콘)"],
        "lbl.opensWithVoice": ["en": "Start listening immediately when summoned", "zh-Hans": "呼出时直接开始语音监听", "ja": "呼び出し時にすぐ音声リスニングを開始", "ko": "호출 시 바로 음성 듣기 시작"],
        "lbl.instantCommands": ["en": "Zero-latency local shortcuts (scroll, tabs, tile, switch app)", "zh-Hans": "零延迟本地快捷指令（滚动、标签、分屏、切换应用，免调模型）", "ja": "ゼロ遅延ローカルショートカット（モデル呼び出し不要）", "ko": "초저지연 로컬 단축 명령(모델 호출 생략)"],
        "footer.instantCommands": [
            "en": "Common single-step commands execute locally in under 20 ms without waiting for a cloud or local model.",
            "zh-Hans": "常见单步指令（上下滚屏、切换/重启应用、窗口分屏、清空输入、撤销/刷新/切换标签）在 20ms 内本地直出，无需等待大模型。",
            "ja": "よく使う単一操作をモデル待機なしで20ms以内にローカル実行します。",
            "ko": "자주 쓰는 단일 동작을 모델 대기 없이 20ms 이내에 로컬 실행합니다."
        ],
        "sec.behavior": ["en": "Desktop Control Pace", "zh-Hans": "桌面操作节奏", "ja": "操作ペース", "ko": "제어 속도"],
        "lbl.cursorSpeed": ["en": "Cursor Speed", "zh-Hans": "光标移动速度", "ja": "カーソル速度", "ko": "커서 속도"],
        "lbl.preClickPause": ["en": "Pre-Click Review Pause", "zh-Hans": "点击前确认停顿", "ja": "クリック前の確認一時停止", "ko": "클릭 전 확인 일시정지"],
        "lbl.keepBelowMenuBar": ["en": "Keep synthetic cursor below menu bar", "zh-Hans": "避免虚拟光标误触顶部菜单栏", "ja": "メニューバーの下にカーソルを制限", "ko": "메뉴 막대 아래로 커서 제한"],
        "lbl.avoidDock": ["en": "Avoid Dock edges", "zh-Hans": "避开程序坞边缘", "ja": "Dockの端を避ける", "ko": "Dock 가장자리 피하기"],
        "sec.setupData": ["en": "Setup & Memory", "zh-Hans": "引导与记忆", "ja": "セットアップとメモリ", "ko": "설정 및 메모리"],
        "btn.openOnboarding": ["en": "Open Welcome & Permissions…", "zh-Hans": "打开欢迎引导与权限设置…", "ja": "ようこそと権限設定を開く…", "ko": "환영 가이드 및 권한 열기…"],
        "btn.resetMemory": ["en": "Reset Memory & Notes…", "zh-Hans": "清空记忆与笔记…", "ja": "メモリとノートをリセット…", "ko": "메모리 및 메모 초기화…"],

        // Voice pane
        "sec.voiceMode": ["en": "Full-Duplex Voice Interaction", "zh-Hans": "全双工语音交互", "ja": "全二重音声インタラクション", "ko": "전이중 음성 상호작용"],
        "footer.voiceMode": [
            "en": "Skydive keeps listening while acting in the background and never talks over you while you speak. Ask status questions anytime without interrupting the running task.",
            "zh-Hans": "Skydive 在后台执行操作时持续听你说话，且在你说话时绝不插嘴：问进度不打断干活，补充指令自动衔接，说“换/停”立刻响应。",
            "ja": "バックグラウンド操作中も常に聞き取り、発話中は絶対に割り込みません。",
            "ko": "백그라운드 작업 중에도 계속 듣고, 사용자가 말할 때 절대 끼어들지 않습니다."
        ],
        "lbl.useLocalASR": ["en": "Enable local Qwen3-ASR voice with non-realtime models", "zh-Hans": "为非实时模型启用本地 Qwen3-ASR 语音", "ja": "非リアルタイムモデルでローカルQwen3-ASRを有効化", "ko": "비실시간 모델에 로컬 Qwen3-ASR 사용"],
        "lbl.pushToTalk": ["en": "Push-to-Talk (Hold Right Option ⌥ to Speak)", "zh-Hans": "按住说话模式（按住右 Option ⌥ 说话，松手 0ms 提交）", "ja": "プッシュトゥトーク（右Option ⌥長押しで発話）", "ko": "눌러서 말하기(오른쪽 Option ⌥ 길게 누르기)"],
        "lbl.vpio": ["en": "Apple Voice Isolation & Echo Cancellation (VPIO)", "zh-Hans": "Apple 硬件语音隔离与回声消除（VPIO）", "ja": "Apple音声分離とエコーキャンセル (VPIO)", "ko": "Apple 음성 분리 및 에코 제거 (VPIO)"],
        "lbl.vadThreshold": ["en": "Near-Field Voice Threshold", "zh-Hans": "近场人声触发阈值", "ja": "近接音声しきい値", "ko": "근거리 음성 임계값"],
        "lbl.silenceCommit": ["en": "Pause Before Sending", "zh-Hans": "说完停顿提交时长", "ja": "送信前の無音待機時間", "ko": "전송 전 무음 대기 시간"],
        "lbl.wakeWord": ["en": "Wake Word Filter (Optional)", "zh-Hans": "唤醒词过滤（可选）", "ja": "ウェイクワード（任意）", "ko": "호출어 필터(선택 사항)"],
        "ph.wakeWord": ["en": "Blank = hands-free · e.g. 小天, Sky", "zh-Hans": "留空免唤醒 · 如：小天, Sky", "ja": "空欄でハンズフリー", "ko": "비워두면 핸즈프리"],
        "sec.asrBackend": ["en": "Speech Recognition Engine", "zh-Hans": "语音识别引擎", "ja": "音声認識エンジン", "ko": "음성 인식 엔진"],
        "lbl.asrURL": ["en": "Qwen3-ASR Server URL", "zh-Hans": "Qwen3-ASR 服务地址", "ja": "Qwen3-ASRサーバーURL", "ko": "Qwen3-ASR 서버 URL"],
        "lbl.asrModel": ["en": "Qwen3-ASR Model", "zh-Hans": "Qwen3-ASR 模型", "ja": "Qwen3-ASRモデル", "ko": "Qwen3-ASR 모델"],
        "lbl.asrLang": ["en": "Recognition Language", "zh-Hans": "识别语言", "ja": "認識言語", "ko": "인식 언어"],
        "opt.autoDetect": ["en": "Auto-detect", "zh-Hans": "自动识别", "ja": "自動検出", "ko": "자동 감지"],
        "lbl.appleFallback": ["en": "Fallback to Apple On-Device Speech if Qwen3-ASR is offline", "zh-Hans": "Qwen3-ASR 不可用时自动回落 Apple 端侧识别", "ja": "オフライン時にAppleオンデバイス音声へフォールバック", "ko": "오프라인 시 Apple 온디바이스 음성으로 대체"],
        "lbl.autoStartASR": ["en": "Auto-start local qwen-asr server when microphone is clicked", "zh-Hans": "点麦克风时自动拉起本地 qwen-asr 服务", "ja": "マイククリック時にローカルqwen-asrを自動起動", "ko": "마이크 클릭 시 로컬 qwen-asr 자동 시작"],
        "btn.checkASR": ["en": "Check Qwen3-ASR Status", "zh-Hans": "检测 Qwen3-ASR 状态", "ja": "ステータス確認", "ko": "상태 확인"],
        "btn.checking": ["en": "Checking…", "zh-Hans": "检测中…", "ja": "確認中…", "ko": "확인 중…"],
        "btn.startServer": ["en": "Start Server", "zh-Hans": "启动服务", "ja": "サーバー起動", "ko": "서버 시작"],
        "sec.tts": ["en": "Voice Reply (Talkback)", "zh-Hans": "语音播报（边干活边回复）", "ja": "音声応答（トークバック）", "ko": "음성 응답(토크백)"],
        "lbl.speakReplies": ["en": "Speak replies & progress while acting (never interrupts you)", "zh-Hans": "操作时语音播报进展与回复（你说话时绝不插嘴）", "ja": "操作中に進捗と応答を読み上げ（発話中は割り込まない）", "ko": "작업 중 진행 상황 음성 안내(말하는 중 끼어들지 않음)"],
        "lbl.ttsURL": ["en": "Optional Neural TTS Endpoint (/v1/audio/speech)", "zh-Hans": "可选神经 TTS 地址（OpenAI /v1/audio/speech）", "ja": "任意のニューラルTTSエンドポイント", "ko": "선택적 신경망 TTS 엔드포인트"],
        "ph.ttsURL": ["en": "Blank = macOS voice · e.g. http://127.0.0.1:8880 (Kokoro / Qwen3-TTS)", "zh-Hans": "留空用系统语音 · 例：http://127.0.0.1:8880（Kokoro / Qwen3-TTS）", "ja": "空欄でmacOS標準音声", "ko": "비워두면 macOS 기본 음성"],

        // Models pane
        "sec.profile": ["en": "Model Profile", "zh-Hans": "模型配置方案", "ja": "モデルプロファイル", "ko": "모델 프로필"],
        "lbl.activeProfile": ["en": "Active Profile", "zh-Hans": "当前主力模型", "ja": "使用中のプロファイル", "ko": "활성 프로필"],
        "btn.addPreset": ["en": "Add Preset…", "zh-Hans": "添加预设…", "ja": "プリセット追加…", "ko": "프리셋 추가…"],
        "lbl.profileName": ["en": "Profile Name", "zh-Hans": "方案名称", "ja": "プロファイル名", "ko": "프로필 이름"],
        "lbl.protocol": ["en": "Protocol", "zh-Hans": "接口协议", "ja": "プロトコル", "ko": "프로토콜"],
        "lbl.baseURL": ["en": "Base URL", "zh-Hans": "接口地址 (Base URL)", "ja": "ベースURL", "ko": "기본 URL"],
        "lbl.modelID": ["en": "Model ID", "zh-Hans": "模型 ID", "ja": "モデルID", "ko": "모델 ID"],
        "btn.refreshModels": ["en": "Refresh Models", "zh-Hans": "刷新模型", "ja": "モデル更新", "ko": "모델 새로고침"],
        "lbl.discoveredModels": ["en": "Discovered Models", "zh-Hans": "已发现模型", "ja": "検出されたモデル", "ko": "검색된 모델"],
        "lbl.voiceName": ["en": "Voice Name", "zh-Hans": "音色名称", "ja": "音声名", "ko": "음성 이름"],
        "lbl.credentials": ["en": "API Key / Credentials", "zh-Hans": "密钥凭证", "ja": "認証情報", "ko": "자격 증명"],
        "lbl.localNoKey": ["en": "Local gateway · No key required", "zh-Hans": "本地网关 · 无需密钥", "ja": "ローカルゲートウェイ・キー不要", "ko": "로컬 게이트웨이 · 키 불필요"],
        "lbl.reasoningEffort": ["en": "Thinking Effort", "zh-Hans": "思考强度", "ja": "推論の深さ", "ko": "추론 강도"],
        "lbl.maxSteps": ["en": "Max autonomous steps per turn", "zh-Hans": "单轮最大自主步数", "ja": "1ターンあたりの最大ステップ数", "ko": "턴당 최대 자율 단계"],
        "sec.visionBudget": ["en": "Vision & Grounding Quality", "zh-Hans": "视觉画面与定位精度", "ja": "視覚とグラウンディング品質", "ko": "비전 및 그라운딩 품질"],
        "lbl.maxDim": ["en": "Max Image Dimension", "zh-Hans": "截图最大边长", "ja": "最大画像サイズ", "ko": "최대 이미지 크기"],
        "lbl.jpegQuality": ["en": "JPEG Quality", "zh-Hans": "JPEG 压缩质量", "ja": "JPEG品質", "ko": "JPEG 품질"],
        "lbl.realtimeFPS": ["en": "Realtime Video FPS", "zh-Hans": "实时视频帧率", "ja": "リアルタイムFPS", "ko": "실시간 비디오 FPS"],
        "lbl.setOfMarks": ["en": "Visual Set-of-Marks [N] Badges on Model Screenshots", "zh-Hans": "为模型截图叠加 Set-of-Marks [N] 定位编号", "ja": "スクリーンショットにSet-of-Marks [N]バッジを表示", "ko": "스크린샷에 Set-of-Marks [N] 배지 표시"],
        "lbl.harnessMode": ["en": "Execution Harness", "zh-Hans": "执行模式", "ja": "実行ハーネス", "ko": "실행 하니스"],
        "opt.harnessStandard": ["en": "Standard JSON Tools", "zh-Hans": "标准 JSON 工具调用", "ja": "標準 JSON ツール", "ko": "표준 JSON 도구"],
        "opt.harnessFastLine": ["en": "Fast Line Stream (Beta)", "zh-Hans": "极速行指令流（测试版）", "ja": "高速ラインストリーム（ベータ）", "ko": "고속 라인 스트림 (베타)"],
        "footer.harnessMode": [
            "en": "Standard JSON Tools is default and most compatible. Fast Line Stream pipelines commands as SSE lines arrive for lower TTFA on OpenAI-compatible endpoints (Anthropic automatically uses Standard Tools).",
            "zh-Hans": "默认使用标准 JSON 工具调用，兼容性最佳。极速行指令流会在 SSE 逐行到达时流水线执行以降低首动作延迟（Anthropic 会自动回退为标准模式）。",
            "ja": "標準JSONツールが既定で最も互換性があります。高速ラインストリームはOpenAI互換エンドポイントでTTFAを短縮します（Anthropicは自動的に標準モードを使用）。",
            "ko": "표준 JSON 도구가 기본값이며 호환성이 가장 좋습니다. 고속 라인 스트림은 OpenAI 호환 엔드포인트에서 TTFA를 낮춥니다(Anthropic은 자동으로 표준 모드를 사용)."
        ],
        "sec.customInstructions": ["en": "Custom Instructions", "zh-Hans": "自定义指令", "ja": "カスタム指示", "ko": "사용자 지정 지침"],
        "desc.customInstructions": ["en": "Rules, preferred apps, or style preferences applied to every Skydive session.", "zh-Hans": "全局生效的规则、常用应用或风格偏好。", "ja": "すべてのセッションに適用されるルールや好み。", "ko": "모든 세션에 적용되는 규칙 및 선호 사항."],

        // Safety pane
        "sec.safetyPolicy": ["en": "Action Guardrails", "zh-Hans": "操作安全防线", "ja": "アクションガードレール", "ko": "작업 안전 가드레일"],
        "footer.safetyPolicy": [
            "en": "Layer 1 enforces 0 ms deterministic rules; Layer 2 audits risky actions with a fast decision model. Moving your mouse or typing always pauses Skydive immediately.",
            "zh-Hans": "第一层为 0ms 本地硬规则；第二层用快速决策模型审查高风险动作。任何时候你一动鼠标或敲键盘，Skydive 会立刻暂停让权。",
            "ja": "第1層は0msの決定論的ルール、第2層は高速モデルでリスク操作を審査します。マウスやキーボード操作で即座に一時停止します。",
            "ko": "1계층은 0ms 규칙, 2계층은 빠른 모델로 위험 작업을 검토합니다. 마우스나 키보드를 움직이면 즉시 일시 중지됩니다."
        ],
        "lbl.safetyStrictness": ["en": "Confirmation Policy", "zh-Hans": "确认策略", "ja": "確認ポリシー", "ko": "확인 정책"],
        "lbl.guardianEnable": ["en": "Semantic AI Decision Model (Layer-2 Guardian)", "zh-Hans": "语义安全审核模型（二层 Guardian）", "ja": "セマンティックAI安全審査モデル", "ko": "시맨틱 AI 안전 심사 모델"],
        "lbl.guardianTrigger": ["en": "Review Trigger", "zh-Hans": "审核触发时机", "ja": "審査トリガー", "ko": "심사 트리거"],
        "lbl.guardianURL": ["en": "Guardian Endpoint", "zh-Hans": "Guardian 接口地址", "ja": "Guardianエンドポイント", "ko": "Guardian 엔드포인트"],
        "lbl.guardianModel": ["en": "Guardian Model", "zh-Hans": "Guardian 模型", "ja": "Guardianモデル", "ko": "Guardian 모델"],
        "lbl.guardianVision": ["en": "Send screenshot to Guardian for visual prompt-injection check", "zh-Hans": "向 Guardian 附带截图以检测视觉提示注入", "ja": "視覚的プロンプトインジェクション検査に画像を送信", "ko": "시각적 프롬프트 인젝션 검사를 위해 스크린샷 전송"],
        "lbl.guardianFailClosed": ["en": "Fail closed (ask confirmation if Guardian is unreachable)", "zh-Hans": "审核服务离线时默认需人工确认", "ja": "Guardian到達不可時は確認を要求", "ko": "Guardian 연결 불가 시 수동 확인 요청"],
        "sec.permissions": ["en": "macOS Permissions", "zh-Hans": "macOS 系统权限", "ja": "macOS権限", "ko": "macOS 권한"],

        // Privacy & Capture pane
        "sec.capture": ["en": "Screen Capture & Privacy", "zh-Hans": "屏幕采集与隐私保护", "ja": "画面キャプチャとプライバシー", "ko": "화면 캡처 및 개인정보"],
        "lbl.captureDisplay": ["en": "Capture Display", "zh-Hans": "采集显示器", "ja": "キャプチャディスプレイ", "ko": "캡처 디스플레이"],
        "opt.followMouseDisplay": ["en": "Follow Mouse Display (Automatic)", "zh-Hans": "自动跟随鼠标所在屏幕", "ja": "マウスの画面に追従（自動）", "ko": "마우스 화면 자동 추적"],
        "lbl.maskPasswords": ["en": "Mask password & Secure Input fields before sending frames", "zh-Hans": "发送截图前自动遮黑密码框与安全输入区（SecureFieldMask）", "ja": "フレーム送信前にパスワード欄を自動マスク", "ko": "프레임 전송 전 비밀번호 입력란 자동 마스킹"],
        "lbl.multiDisplay": ["en": "Multi-display thumbnail strip", "zh-Hans": "多显示器底部缩略图条", "ja": "マルチディスプレイサムネイル", "ko": "다중 디스플레이 썸네일 바"],
        "lbl.axTree": ["en": "Include Accessibility Tree Context (AXUIElement)", "zh-Hans": "附带 macOS 辅助功能控件树（AXUIElement）", "ja": "アクセシビリティツリーを含める", "ko": "접근성 트리 컨텍스트 포함"],
        "lbl.seeOwnUI": ["en": "Let the model see Skydive’s own UI", "zh-Hans": "允许模型看到 Skydive 自身浮窗", "ja": "モデルにSkydive自身のUIを見せる", "ko": "모델이 Skydive UI를 볼 수 있게 허용"],
        "lbl.compositeCursor": ["en": "Composite cursor into captured frames", "zh-Hans": "在截图中合成鼠标光标", "ja": "キャプチャフレームにカーソルを合成", "ko": "캡처 프레임에 커서 합성"],
        "sec.recordings": ["en": "Session Recordings", "zh-Hans": "任务录屏", "ja": "セッション録画", "ko": "세션 녹화"],
        "lbl.saveRecordings": ["en": "Save task recordings (MP4)", "zh-Hans": "保存任务录屏（MP4）", "ja": "タスク録画を保存 (MP4)", "ko": "작업 녹화 저장 (MP4)"],
        "lbl.includeMic": ["en": "Include microphone audio", "zh-Hans": "录制麦克风声音", "ja": "マイク音声を含める", "ko": "마이크 오디오 포함"],
        "lbl.outputFolder": ["en": "Output Folder", "zh-Hans": "输出目录", "ja": "出力フォルダ", "ko": "출력 폴더"],

        // Shortcuts & Appearance pane
        "sec.shortcuts": ["en": "Keyboard Shortcuts", "zh-Hans": "全局快捷键", "ja": "キーボードショートカット", "ko": "키보드 단축키"],
        "footer.shortcuts": [
            "en": "Double-pressing Escape also stops Skydive immediately and releases all held keys or mouse buttons.",
            "zh-Hans": "双击 Esc 同样会立刻紧急停止 Skydive 并释放所有按键与鼠标。",
            "ja": "Escapeキーを2回押しても即座に停止し、すべてのキーとマウスを解放します。",
            "ko": "Escape 키를 두 번 눌러도 즉시 중지되고 모든 키와 마우스가 해제됩니다."
        ],
        "lbl.summonShortcut": ["en": "Show / Hide Skydive", "zh-Hans": "呼出 / 隐藏 Skydive", "ja": "Skydiveを表示 / 非表示", "ko": "Skydive 표시 / 숨기기"],
        "lbl.stopShortcut": ["en": "Emergency Stop", "zh-Hans": "紧急停止", "ja": "緊急停止", "ko": "비상 중지"],
        "lbl.symbolicHotkeys": ["en": "Enable macOS Symbolic Hotkeys", "zh-Hans": "启用 macOS 系统符号快捷键", "ja": "macOSシンボリックホットキーを有効化", "ko": "macOS 심볼릭 단축키 사용"],
        "lbl.pressShortcut": ["en": "Press shortcut… (Esc cancels)", "zh-Hans": "请按下快捷键…（Esc 取消）", "ja": "キーを入力… (Escで取消)", "ko": "단축키 입력… (Esc 취소)"],
        "sec.livePreview": ["en": "Live Preview", "zh-Hans": "实时预览", "ja": "ライブプレビュー", "ko": "실시간 미리보기"],
        "sec.appearance": ["en": "Blossom & Cursor Appearance", "zh-Hans": "浮窗花瓣与光标外观", "ja": "外観とカーソル", "ko": "모양 및 커서"],
        "lbl.cursorStyle": ["en": "Cursor Treatment", "zh-Hans": "代理光标样式", "ja": "カーソルスタイル", "ko": "커서 스타일"],
        "lbl.blossomTiming": ["en": "Blossom Voice Reactivity", "zh-Hans": "花瓣声波响应节奏", "ja": "音声リアクション速度", "ko": "음성 반응 속도"],
        "lbl.topOffset": ["en": "Launcher Top Offset", "zh-Hans": "浮窗顶部间距", "ja": "ランチャー上端オフセット", "ko": "런처 상단 여백"],
        "sec.annotations": ["en": "Screen Annotations & Ink", "zh-Hans": "屏幕标注与墨迹", "ja": "画面注釈とインク", "ko": "화면 주석 및 잉크"],
        "lbl.drawSmoothing": ["en": "Smooth on-screen drawings", "zh-Hans": "平滑屏幕标注线条", "ja": "画面注釈のスムージング", "ko": "화면 주석 부드럽게"],
        "lbl.drawSpeed": ["en": "Drawing Playback Speed", "zh-Hans": "标注绘制速度", "ja": "描画再生速度", "ko": "그리기 재생 속도"],

        // Diagnostics pane
        "sec.diagnostics": ["en": "Runtime & Code Signature", "zh-Hans": "运行环境与代码签名", "ja": "ランタイムとコード署名", "ko": "런타임 및 코드 서명"],
        "lbl.devMenu": ["en": "Show Developer Inspector in Menu Bar", "zh-Hans": "在菜单栏显示开发者调试日志", "ja": "メニューバーに開発者ログを表示", "ko": "메뉴 막대에 개발자 로그 표시"],
        "lbl.bundleID": ["en": "Bundle Identifier", "zh-Hans": "应用包 ID", "ja": "バンドルID", "ko": "번들 ID"],
        "lbl.codeSignature": ["en": "Code Signature", "zh-Hans": "代码签名", "ja": "コード署名", "ko": "코드 서명"],
        "lbl.version": ["en": "Version", "zh-Hans": "版本", "ja": "バージョン", "ko": "버전"],
        "lbl.helperAgent": ["en": "Helper LaunchAgent", "zh-Hans": "后台助手服务", "ja": "ヘルパーLaunchAgent", "ko": "헬퍼 LaunchAgent"],
        "lbl.runningFrom": ["en": "Running From", "zh-Hans": "当前运行路径", "ja": "実行パス", "ko": "실행 경로"],

        // Localized enum option labels
        "opt.cursor.deliberate": ["en": "Deliberate", "zh-Hans": "稳健", "ja": "慎重", "ko": "신중"],
        "opt.cursor.balanced": ["en": "Balanced", "zh-Hans": "均衡", "ja": "バランス", "ko": "균형"],
        "opt.cursor.fast": ["en": "Fast", "zh-Hans": "快速", "ja": "高速", "ko": "빠름"],
        "opt.safety.off": ["en": "Off (Auto-Execute)", "zh-Hans": "关闭（自动执行）", "ja": "オフ（自動実行）", "ko": "끄기(자동 실행)"],
        "opt.safety.balanced": ["en": "Balanced (Confirm Risky Actions)", "zh-Hans": "均衡（仅高风险操作需确认）", "ja": "バランス（リスク操作のみ確認）", "ko": "균형(위험 작업만 확인)"],
        "opt.safety.strict": ["en": "Strict (Confirm All Clicks & Typing)", "zh-Hans": "严格（每次点击与输入都确认）", "ja": "厳格（すべての操作を確認）", "ko": "엄격(모든 클릭 및 입력 확인)"],
        "opt.guardian.smart_risk": ["en": "Smart Risk-Gated (Recommended · Fast)", "zh-Hans": "智能风险分层（推荐 · 更快）", "ja": "スマートリスク判定（推奨）", "ko": "스마트 위험 분기(권장)"],
        "opt.guardian.every_action": ["en": "Every Mutating Action (Thorough)", "zh-Hans": "每次操作都审核（最严格）", "ja": "すべての変更操作を審査", "ko": "모든 변경 작업 심사"],
        "opt.guardian.rules_only": ["en": "Deterministic Rules Only (0 ms)", "zh-Hans": "仅本地硬规则（0ms 零延迟）", "ja": "ローカルルールのみ (0ms)", "ko": "로컬 규칙만 사용(0ms)"],
        "opt.blossom.standard": ["en": "Standard", "zh-Hans": "标准", "ja": "標準", "ko": "표준"],
        "opt.blossom.fasterRelease": ["en": "Faster Release", "zh-Hans": "快速回弹", "ja": "高速リリース", "ko": "빠른 복귀"],
        "opt.blossom.fasterReleaseAndFade": ["en": "Faster Release & Fade", "zh-Hans": "快速回弹并渐隐", "ja": "高速リリース＆フェード", "ko": "빠른 복귀 및 페이드"]
    ]
}
