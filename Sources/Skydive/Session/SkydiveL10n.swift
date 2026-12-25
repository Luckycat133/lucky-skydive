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
        case .system: return L10n.resolvedSystemLanguageCode == "zh-Hans" ? "跟随系统" : "System Default"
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

/// Zero-dependency localization table supporting Simplified Chinese, English, Japanese, and Korean
/// across Settings, Menu Bar, App Menu, Composer Dropdown, and live status indicators.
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
        // Settings Panes (Sky-inspired calm hierarchy)
        "pane.general": ["en": "General", "zh-Hans": "通用", "ja": "一般", "ko": "일반"],
        "pane.thisMac": ["en": "This Mac", "zh-Hans": "这台 Mac", "ja": "このMac", "ko": "이 Mac"],
        "pane.voice": ["en": "Voice", "zh-Hans": "语音", "ja": "音声", "ko": "음성"],
        "pane.recordings": ["en": "Recordings", "zh-Hans": "录屏", "ja": "録画", "ko": "녹화"],
        "pane.appearance": ["en": "Appearance", "zh-Hans": "外观", "ja": "外観", "ko": "모양"],
        "pane.models": ["en": "Models", "zh-Hans": "模型", "ja": "モデル", "ko": "모델"],
        "pane.developer": ["en": "Developer", "zh-Hans": "开发者", "ja": "開発者", "ko": "개발자"],

        // Live HUD & Voice Status
        "status.ready": ["en": "Ready", "zh-Hans": "就绪", "ja": "準備完了", "ko": "준비됨"],
        "status.listening": ["en": "Listening…", "zh-Hans": "正在聆听…", "ja": "聞き取り中…", "ko": "듣는 중…"],
        "status.transcribing": ["en": "Recognizing speech…", "zh-Hans": "正在识别语音…", "ja": "音声認識中…", "ko": "음성 인식 중…"],
        "status.steering": ["en": "Updating:", "zh-Hans": "已调整：", "ja": "変更中:", "ko": "조정 중:"],
        "status.redirecting": ["en": "Updating course…", "zh-Hans": "正在调整操作…", "ja": "方向を調整中…", "ko": "방향 조정 중…"],
        "status.queuedNext": ["en": "Next up:", "zh-Hans": "下一步处理：", "ja": "次の指示:", "ko": "다음 작업:"],

        // Menu Bar, App Menu & Composer Dropdown
        "menu.showHide": ["en": "Show / Hide Skydive", "zh-Hans": "显示 / 隐藏 Skydive", "ja": "Skydiveを表示 / 非表示", "ko": "Skydive 표시 / 숨기기"],
        "menu.startVoice": ["en": "Start Voice", "zh-Hans": "开启语音", "ja": "音声を開始", "ko": "음성 시작"],
        "menu.stopVoice": ["en": "Stop Voice", "zh-Hans": "停止语音", "ja": "音声を停止", "ko": "음성 중지"],
        "menu.stopSession": ["en": "Stop Task (Esc × 2)", "zh-Hans": "停止当前任务 (双击 Esc)", "ja": "タスクを停止 (Esc × 2)", "ko": "작업 중지 (Esc × 2)"],
        "menu.newConversation": ["en": "New Conversation", "zh-Hans": "新对话", "ja": "新しい会話", "ko": "새 대화"],
        "menu.clearAnnotations": ["en": "Clear Screen Drawings", "zh-Hans": "清除屏幕标注", "ja": "画面の描画を消去", "ko": "화면 주석 지우기"],
        "menu.inspector": ["en": "Session Inspector…", "zh-Hans": "会话日志…", "ja": "セッションログ…", "ko": "세션 로그…"],
        "menu.notes": ["en": "Memory & Notes…", "zh-Hans": "记忆与笔记…", "ja": "メモリとノート…", "ko": "메모리 및 메모…"],
        "menu.history": ["en": "History & Queue…", "zh-Hans": "历史与队列…", "ja": "履歴とキュー…", "ko": "기록 및 대기열…"],
        "menu.practiceLab": ["en": "Practice Lab…", "zh-Hans": "练习场…", "ja": "練習ラボ…", "ko": "연습실…"],
        "menu.onboarding": ["en": "Welcome & Permissions…", "zh-Hans": "欢迎与权限引导…", "ja": "ようこそと権限…", "ko": "환영 및 권한…"],
        "menu.settings": ["en": "Settings…", "zh-Hans": "设置…", "ja": "設定…", "ko": "설정…"],
        "menu.quit": ["en": "Quit Skydive", "zh-Hans": "退出 Skydive", "ja": "Skydiveを終了", "ko": "Skydive 종료"],
        "menu.edit": ["en": "Edit", "zh-Hans": "编辑", "ja": "編集", "ko": "편집"],
        "menu.undo": ["en": "Undo", "zh-Hans": "撤销", "ja": "取り消す", "ko": "실행 취소"],
        "menu.redo": ["en": "Redo", "zh-Hans": "重做", "ja": "やり直す", "ko": "다시 실행"],
        "menu.cut": ["en": "Cut", "zh-Hans": "剪切", "ja": "カット", "ko": "오려두기"],
        "menu.copy": ["en": "Copy", "zh-Hans": "拷贝", "ja": "コピー", "ko": "복사"],
        "menu.paste": ["en": "Paste", "zh-Hans": "粘贴", "ja": "ペースト", "ko": "붙여넣기"],
        "menu.selectAll": ["en": "Select All", "zh-Hans": "全选", "ja": "すべて選択", "ko": "모두 선택"],
        "menu.model": ["en": "Model", "zh-Hans": "模型", "ja": "モデル", "ko": "모델"],
        "menu.provider": ["en": "Provider", "zh-Hans": "服务方案", "ja": "プロバイダー", "ko": "제공자"],
        "menu.reasoning": ["en": "Thinking", "zh-Hans": "思考深度", "ja": "思考の深さ", "ko": "추론 깊이"],
        "menu.safety": ["en": "Confirmation", "zh-Hans": "操作确认", "ja": "確認レベル", "ko": "확인 수준"],
        "menu.attachFile": ["en": "Attach File…", "zh-Hans": "添加文件…", "ja": "ファイルを添付…", "ko": "파일 첨부…"],
        "menu.pasteImage": ["en": "Paste Image", "zh-Hans": "粘贴图片", "ja": "画像をペースト", "ko": "이미지 붙여넣기"],
        "menu.clearAttachments": ["en": "Clear Attachments", "zh-Hans": "清空附件", "ja": "添付をクリア", "ko": "첨부 지우기"],
        "menu.muteMic": ["en": "Mute Microphone", "zh-Hans": "静音麦克风", "ja": "マイクをミュート", "ko": "마이크 음소거"],
        "menu.unmuteMic": ["en": "Unmute Microphone", "zh-Hans": "取消静音", "ja": "ミュート解除", "ko": "음소거 해제"],
        "menu.queueDraft": ["en": "Queue as Next Task", "zh-Hans": "排入下一项任务", "ja": "次のタスクに追加", "ko": "다음 작업으로 대기"],
        "menu.showUsage": ["en": "Show Usage Pill", "zh-Hans": "显示用量胶囊", "ja": "使用量を表示", "ko": "사용량 표시"],
        "menu.hideUsage": ["en": "Hide Usage Pill", "zh-Hans": "隐藏用量胶囊", "ja": "使用量を隠す", "ko": "사용량 숨기기"],
        "menu.collapseBlossom": ["en": "Collapse to Blossom", "zh-Hans": "收起为花瓣球", "ja": "コンパクト表示", "ko": "아이콘으로 접기"],
        "menu.stopTask": ["en": "Stop Task", "zh-Hans": "停止任务", "ja": "タスクを停止", "ko": "작업 중지"],
        "menu.allowOnce": ["en": "Allow Once", "zh-Hans": "仅允许这一次", "ja": "今回のみ許可", "ko": "한 번 허용"],
        "menu.safetyStopped": ["en": "Task paused for confirmation", "zh-Hans": "等待你的确认", "ja": "確認のため一時停止中", "ko": "확인을 위해 일시 중지됨"],

        // Common buttons & alerts
        "btn.save": ["en": "Save", "zh-Hans": "保存", "ja": "保存", "ko": "저장"],
        "btn.open": ["en": "Open", "zh-Hans": "打开", "ja": "開く", "ko": "열기"],
        "btn.cancel": ["en": "Cancel", "zh-Hans": "取消", "ja": "キャンセル", "ko": "취소"],
        "btn.reset": ["en": "Reset", "zh-Hans": "清除", "ja": "リセット", "ko": "초기화"],
        "alert.resetMemory.title": ["en": "Reset Skydive's Memory?", "zh-Hans": "清除 Skydive 的记忆？", "ja": "Skydiveのメモリをリセットしますか？", "ko": "Skydive의 메모리를 초기화할까요?"],
        "alert.resetMemory.msg": [
            "en": "This permanently deletes shared notes, completed tasks, and session history on this Mac. Unfinished tasks are kept.",
            "zh-Hans": "这会永久删除这台 Mac 上的共享笔记、已完成任务与历史记录。未完成的任务会保留。",
            "ja": "このMac上の共有ノート、完了済みタスク、履歴が完全に削除されます。未完了タスクは保持されます。",
            "ko": "이 Mac의 공유 메모, 완료된 작업 및 기록이 영구 삭제됩니다. 미완료 작업은 유지됩니다."
        ],

        // 1. General (Sky-style calm overview)
        "sec.language": ["en": "Language & App", "zh-Hans": "语言与应用", "ja": "言語とアプリ", "ko": "언어 및 앱"],
        "lbl.language": ["en": "Language", "zh-Hans": "界面语言", "ja": "表示言語", "ko": "언어"],
        "lbl.showInDock": ["en": "Show Skydive in Dock", "zh-Hans": "在程序坞中显示 Skydive", "ja": "DockにSkydiveを表示", "ko": "Dock에 Skydive 표시"],
        "lbl.opensWithVoice": ["en": "Open directly into voice mode", "zh-Hans": "呼出时直接开始语音", "ja": "呼び出し時に音声モードで開始", "ko": "호출 시 바로 음성 모드로 시작"],
        "sec.shortcuts": ["en": "Shortcuts", "zh-Hans": "快捷键", "ja": "ショートカット", "ko": "단축키"],
        "lbl.summonShortcut": ["en": "Open / Hide Skydive", "zh-Hans": "打开 / 隐藏 Skydive", "ja": "Skydiveを開く / 隠す", "ko": "Skydive 열기 / 숨기기"],
        "lbl.stopShortcut": ["en": "Stop Immediately", "zh-Hans": "立即停止", "ja": "今すぐ停止", "ko": "즉시 중지"],
        "lbl.pressShortcut": ["en": "Press shortcut… (Esc cancels)", "zh-Hans": "按下快捷键…（Esc 取消）", "ja": "キーを入力… (Escで取消)", "ko": "단축키 입력… (Esc 취소)"],
        "footer.shortcuts": [
            "en": "Double-pressing Escape also stops Skydive immediately and returns full control to you.",
            "zh-Hans": "双击 Esc 也会立刻停止 Skydive，并把键盘和鼠标控制权交还给你。",
            "ja": "Escapeキーを2回押しても即座に停止し、操作権が戻ります。",
            "ko": "Escape 키를 두 번 눌러도 즉시 중지되고 제어권이 돌아옵니다."
        ],
        "sec.safetySimple": ["en": "Confirmation", "zh-Hans": "操作确认", "ja": "確認", "ko": "확인"],
        "lbl.safetyStrictness": ["en": "Ask before acting", "zh-Hans": "执行前确认", "ja": "実行前の確認", "ko": "실행 전 확인"],
        "footer.safetySimple": [
            "en": "Moving your mouse or typing on your keyboard always pauses Skydive right away.",
            "zh-Hans": "任何时候你移动鼠标或敲击键盘，Skydive 都会立刻暂停让出控制权。",
            "ja": "マウスを動かしたりキーボードを入力すると、いつでも即座に一時停止します。",
            "ko": "마우스를 움직이거나 키보드를 입력하면 언제든지 즉시 일시 중지됩니다."
        ],
        "sec.setupData": ["en": "Setup & Data", "zh-Hans": "引导与数据", "ja": "セットアップとデータ", "ko": "설정 및 데이터"],
        "btn.openOnboarding": ["en": "Welcome & Permissions…", "zh-Hans": "打开欢迎与权限引导…", "ja": "ようこそと権限設定…", "ko": "환영 및 권한 가이드…"],
        "btn.resetMemory": ["en": "Reset Skydive's Memory…", "zh-Hans": "清除记忆与历史…", "ja": "メモリをリセット…", "ko": "메모리 초기화…"],

        // 2. This Mac (Display, Permissions, Pointer, Privacy — matching official Sky's This Mac)
        "sec.display": ["en": "Display & Privacy", "zh-Hans": "屏幕与隐私", "ja": "ディスプレイとプライバシー", "ko": "디스플레이 및 개인정보"],
        "lbl.captureDisplay": ["en": "Active Display", "zh-Hans": "观察屏幕", "ja": "対象ディスプレイ", "ko": "대상 디스플레이"],
        "opt.followMouseDisplay": ["en": "Follow Mouse (Automatic)", "zh-Hans": "自动跟随鼠标所在屏幕", "ja": "マウスに追従（自動）", "ko": "마우스 화면 자동 추적"],
        "lbl.maskPasswords": ["en": "Hide password fields automatically", "zh-Hans": "自动遮挡密码输入框", "ja": "パスワード入力欄を自動で隠す", "ko": "비밀번호 입력란 자동 가리기"],
        "lbl.multiDisplay": ["en": "Show other displays as thumbnails", "zh-Hans": "多屏时显示其他屏幕缩略图", "ja": "他のディスプレイをサムネイル表示", "ko": "다른 화면을 썸네일로 표시"],
        "lbl.seeOwnUI": ["en": "Let Skydive see its own window", "zh-Hans": "允许 Skydive 看到自身浮窗", "ja": "Skydive自身のウィンドウを見せる", "ko": "Skydive 창을 볼 수 있게 허용"],
        "lbl.compositeCursor": ["en": "Show pointer in shared screen", "zh-Hans": "在画面中显示鼠标指针", "ja": "画面にポインタを含める", "ko": "화면에 포인터 포함"],
        "lbl.axTree": ["en": "Read macOS Accessibility layout", "zh-Hans": "读取 macOS 界面控件结构", "ja": "macOSアクセシビリティ構造を読み取る", "ko": "macOS 접근성 구조 읽기"],
        "sec.behavior": ["en": "Pointer & Control", "zh-Hans": "光标与操控", "ja": "ポインタと操作", "ko": "포인터 및 제어"],
        "lbl.cursorSpeed": ["en": "Cursor Speed", "zh-Hans": "移动速度", "ja": "移動速度", "ko": "이동 속도"],
        "lbl.preClickPause": ["en": "Pause Before Clicking", "zh-Hans": "点击前停顿", "ja": "クリック前の一時停止", "ko": "클릭 전 일시정지"],
        "lbl.instantCommands": ["en": "Handle simple actions locally (scroll, tabs, switch apps)", "zh-Hans": "常见简单操作本地即时执行（滚动、标签、切应用）", "ja": "単純操作をローカルで即時実行", "ko": "간단한 동작 로컬 즉시 실행"],
        "lbl.symbolicHotkeys": ["en": "Use macOS system shortcuts", "zh-Hans": "允许使用 macOS 系统快捷键", "ja": "macOSシステムショートカットを使用", "ko": "macOS 시스템 단축키 사용"],
        "lbl.keepBelowMenuBar": ["en": "Keep pointer below menu bar", "zh-Hans": "避免光标误触顶部菜单栏", "ja": "メニューバーの下に制限", "ko": "메뉴 막대 아래로 제한"],
        "lbl.avoidDock": ["en": "Avoid Dock edges", "zh-Hans": "避开程序坞边缘", "ja": "Dockの端を避ける", "ko": "Dock 가장자리 피하기"],
        "sec.permissions": ["en": "macOS Permissions", "zh-Hans": "系统权限", "ja": "macOS権限", "ko": "macOS 권한"],

        // 3. Voice (Provider-agnostic Speech-to-Text & Talkback)
        "sec.voiceMode": ["en": "Listening & Activation", "zh-Hans": "收音与唤醒", "ja": "リスニングと起動", "ko": "음성 듣기 및 호출"],
        "lbl.useLocalASR": ["en": "Enable voice input", "zh-Hans": "启用语音输入", "ja": "音声入力を有効化", "ko": "음성 입력 사용"],
        "lbl.pushToTalk": ["en": "Push-to-Talk (Hold Right Option ⌥)", "zh-Hans": "按住说话（长按右 Option ⌥）", "ja": "プッシュトゥトーク（右Option ⌥長押し）", "ko": "눌러서 말하기(오른쪽 Option ⌥)"],
        "lbl.wakeWord": ["en": "Wake Word (Optional)", "zh-Hans": "唤醒词（可选）", "ja": "ウェイクワード（任意）", "ko": "호출어(선택 사항)"],
        "ph.wakeWord": ["en": "Leave blank for hands-free · e.g. Sky, 小天", "zh-Hans": "留空则免唤醒 · 如：小天, Sky", "ja": "空欄でハンズフリー", "ko": "비워두면 핸즈프리"],
        "footer.wakeWord": [
            "en": "When set, Skydive only acts on phrases starting with your wake word (comma-separated). Stop words always work while a task is running.",
            "zh-Hans": "填写后，仅响应以唤醒词开头的指令（支持逗号分隔多个）；执行任务期间喊“停”随时有效。",
            "ja": "設定すると、ウェイクワードで始まる発話のみに反応します。",
            "ko": "설정하면 호출어로 시작하는 음성 명령에만 반응합니다."
        ],
        "lbl.vpio": ["en": "Voice Isolation & Echo Cancellation", "zh-Hans": "语音隔离与回声消除", "ja": "音声分離とエコーキャンセル", "ko": "음성 분리 및 에코 제거"],
        "lbl.vadThreshold": ["en": "Microphone Sensitivity Threshold", "zh-Hans": "麦克风触发阈值", "ja": "マイク感度しきい値", "ko": "마이크 감도 임계값"],
        "lbl.silenceCommit": ["en": "Pause Before Sending", "zh-Hans": "说完停顿时长", "ja": "送信前の無音時間", "ko": "전송 전 대기 시간"],
        "sec.sttService": ["en": "Speech-to-Text Service (OpenAI-Compatible)", "zh-Hans": "语音识别服务（兼容 OpenAI 标准）", "ja": "音声認識サービス（OpenAI互換）", "ko": "음성 인식 서비스(OpenAI 호환)"],
        "lbl.sttURL": ["en": "Endpoint URL", "zh-Hans": "服务地址", "ja": "エンドポイントURL", "ko": "엔드포인트 URL"],
        "ph.sttURL": ["en": "e.g. http://127.0.0.1:8990 or https://api.openai.com/v1", "zh-Hans": "支持本地或云端 /v1/audio/transcriptions 地址", "ja": "ローカルまたはクラウドの /v1/audio/transcriptions URL", "ko": "로컬 또는 클라우드 /v1/audio/transcriptions URL"],
        "lbl.sttModel": ["en": "Model Name", "zh-Hans": "模型名称", "ja": "モデル名", "ko": "모델 이름"],
        "ph.sttModel": ["en": "e.g. whisper-1, whisper-large-v3-turbo, 0.6b, SenseVoiceSmall", "zh-Hans": "任意模型名，如 whisper-1、0.6b、1.7b、SenseVoiceSmall", "ja": "whisper-1, 0.6b, 1.7b など任意のモデル名", "ko": "whisper-1, 0.6b 등 임의의 모델명"],
        "btn.sttPresets": ["en": "Presets", "zh-Hans": "常用", "ja": "プリセット", "ko": "프리셋"],
        "lbl.asrLang": ["en": "Language", "zh-Hans": "识别语言", "ja": "認識言語", "ko": "인식 언어"],
        "opt.autoDetect": ["en": "Auto-detect", "zh-Hans": "自动识别", "ja": "自動検出", "ko": "자동 감지"],
        "lbl.appleFallback": ["en": "Fall back to Apple On-Device Speech if unreachable", "zh-Hans": "服务不可用时回退 Apple 端侧识别", "ja": "接続不可時にAppleオンデバイス音声を使用", "ko": "연결 불가 시 Apple 온디바이스 음성 사용"],
        "lbl.autoStartASR": ["en": "Auto-start local speech server when needed", "zh-Hans": "需要时自动启动本地语音服务", "ja": "必要時にローカル音声サーバーを自動起動", "ko": "필요 시 로컬 음성 서버 자동 시작"],
        "btn.checkSTT": ["en": "Test Connection", "zh-Hans": "测试连接", "ja": "接続テスト", "ko": "연결 테스트"],
        "btn.checking": ["en": "Checking…", "zh-Hans": "检测中…", "ja": "確認中…", "ko": "확인 중…"],
        "btn.startServer": ["en": "Start Local Server", "zh-Hans": "启动本地服务", "ja": "ローカル起動", "ko": "로컬 시작"],
        "sec.tts": ["en": "Spoken Replies", "zh-Hans": "语音播报", "ja": "音声読み上げ", "ko": "음성 안내"],
        "lbl.speakReplies": ["en": "Speak AI replies aloud", "zh-Hans": "朗读 AI 回复", "ja": "AIの応答を読み上げる", "ko": "AI 응답 읽어주기"],
        "lbl.ttsURL": ["en": "Custom TTS Endpoint (Optional)", "zh-Hans": "自定义 TTS 地址（可选）", "ja": "カスタムTTSエンドポイント（任意）", "ko": "사용자 지정 TTS 주소(선택)"],
        "ph.ttsURL": ["en": "Leave blank for macOS voice · /v1/audio/speech", "zh-Hans": "留空使用系统语音 · 支持 OpenAI /v1/audio/speech", "ja": "空欄でmacOS標準音声", "ko": "비워두면 macOS 기본 음성"],

        // 4. Recordings (Official Sky clean layout)
        "sec.recordings": ["en": "Session Recordings", "zh-Hans": "任务录屏", "ja": "セッション録画", "ko": "세션 녹화"],
        "lbl.saveRecordings": ["en": "Save task recordings", "zh-Hans": "保存任务录屏 (MP4)", "ja": "タスク録画を保存 (MP4)", "ko": "작업 녹화 저장 (MP4)"],
        "lbl.includeMic": ["en": "Include microphone in recordings", "zh-Hans": "录屏时包含麦克风声音", "ja": "録画にマイク音声を含める", "ko": "녹화에 마이크 오디오 포함"],
        "lbl.outputFolder": ["en": "Save recordings to", "zh-Hans": "保存位置", "ja": "保存先", "ko": "저장 위치"],

        // 5. Appearance (Official Sky layout & copy)
        "sec.livePreview": ["en": "Preview", "zh-Hans": "效果预览", "ja": "プレビュー", "ko": "미리보기"],
        "sec.appearance": ["en": "Blossom & Cursor", "zh-Hans": "浮窗与光标", "ja": "外観とカーソル", "ko": "모양 및 커서"],
        "lbl.cursorStyle": ["en": "Cursor Style", "zh-Hans": "光标样式", "ja": "カーソルスタイル", "ko": "커서 스타일"],
        "footer.cursorStyle": [
            "en": "System Default lets Skydive move your Mac pointer directly. Other styles keep your pointer parked while Skydive works.",
            "zh-Hans": "“系统默认”会让 Skydive 直接移动你的鼠标；其他样式会保留你的原指针不动，由独立光标代操作。",
            "ja": "システム既定ではMacのポインタを直接動かします。他のスタイルでは元のポインタを保持します。",
            "ko": "시스템 기본값은 Mac 포인터를 직접 이동합니다. 다른 스타일은 원래 포인터를 유지합니다."
        ],
        "lbl.blossomTiming": ["en": "Voice Animation Timing", "zh-Hans": "声波动画节奏", "ja": "音声アニメーション", "ko": "음성 애니메이션 속도"],
        "lbl.topOffset": ["en": "Top Spacing", "zh-Hans": "顶部间距", "ja": "上端マージン", "ko": "상단 여백"],
        "sec.annotations": ["en": "Screen Drawings", "zh-Hans": "屏幕标注", "ja": "画面描画", "ko": "화면 주석"],
        "lbl.drawSmoothing": ["en": "Smooth pen and eraser strokes", "zh-Hans": "平滑标注线条", "ja": "描画ストロークを滑らかにする", "ko": "그리기 획 부드럽게"],
        "lbl.drawSpeed": ["en": "Drawing Speed", "zh-Hans": "绘制速度", "ja": "描画速度", "ko": "그리기 속도"],

        // 6. Models (Clean everyday view + collapsible Advanced)
        "sec.profile": ["en": "Active Model", "zh-Hans": "主力模型", "ja": "使用モデル", "ko": "활성 모델"],
        "lbl.activeProfile": ["en": "Profile", "zh-Hans": "配置方案", "ja": "プロファイル", "ko": "프로필"],
        "btn.addPreset": ["en": "Add Preset…", "zh-Hans": "添加预设…", "ja": "プリセット追加…", "ko": "프리셋 추가…"],
        "lbl.profileName": ["en": "Name", "zh-Hans": "名称", "ja": "名前", "ko": "이름"],
        "lbl.protocol": ["en": "Protocol", "zh-Hans": "接口协议", "ja": "プロトコル", "ko": "프로토콜"],
        "lbl.baseURL": ["en": "Base URL", "zh-Hans": "接口地址", "ja": "ベースURL", "ko": "기본 URL"],
        "lbl.modelID": ["en": "Model ID", "zh-Hans": "模型 ID", "ja": "モデルID", "ko": "모델 ID"],
        "btn.refreshModels": ["en": "Refresh", "zh-Hans": "刷新", "ja": "更新", "ko": "새로고침"],
        "lbl.discoveredModels": ["en": "Available Models", "zh-Hans": "可用模型", "ja": "利用可能なモデル", "ko": "사용 가능한 모델"],
        "lbl.voiceName": ["en": "Voice", "zh-Hans": "音色", "ja": "音声", "ko": "음성"],
        "lbl.credentials": ["en": "API Key", "zh-Hans": "API 密钥", "ja": "APIキー", "ko": "API 키"],
        "lbl.localNoKey": ["en": "Local endpoint · No key required", "zh-Hans": "本地服务 · 无需密钥", "ja": "ローカル・キー不要", "ko": "로컬 · 키 불필요"],
        "lbl.reasoningEffort": ["en": "Thinking Depth", "zh-Hans": "思考深度", "ja": "思考の深さ", "ko": "추론 깊이"],
        "lbl.maxSteps": ["en": "Max Steps per Task", "zh-Hans": "单轮最大步数", "ja": "最大ステップ数", "ko": "최대 단계 수"],
        "sec.customInstructions": ["en": "Custom Instructions", "zh-Hans": "个性化要求", "ja": "カスタム指示", "ko": "사용자 지정 지침"],
        "desc.customInstructions": ["en": "Optional style preferences or rules Skydive should follow.", "zh-Hans": "可填写你的常用偏好或规则，会在每次会话生效。", "ja": "すべてのセッションで適用したい好みやルール。", "ko": "모든 세션에 적용할 선호 사항이나 규칙."],
        "sec.advancedModel": ["en": "Advanced (Engine, Vision & Safety Reviewer)", "zh-Hans": "高级选项（执行协议、画面参数与 AI 复核）", "ja": "詳細設定（実行方式・画像・審査モデル）", "ko": "고급 설정(실행 방식, 화면, 안전 검토)"],
        "lbl.harnessMode": ["en": "Execution Mode", "zh-Hans": "执行模式", "ja": "実行モード", "ko": "실행 모드"],
        "opt.harnessStandard": ["en": "Standard Tool Calling", "zh-Hans": "标准工具调用（推荐）", "ja": "標準ツール呼び出し", "ko": "표준 도구 호출"],
        "opt.harnessFastLine": ["en": "Fast Line Stream (Beta)", "zh-Hans": "极速行指令流（测试版）", "ja": "高速ラインストリーム（ベータ）", "ko": "고속 라인 스트림 (베타)"],
        "footer.harnessMode": [
            "en": "Standard Tool Calling works with every model. Fast Line Stream runs commands line-by-line during streaming on OpenAI-compatible endpoints.",
            "zh-Hans": "标准模式兼容所有模型；极速行指令流在 OpenAI 兼容接口上边流式输出边执行（Anthropic 自动使用标准模式）。",
            "ja": "標準は全モデル対応。高速ラインストリームはOpenAI互換で逐次実行します。",
            "ko": "표준 모드는 모든 모델과 호환되며, 고속 라인 스트림은 OpenAI 호환 엔드포인트에서 실시간 실행합니다."
        ],
        "lbl.setOfMarks": ["en": "Overlay element numbers on screenshots", "zh-Hans": "在截图中叠加控件编号标记", "ja": "スクリーンショットに番号バッジを表示", "ko": "스크린샷에 요소 번호 표시"],
        "lbl.maxDim": ["en": "Max Screenshot Size", "zh-Hans": "截图最大边长", "ja": "最大画像サイズ", "ko": "최대 이미지 크기"],
        "lbl.jpegQuality": ["en": "Image Quality", "zh-Hans": "压缩质量", "ja": "画質", "ko": "화질"],
        "lbl.realtimeFPS": ["en": "Live Video FPS", "zh-Hans": "实时帧率", "ja": "リアルタイムFPS", "ko": "실시간 FPS"],
        "lbl.guardianEnable": ["en": "AI Safety Reviewer (Second-Model Check)", "zh-Hans": "启用第二模型安全复核", "ja": "AI安全審査モデルを有効化", "ko": "AI 안전 검토 모델 사용"],
        "lbl.guardianTrigger": ["en": "Review Scope", "zh-Hans": "复核范围", "ja": "審査範囲", "ko": "검토 범위"],
        "lbl.guardianURL": ["en": "Reviewer URL", "zh-Hans": "复核接口地址", "ja": "審査URL", "ko": "검토 URL"],
        "lbl.guardianModel": ["en": "Reviewer Model", "zh-Hans": "复核模型", "ja": "審査モデル", "ko": "검토 모델"],
        "lbl.guardianVision": ["en": "Attach screenshot to reviewer", "zh-Hans": "复核时附带截图", "ja": "審査時に画像を添付", "ko": "검토 시 스크린샷 첨부"],
        "lbl.guardianFailClosed": ["en": "Ask me if reviewer is offline", "zh-Hans": "复核离线时改为人工确认", "ja": "オフライン時は確認を求める", "ko": "오프라인 시 수동 확인"],

        // 7. Developer & Diagnostics
        "sec.diagnostics": ["en": "App & Diagnostics", "zh-Hans": "应用与诊断信息", "ja": "アプリと診断情報", "ko": "앱 및 진단 정보"],
        "lbl.devMenu": ["en": "Show Developer Inspector tools", "zh-Hans": "显示开发者调试工具", "ja": "開発者ツールを表示", "ko": "개발자 도구 표시"],
        "lbl.bundleID": ["en": "Bundle Identifier", "zh-Hans": "应用包 ID", "ja": "バンドルID", "ko": "번들 ID"],
        "lbl.codeSignature": ["en": "Code Signature", "zh-Hans": "代码签名", "ja": "コード署名", "ko": "코드 서명"],
        "lbl.version": ["en": "Version", "zh-Hans": "版本", "ja": "バージョン", "ko": "버전"],
        "lbl.helperAgent": ["en": "Background Helper", "zh-Hans": "后台助手服务", "ja": "バックグラウンドヘルパー", "ko": "백그라운드 헬퍼"],
        "lbl.runningFrom": ["en": "App Location", "zh-Hans": "当前运行路径", "ja": "実行パス", "ko": "실행 경로"],

        // Localized enum option labels
        "opt.cursor.deliberate": ["en": "Deliberate", "zh-Hans": "稳健", "ja": "慎重", "ko": "신중"],
        "opt.cursor.balanced": ["en": "Balanced", "zh-Hans": "均衡", "ja": "バランス", "ko": "균형"],
        "opt.cursor.fast": ["en": "Fast", "zh-Hans": "快速", "ja": "高速", "ko": "빠름"],
        "opt.safety.off": ["en": "Off (Run automatically)", "zh-Hans": "不询问（自动执行）", "ja": "オフ（自動実行）", "ko": "끄기(자동 실행)"],
        "opt.safety.balanced": ["en": "Balanced (Risky actions only)", "zh-Hans": "均衡（仅高风险操作询问）", "ja": "バランス（リスク操作のみ）", "ko": "균형(위험 작업만)"],
        "opt.safety.strict": ["en": "Always ask before clicking or typing", "zh-Hans": "严格（每次点击与输入都询问）", "ja": "厳格（すべての操作を確認）", "ko": "엄격(모든 작업 확인)"],
        "opt.guardian.smart_risk": ["en": "Risky Actions Only (Fast)", "zh-Hans": "仅高风险边界（推荐）", "ja": "リスク操作のみ（高速）", "ko": "위험 작업만(빠름)"],
        "opt.guardian.every_action": ["en": "Every Action", "zh-Hans": "每次操作都复核", "ja": "すべての操作", "ko": "모든 작업"],
        "opt.guardian.rules_only": ["en": "Local Rules Only (Instant)", "zh-Hans": "仅本地规则（0ms）", "ja": "ローカルルールのみ", "ko": "로컬 규칙만"],
        "opt.blossom.standard": ["en": "Standard", "zh-Hans": "标准", "ja": "標準", "ko": "표준"],
        "opt.blossom.fasterRelease": ["en": "Faster Release", "zh-Hans": "快速回弹", "ja": "高速リリース", "ko": "빠른 복귀"],
        "opt.blossom.fasterReleaseAndFade": ["en": "Faster Release & Fade", "zh-Hans": "快速回弹并渐隐", "ja": "高速リリース＆フェード", "ko": "빠른 복귀 및 페이드"],
        "opt.cursorStyle.skydive": ["en": "Skydive Blossom", "zh-Hans": "Skydive 花瓣光标", "ja": "Skydive ブロッサム", "ko": "Skydive 블로섬"],
        "opt.cursorStyle.cua": ["en": "Agent Pointer", "zh-Hans": "代理指针", "ja": "エージェントポインタ", "ko": "에이전트 포인터"],
        "opt.cursorStyle.clickEffects": ["en": "Click Ripples", "zh-Hans": "点击波纹", "ja": "クリック波紋", "ko": "클릭 파문"],
        "opt.cursorStyle.black": ["en": "High-Contrast Black", "zh-Hans": "高对比黑色", "ja": "ハイコントラスト黒", "ko": "고대비 검정"],
        "opt.cursorStyle.system": ["en": "System Default", "zh-Hans": "系统默认指针", "ja": "システム標準", "ko": "시스템 기본"],

        // Settings status badges & page subtitles
        "lbl.coordSpace": ["en": "Coordinates", "zh-Hans": "坐标系", "ja": "座標系", "ko": "좌표계"],
        "status.voiceOn": ["en": "Voice On", "zh-Hans": "语音已开", "ja": "音声オン", "ko": "음성 켜짐"],
        "status.voiceOff": ["en": "Voice Off", "zh-Hans": "语音未开", "ja": "音声オフ", "ko": "음성 꺼짐"],
        "sub.general": [
            "en": "Language, global shortcuts, safety confirmation, and data management",
            "zh-Hans": "界面语言、全局快捷键、操作确认与数据管理",
            "ja": "言語、ショートカット、操作確認、データ管理",
            "ko": "언어, 단축키, 작업 확인 및 데이터 관리"
        ],
        "sub.thisMac": [
            "en": "Display capture, pointer pacing, privacy masking, and macOS permissions",
            "zh-Hans": "屏幕采集、指针速度、密码遮罩与 macOS 权限",
            "ja": "画面キャプチャ、ポインタ速度、パスワード保護、macOS権限",
            "ko": "화면 캡처, 포인터 속도, 암호 가리기 및 macOS 권한"
        ],
        "sub.voice": [
            "en": "OpenAI-compatible speech-to-text, duplex wake word, and spoken replies",
            "zh-Hans": "通用 OpenAI 兼容语音转写、双工唤醒与语音播报",
            "ja": "OpenAI互換音声認識、デュプレックス起動、音声読み上げ",
            "ko": "OpenAI 호환 음성 인식, 듀플렉스 호출 및 음성 응답"
        ],
        "sub.recordings": [
            "en": "Optional local session screen recording and output format",
            "zh-Hans": "可选的本地操作录屏、清晰度与保存目录",
            "ja": "操作のローカル画面録画、品質、保存先",
            "ko": "로컬 화면 녹화, 화질 및 저장 경로"
        ],
        "sub.appearance": [
            "en": "Liquid Glass Blossom behavior, cursor style, and live desktop preview",
            "zh-Hans": "液态玻璃花瓣交互、指针样式与实时桌面预览",
            "ja": "Liquid Glass ブロッサム動作、カーソル、プレビュー",
            "ko": "Liquid Glass 블로섬 동작, 커서 스타일 및 미리보기"
        ],
        "sub.models": [
            "en": "Cloud or local vision models, presets, streaming harness, and safety reviewer",
            "zh-Hans": "云端或本地视觉模型、预设配置、流式引擎与安全复核",
            "ja": "クラウド/ローカルモデル、プリセット、ストリーミング、安全審査",
            "ko": "클라우드/로컬 모델, 프리셋, 스트리밍 엔진 및 안전 검토"
        ],
        "sub.developer": [
            "en": "Diagnostics, code signature, background helper, and inspector tools",
            "zh-Hans": "诊断信息、代码签名状态、后台助手与调试工具",
            "ja": "診断情報、コード署名、バックグラウンドヘルパー、デバッグ",
            "ko": "진단 정보, 코드 서명, 백그라운드 헬퍼 및 디버그 도구"
        ]
    ]
}
