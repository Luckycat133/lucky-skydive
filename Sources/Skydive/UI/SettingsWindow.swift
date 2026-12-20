import AppKit
import DesktopCapture
import Security
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case thisMac
    case voice
    case recordings
    case appearance
    case models
    case developer

    var id: String { rawValue }

    func title(lang: AppLanguage) -> String {
        L10n.t("pane.\(rawValue)", lang: lang)
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .thisMac: return "laptopcomputer"
        case .voice: return "waveform"
        case .recordings: return "record.circle"
        case .appearance: return "sparkles"
        case .models: return "cpu.fill"
        case .developer: return "wrench.and.screwdriver.fill"
        }
    }

    var iconTint: Color {
        switch self {
        case .general: return .gray
        case .thisMac: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .voice: return .teal
        case .recordings: return .red
        case .appearance: return .cyan
        case .models: return .purple
        case .developer: return .orange
        }
    }
}

struct SkydiveSettingsView: View {
    @Bindable var session: DesktopSession
    var onOpenOnboarding: () -> Void

    @State private var selectedPage: SettingsPage? = .general
    @State private var showResetMemoryAlert = false

    private var activePage: SettingsPage {
        selectedPage ?? .general
    }

    private var lang: AppLanguage {
        session.preferences.appLanguage
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<SettingsPage?>(
                get: { activePage },
                set: { newValue in
                    if let newValue {
                        selectedPage = newValue
                    }
                }
            )) {
                ForEach(SettingsPage.allCases) { page in
                    HStack(spacing: 10) {
                        Image(systemName: page.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(page.iconTint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(page.title(lang: lang))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityLabel(page.title(lang: lang))
                    .tag(page)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 235)
        } detail: {
            Group {
                switch activePage {
                case .general:
                    GeneralSettingsTab(
                        session: session,
                        onOpenOnboarding: onOpenOnboarding,
                        showResetMemoryAlert: $showResetMemoryAlert
                    )
                case .thisMac:
                    ThisMacSettingsTab(session: session)
                case .voice:
                    VoiceSettingsTab(session: session)
                case .recordings:
                    RecordingsSettingsTab(session: session)
                case .appearance:
                    AppearanceSettingsTab(session: session)
                case .models:
                    ModelsSettingsTab(session: session)
                case .developer:
                    DeveloperSettingsTab(session: session)
                }
            }
            .navigationTitle(activePage.title(lang: lang))
        }
        .frame(minWidth: 760, minHeight: 560)
        .alert(L10n.t("alert.resetMemory.title", lang: lang), isPresented: $showResetMemoryAlert) {
            Button(L10n.t("btn.cancel", lang: lang), role: .cancel) {}
            Button(L10n.t("btn.reset", lang: lang), role: .destructive) {
                Task { await session.resetMemory() }
            }
        } message: {
            Text(L10n.t("alert.resetMemory.msg", lang: lang))
        }
    }
}

// MARK: - 1. General (Sky-style calm overview)

private struct GeneralSettingsTab: View {
    @Bindable var session: DesktopSession
    var onOpenOnboarding: () -> Void
    @Binding var showResetMemoryAlert: Bool

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    var body: some View {
        Form {
            Section {
                Picker(t("lbl.language"), selection: $session.preferences.appLanguage) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(option.nativeDisplayName).tag(option)
                    }
                }

                Toggle(t("lbl.opensWithVoice"), isOn: $session.preferences.opensWithVoice)

                Toggle(t("lbl.showInDock"), isOn: Binding(
                    get: { session.preferences.showInDock },
                    set: { val in
                        session.preferences.showInDock = val
                        NSApp.setActivationPolicy(val ? .regular : .accessory)
                    }
                ))
            } header: {
                Label(t("sec.language"), systemImage: "globe")
            }

            Section {
                LabeledContent(t("lbl.summonShortcut")) {
                    ShortcutCaptureButton(
                        shortcut: Binding(
                            get: { session.preferences.launcherShortcut },
                            set: { newVal in
                                session.preferences.launcherShortcut = newVal
                                session.agentLink.register(launcher: newVal, stop: session.preferences.stopShortcut)
                            }
                        ),
                        recordingPrompt: t("lbl.pressShortcut")
                    )
                }

                LabeledContent(t("lbl.stopShortcut")) {
                    ShortcutCaptureButton(
                        shortcut: Binding(
                            get: { session.preferences.stopShortcut },
                            set: { newVal in
                                session.preferences.stopShortcut = newVal
                                session.agentLink.register(launcher: session.preferences.launcherShortcut, stop: newVal)
                            }
                        ),
                        recordingPrompt: t("lbl.pressShortcut")
                    )
                }
            } header: {
                Label(t("sec.shortcuts"), systemImage: "command")
            } footer: {
                Text(t("footer.shortcuts"))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Picker(t("lbl.safetyStrictness"), selection: $session.preferences.safetyStrictness) {
                    ForEach(SafetyStrictness.allCases) { level in
                        Text(t("opt.safety.\(level.rawValue)")).tag(level)
                    }
                }
            } header: {
                Label(t("sec.safetySimple"), systemImage: "hand.raised")
            } footer: {
                Text(t("footer.safetySimple"))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                HStack {
                    Button(t("btn.openOnboarding"), action: onOpenOnboarding)
                    Spacer()
                    Button(t("btn.resetMemory"), role: .destructive) {
                        showResetMemoryAlert = true
                    }
                }
            } header: {
                Label(t("sec.setupData"), systemImage: "arrow.counterclockwise")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 2. This Mac (Display, Permissions, Pointer & Privacy)

private struct ThisMacSettingsTab: View {
    @Bindable var session: DesktopSession
    @State private var displays: [LocalDisplayInfo] = DisplaySelection.currentDisplays()

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    var body: some View {
        Form {
            Section {
                HStack {
                    Picker(t("lbl.captureDisplay"), selection: Binding(
                        get: { session.preferences.captureSettings.preferredDisplayUUID ?? "" },
                        set: { session.preferences.captureSettings.preferredDisplayUUID = $0.isEmpty ? nil : $0 }
                    )) {
                        Text(t("opt.followMouseDisplay")).tag("")
                        ForEach(displays) { d in
                            Text("\(d.name) (\(Int(d.bounds.width))×\(Int(d.bounds.height)))").tag(d.uuid)
                        }
                    }
                    Button {
                        displays = DisplaySelection.currentDisplays()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }

                Toggle(t("lbl.maskPasswords"), isOn: $session.preferences.captureSettings.maskSecureFields)
                Toggle(t("lbl.multiDisplay"), isOn: $session.preferences.captureSettings.includeMultiDisplayStrip)
                Toggle(t("lbl.seeOwnUI"), isOn: $session.preferences.captureSettings.includeSkydiveUI)
                Toggle(t("lbl.compositeCursor"), isOn: $session.preferences.captureSettings.compositeCursor)
                Toggle(t("lbl.axTree"), isOn: $session.preferences.includeAccessibilityTree)
            } header: {
                Label(t("sec.display"), systemImage: "display")
            }

            Section {
                Picker(t("lbl.cursorSpeed"), selection: Binding(
                    get: { session.preferences.inputSettings.cursorSpeed },
                    set: {
                        session.preferences.inputSettings.cursorSpeed = $0
                        session.applyPreferencesToSubsystems()
                    }
                )) {
                    ForEach(CursorSpeed.allCases) { speed in
                        Text(t("opt.cursor.\(speed.rawValue)")).tag(speed)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent(t("lbl.preClickPause")) {
                    Stepper(
                        "\(session.preferences.inputSettings.clickReviewMilliseconds) ms",
                        value: Binding(
                            get: { session.preferences.inputSettings.clickReviewMilliseconds },
                            set: {
                                session.preferences.inputSettings.clickReviewMilliseconds = max(0, min(5000, $0))
                                session.applyPreferencesToSubsystems()
                            }
                        ),
                        in: 0...5000,
                        step: 250
                    )
                }

                Toggle(t("lbl.instantCommands"), isOn: $session.preferences.enableInstantCommands)
                Toggle(t("lbl.symbolicHotkeys"), isOn: Binding(
                    get: { session.preferences.inputSettings.symbolicHotKeysEnabled },
                    set: {
                        session.preferences.inputSettings.symbolicHotKeysEnabled = $0
                        session.applyPreferencesToSubsystems()
                    }
                ))
                Toggle(t("lbl.keepBelowMenuBar"), isOn: $session.preferences.inputSettings.keepMouseBelowMenuBar)
                Toggle(t("lbl.avoidDock"), isOn: $session.preferences.inputSettings.avoidDock)
            } header: {
                Label(t("sec.behavior"), systemImage: "cursorarrow.motionlines")
            }

            Section {
                PermissionGuidePanel(manager: session.permissions, includeMicrophone: true)
                    .padding(.vertical, 4)
            } header: {
                Label(t("sec.permissions"), systemImage: "lock.shield")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 3. Voice (Universal OpenAI-Compatible STT & Spoken Replies)

private struct VoiceSettingsTab: View {
    @Bindable var session: DesktopSession
    @State private var asrHealth: LocalQwenASRHealth?
    @State private var checkingASR = false
    @State private var editingSTTKey: String = ""
    @State private var sttKeySavedBadge = false

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    private var sttEndpointIsLocal: Bool {
        let u = session.preferences.localVoiceASR.baseURL
        return u.contains("127.0.0.1") || u.contains("localhost")
    }

    var body: some View {
        Form {
            Section {
                Toggle(t("lbl.useLocalASR"), isOn: $session.preferences.localVoiceASR.enabled)

                if session.preferences.localVoiceASR.enabled {
                    Toggle(
                        t("lbl.pushToTalk"),
                        isOn: Binding(
                            get: { session.preferences.localVoiceASR.pushToTalkEnabled },
                            set: {
                                session.preferences.localVoiceASR.pushToTalkEnabled = $0
                                session.applyPreferencesToSubsystems()
                            }
                        )
                    )

                    TextField(
                        t("lbl.wakeWord"),
                        text: $session.preferences.localVoiceASR.wakeWord,
                        prompt: Text(t("ph.wakeWord"))
                    )

                    Toggle(t("lbl.vpio"), isOn: $session.preferences.localVoiceASR.enableVoiceProcessing)

                    LabeledContent(t("lbl.vadThreshold")) {
                        VStack(alignment: .trailing, spacing: 4) {
                            HStack {
                                Slider(
                                    value: Binding(
                                        get: { Double(session.preferences.localVoiceASR.vadSpeechThreshold) },
                                        set: {
                                            session.preferences.localVoiceASR.vadSpeechThreshold = LocalVoiceASRSettings.clampVadSpeechThreshold(Float($0))
                                            session.applyPreferencesToSubsystems()
                                        }
                                    ),
                                    in: 0.02...0.35,
                                    step: 0.005
                                )
                                .frame(width: 190)
                                Text(String(format: "%.3f", session.preferences.localVoiceASR.vadSpeechThreshold))
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 48, alignment: .trailing)
                            }
                            GeometryReader { geo in
                                let width = geo.size.width
                                let levelFrac = CGFloat(min(1.0, max(0.0, session.speechLevel)))
                                let thresholdFrac = CGFloat(min(1.0, max(0.0, session.preferences.localVoiceASR.vadSpeechThreshold)))
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.10))
                                    Capsule()
                                        .fill(session.isUserSpeaking ? Color.green : Color.accentColor.opacity(0.55))
                                        .frame(width: max(2, width * levelFrac))
                                    Rectangle()
                                        .fill(Color.orange)
                                        .frame(width: 2, height: 10)
                                        .offset(x: max(0, min(width - 2, width * thresholdFrac)))
                                }
                            }
                            .frame(width: 244, height: 8)
                        }
                    }

                    LabeledContent(t("lbl.silenceCommit")) {
                        HStack {
                            Slider(
                                value: Binding(
                                    get: { Double(session.preferences.localVoiceASR.silenceCommitMs) },
                                    set: {
                                        let clamped = LocalVoiceASRSettings.clampSilenceCommitMs(Int($0))
                                        session.preferences.localVoiceASR.silenceCommitMs = clamped
                                        session.preferences.localVoiceASR.silenceCommitMilliseconds = clamped
                                        session.applyPreferencesToSubsystems()
                                    }
                                ),
                                in: 250...2000,
                                step: 50
                            )
                            .frame(width: 190)
                            Text("\(session.preferences.localVoiceASR.silenceCommitMs) ms")
                                .font(.caption.monospacedDigit())
                                .frame(width: 56, alignment: .trailing)
                        }
                    }
                }
            } header: {
                Label(t("sec.voiceMode"), systemImage: "mic.fill")
            } footer: {
                Text(t("footer.wakeWord"))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if session.preferences.localVoiceASR.enabled {
                Section {
                    Toggle(t("lbl.speakReplies"), isOn: $session.preferences.localVoiceASR.speakReplies)
                    if session.preferences.localVoiceASR.speakReplies {
                        TextField(
                            t("lbl.ttsURL"),
                            text: Binding(
                                get: { session.preferences.localVoiceASR.ttsBaseURL },
                                set: {
                                    session.preferences.localVoiceASR.ttsBaseURL = $0
                                    session.applyPreferencesToSubsystems()
                                }
                            ),
                            prompt: Text(t("ph.ttsURL"))
                        )
                        .font(.system(.body, design: .monospaced))
                        if !session.preferences.localVoiceASR.ttsBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            HStack {
                                TextField("TTS Model", text: Binding(
                                    get: { session.preferences.localVoiceASR.ttsModel },
                                    set: {
                                        session.preferences.localVoiceASR.ttsModel = $0
                                        session.applyPreferencesToSubsystems()
                                    }
                                ))
                                TextField("Voice", text: Binding(
                                    get: { session.preferences.localVoiceASR.ttsVoice },
                                    set: {
                                        session.preferences.localVoiceASR.ttsVoice = $0
                                        session.applyPreferencesToSubsystems()
                                    }
                                ))
                            }
                        }
                    }
                } header: {
                    Label(t("sec.tts"), systemImage: "speaker.wave.2.fill")
                }

                Section {
                    TextField(
                        t("lbl.sttURL"),
                        text: $session.preferences.localVoiceASR.baseURL,
                        prompt: Text(t("ph.sttURL"))
                    )
                    .font(.system(.body, design: .monospaced))

                    LabeledContent(t("lbl.sttModel")) {
                        HStack(spacing: 8) {
                            TextField(
                                t("lbl.sttModel"),
                                text: $session.preferences.localVoiceASR.model,
                                prompt: Text(t("ph.sttModel"))
                            )
                            .font(.system(.body, design: .monospaced))
                            .labelsHidden()

                            Menu(t("btn.sttPresets")) {
                                Button("whisper-1 (OpenAI)") {
                                    session.preferences.localVoiceASR.model = "whisper-1"
                                }
                                Button("whisper-large-v3-turbo (Groq / Local)") {
                                    session.preferences.localVoiceASR.model = "whisper-large-v3-turbo"
                                }
                                Button("SenseVoiceSmall (FunASR / Local)") {
                                    session.preferences.localVoiceASR.model = "SenseVoiceSmall"
                                }
                                Divider()
                                Button("0.6b (Local MLX)") {
                                    session.preferences.localVoiceASR.model = "0.6b"
                                }
                                Button("1.7b (Local MLX)") {
                                    session.preferences.localVoiceASR.model = "1.7b"
                                }
                            }
                            .menuStyle(.borderedButton)
                            .fixedSize()
                        }
                    }

                    if sttEndpointIsLocal {
                        Label(t("lbl.localNoKey"), systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        LabeledContent(t("lbl.credentials")) {
                            HStack(spacing: 8) {
                                SecureField("API Key (Keychain)", text: $editingSTTKey)
                                    .frame(minWidth: 200)
                                Button(t("btn.save")) {
                                    session.preferences.setSTTAPIKey(editingSTTKey)
                                    sttKeySavedBadge = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        sttKeySavedBadge = false
                                    }
                                }
                                if sttKeySavedBadge {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .onAppear {
                            editingSTTKey = session.preferences.sttAPIKey()
                        }
                    }

                    Picker(t("lbl.asrLang"), selection: $session.preferences.localVoiceASR.language) {
                        Text(t("opt.autoDetect")).tag("auto")
                        Text("中文 (zh)").tag("zh")
                        Text("English (en)").tag("en")
                        Text("日本語 (ja)").tag("ja")
                        Text("한국어 (ko)").tag("ko")
                    }

                    Toggle(t("lbl.appleFallback"), isOn: $session.preferences.localVoiceASR.allowAppleOfflineFallback)
                    if sttEndpointIsLocal {
                        Toggle(t("lbl.autoStartASR"), isOn: $session.preferences.localVoiceASR.autoStartLocalServer)
                    }

                    HStack {
                        Button(checkingASR ? t("btn.checking") : t("btn.checkSTT")) {
                            checkingASR = true
                            Task {
                                asrHealth = await session.checkLocalQwenASRHealth()
                                checkingASR = false
                            }
                        }
                        .disabled(checkingASR)
                        if sttEndpointIsLocal && asrHealth?.isReachable == false {
                            Button(t("btn.startServer")) {
                                checkingASR = true
                                Task {
                                    asrHealth = await session.ensureLocalQwenASRReady()
                                    checkingASR = false
                                }
                            }
                            .disabled(checkingASR)
                        }
                        Spacer()
                        if let asrHealth {
                            Label(
                                asrHealth.detail,
                                systemImage: asrHealth.isReachable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(asrHealth.isReachable ? .green : .orange)
                        }
                    }
                } header: {
                    Label(t("sec.sttService"), systemImage: "waveform.badge.mic")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 4. Recordings (Official Sky clean layout)

private struct RecordingsSettingsTab: View {
    @Bindable var session: DesktopSession

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    var body: some View {
        Form {
            Section {
                Toggle(t("lbl.saveRecordings"), isOn: $session.preferences.recordingConfig.enabled)
                Toggle(t("lbl.includeMic"), isOn: $session.preferences.recordingConfig.includeMicrophone)
                    .disabled(!session.preferences.recordingConfig.enabled)

                LabeledContent(t("lbl.outputFolder")) {
                    HStack(spacing: 8) {
                        Text(session.preferences.recordingConfig.directoryPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .trailing)
                        Button(t("btn.open")) {
                            let url = URL(fileURLWithPath: session.preferences.recordingConfig.directoryPath)
                            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            } header: {
                Label(t("sec.recordings"), systemImage: "video.fill")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 5. Appearance (Official Sky layout & copy)

private struct AppearanceSettingsTab: View {
    @Bindable var session: DesktopSession

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    var body: some View {
        Form {
            Section {
                AppearanceLivePreviewCard(
                    cursorTreatment: session.preferences.cursorTreatment,
                    blossomTiming: session.preferences.blossomTiming
                )
            } header: {
                Label(t("sec.livePreview"), systemImage: "eye")
            }

            Section {
                Picker(t("lbl.cursorStyle"), selection: Binding(
                    get: { session.preferences.cursorTreatment },
                    set: {
                        session.preferences.cursorTreatment = $0
                        session.applyPreferencesToSubsystems()
                    }
                )) {
                    ForEach(CursorTreatment.allCases) { item in
                        Text(t("opt.cursorStyle.\(item.rawValue)")).tag(item)
                    }
                }

                Picker(t("lbl.blossomTiming"), selection: Binding(
                    get: { session.preferences.blossomTiming },
                    set: {
                        session.preferences.blossomTiming = $0
                        session.applyPreferencesToSubsystems()
                    }
                )) {
                    ForEach(BlossomTimingPreset.allCases) { p in
                        Text(t("opt.blossom.\(p.rawValue)")).tag(p)
                    }
                }

                LabeledContent(t("lbl.topOffset")) {
                    HStack {
                        Slider(value: $session.preferences.composerTopOffset, in: 8...120, step: 4)
                            .frame(width: 190)
                        Text("\(Int(session.preferences.composerTopOffset)) pt")
                            .font(.caption.monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            } header: {
                Label(t("sec.appearance"), systemImage: "sparkles")
            } footer: {
                Text(t("footer.cursorStyle"))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Toggle(t("lbl.drawSmoothing"), isOn: Binding(
                    get: { session.preferences.drawingSmoothing },
                    set: {
                        session.preferences.drawingSmoothing = $0
                        session.applyPreferencesToSubsystems()
                    }
                ))

                LabeledContent(t("lbl.drawSpeed")) {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { session.preferences.drawingSpeedMultiplier },
                                set: {
                                    session.preferences.drawingSpeedMultiplier = $0
                                    session.applyPreferencesToSubsystems()
                                }
                            ),
                            in: 1.0...8.0,
                            step: 0.5
                        )
                        .frame(width: 190)
                        Text(String(format: "%.1f×", session.preferences.drawingSpeedMultiplier))
                            .font(.caption.monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            } header: {
                Label(t("sec.annotations"), systemImage: "pencil.tip")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 6. Models (Clean Main View + Collapsible Advanced Technical Knobs)

private struct ModelsSettingsTab: View {
    @Bindable var session: DesktopSession
    @State private var editingAPIKey: String = ""
    @State private var keySavedBadge = false
    @State private var editingGuardianKey: String = ""
    @State private var guardianKeySavedBadge = false
    @State private var showAdvanced = false

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    private var activeProfileBinding: Binding<EngineProfile> {
        Binding(
            get: { session.preferences.activeProfile },
            set: { session.preferences.activeProfile = $0 }
        )
    }

    private var isLocalEndpoint: Bool {
        let u = session.preferences.activeProfile.baseURL
        return u.contains("127.0.0.1") || u.contains("localhost")
    }

    private var guardianEndpointIsLocal: Bool {
        let url = session.preferences.guardianModel.baseURL
        return url.contains("127.0.0.1") || url.contains("localhost")
    }

    private var discoveredModels: [DiscoveredCatalogModel] {
        session.preferences.discoveredModelsByProfile[session.preferences.selectedProfileID] ?? []
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Picker(t("lbl.activeProfile"), selection: $session.preferences.selectedProfileID) {
                        ForEach(session.preferences.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    .onChange(of: session.preferences.selectedProfileID) { _, _ in
                        session.log.resetConnectionHealth()
                        loadKey()
                    }

                    Menu(t("btn.addPreset")) {
                        ForEach(ModelPreset.Category.allCases, id: \.self) { category in
                            let categoryPresets = ModelPresetCatalog.all.filter { $0.category == category }
                            if !categoryPresets.isEmpty {
                                Section(Self.presetCategoryLabel(category)) {
                                    ForEach(categoryPresets) { preset in
                                        Button {
                                            let profile = preset.makeProfile()
                                            session.preferences.profiles.append(profile)
                                            session.preferences.selectedProfileID = profile.id
                                            session.log.resetConnectionHealth()
                                            loadKey()
                                        } label: {
                                            Text("\(preset.title) · \(preset.model)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()

                    Button {
                        let custom = EngineProfile(
                            name: "Custom Profile",
                            provider: .openAICompatible,
                            baseURL: "https://api.openai.com/v1",
                            model: "gpt-4o",
                            reasoningEffort: .none
                        )
                        session.preferences.profiles.append(custom)
                        session.preferences.selectedProfileID = custom.id
                        loadKey()
                    } label: {
                        Image(systemName: "plus")
                    }
                }

                TextField(t("lbl.profileName"), text: activeProfileBinding.name)

                Picker(t("lbl.protocol"), selection: activeProfileBinding.provider) {
                    ForEach(EngineProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: session.preferences.activeProfile.provider) { _, newKind in
                    var p = session.preferences.activeProfile
                    p.baseURL = newKind.defaultBaseURL
                    p.model = newKind.defaultModel
                    p.supportedEffortLevels = nil
                    p.reasoningEffort = p.effectiveReasoningEffort
                    session.preferences.activeProfile = p
                }

                TextField(t("lbl.baseURL"), text: activeProfileBinding.baseURL)
                    .font(.system(.body, design: .monospaced))

                LabeledContent(t("lbl.modelID")) {
                    HStack(spacing: 8) {
                        TextField(t("lbl.modelID"), text: Binding(
                            get: { session.preferences.activeProfile.model },
                            set: { newModel in
                                var p = session.preferences.activeProfile
                                p.model = newModel
                                let discovered = session.preferences.discoveredModelsByProfile[p.id] ?? []
                                if let matched = discovered.first(where: { $0.id == newModel }), !matched.effortLevels.isEmpty {
                                    p.supportedEffortLevels = matched.effortLevels
                                    p.reasoningEffort = p.reasoningEffort.clamped(to: matched.effortLevels)
                                } else {
                                    p.supportedEffortLevels = nil
                                    p.reasoningEffort = p.effectiveReasoningEffort
                                }
                                session.preferences.activeProfile = p
                            }
                        ))
                        .font(.system(.body, design: .monospaced))
                        .labelsHidden()

                        Button {
                            Task { await session.preferences.refreshModelsForActiveProfile() }
                        } label: {
                            if session.preferences.isRefreshingModels {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Label(t("btn.refreshModels"), systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(session.preferences.isRefreshingModels)
                    }
                }

                if !discoveredModels.isEmpty {
                    Picker(
                        t("lbl.discoveredModels"),
                        selection: Binding<String>(
                            get: {
                                let current = session.preferences.activeProfile.model
                                return discoveredModels.contains(where: { $0.id == current }) ? current : ""
                            },
                            set: { chosenID in
                                guard let match = discoveredModels.first(where: { $0.id == chosenID }) else { return }
                                session.preferences.applyDiscoveredModel(match, toProfileID: session.preferences.selectedProfileID)
                            }
                        )
                    ) {
                        if !discoveredModels.contains(where: { $0.id == session.preferences.activeProfile.model }) {
                            Text("Custom (\(session.preferences.activeProfile.model))").tag("")
                        }
                        ForEach(discoveredModels) { item in
                            Text(item.displayName.isEmpty || item.displayName == item.id ? item.id : "\(item.displayName) (\(item.id))")
                                .tag(item.id)
                        }
                    }
                }

                if session.preferences.activeProfile.provider.supportsNativeVoiceStream {
                    TextField(t("lbl.voiceName"), text: activeProfileBinding.voiceName)
                }

                LabeledContent(t("lbl.credentials")) {
                    if isLocalEndpoint {
                        Label(t("lbl.localNoKey"), systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 8) {
                            SecureField("API Key (Keychain)", text: $editingAPIKey)
                                .frame(minWidth: 200)
                            Button(t("btn.save")) {
                                session.preferences.setAPIKey(editingAPIKey, for: session.preferences.selectedProfileID)
                                keySavedBadge = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    keySavedBadge = false
                                }
                            }
                            if keySavedBadge {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }

                Picker(
                    t("lbl.reasoningEffort"),
                    selection: Binding(
                        get: { session.preferences.activeProfile.effectiveReasoningEffort },
                        set: { newEffort in
                            var p = session.preferences.activeProfile
                            p.reasoningEffort = newEffort
                            session.preferences.activeProfile = p
                        }
                    )
                ) {
                    ForEach(session.preferences.activeProfile.availableEffortLevels) { eff in
                        Text(eff.displayName).tag(eff)
                    }
                }
            } header: {
                Label(t("sec.profile"), systemImage: "cpu")
            }

            Section {
                TextEditor(text: activeProfileBinding.customInstructions)
                    .font(.system(size: 12.5))
                    .frame(minHeight: 72)
            } header: {
                Label(t("sec.customInstructions"), systemImage: "text.alignleft")
            } footer: {
                Text(t("desc.customInstructions"))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                DisclosureGroup(t("sec.advancedModel"), isExpanded: $showAdvanced) {
                    Picker(t("lbl.harnessMode"), selection: $session.preferences.harnessMode) {
                        Text(t("opt.harnessStandard")).tag(ExecutionHarnessMode.standardTools)
                        Text(t("opt.harnessFastLine")).tag(ExecutionHarnessMode.fastLineStream)
                    }
                    Text(t("footer.harnessMode"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Stepper(
                        "\(t("lbl.maxSteps")): \(session.preferences.activeProfile.maxStepsPerTurn)",
                        value: activeProfileBinding.maxStepsPerTurn,
                        in: 1...60
                    )

                    Toggle(t("lbl.setOfMarks"), isOn: $session.preferences.captureSettings.enableSetOfMarks)

                    LabeledContent(t("lbl.maxDim")) {
                        HStack {
                            Slider(
                                value: Binding(
                                    get: { Double(session.preferences.captureSettings.maxDimension) },
                                    set: { session.preferences.captureSettings.maxDimension = Int($0) }
                                ),
                                in: 720...2560,
                                step: 160
                            )
                            .frame(width: 180)
                            Text("\(session.preferences.captureSettings.maxDimension) px")
                                .font(.caption.monospacedDigit())
                                .frame(width: 56, alignment: .trailing)
                        }
                    }

                    LabeledContent(t("lbl.jpegQuality")) {
                        HStack {
                            Slider(value: $session.preferences.captureSettings.jpegQuality, in: 0.35...0.95)
                                .frame(width: 180)
                            Text(String(format: "%.0f%%", session.preferences.captureSettings.jpegQuality * 100))
                                .font(.caption.monospacedDigit())
                                .frame(width: 56, alignment: .trailing)
                        }
                    }

                    LabeledContent(t("lbl.realtimeFPS")) {
                        HStack {
                            Slider(value: $session.preferences.captureSettings.fps, in: 0.5...5.0, step: 0.5)
                                .frame(width: 180)
                            Text(String(format: "%.1f fps", session.preferences.captureSettings.fps))
                                .font(.caption.monospacedDigit())
                                .frame(width: 56, alignment: .trailing)
                        }
                    }

                    Divider()

                    Toggle(t("lbl.guardianEnable"), isOn: $session.preferences.guardianModel.enabled)
                        .disabled(session.preferences.safetyStrictness == .off)

                    if session.preferences.guardianModel.enabled && session.preferences.safetyStrictness != .off {
                        Picker(t("lbl.guardianTrigger"), selection: $session.preferences.guardianModel.reviewPolicy) {
                            ForEach(GuardianReviewPolicy.allCases) { policy in
                                Text(t("opt.guardian.\(policy.rawValue)")).tag(policy)
                            }
                        }
                        TextField(t("lbl.guardianURL"), text: $session.preferences.guardianModel.baseURL)
                            .font(.system(.body, design: .monospaced))
                        TextField(t("lbl.guardianModel"), text: $session.preferences.guardianModel.model)
                            .font(.system(.body, design: .monospaced))
                        Toggle(t("lbl.guardianVision"), isOn: $session.preferences.guardianModel.inspectVisionFrame)
                        Toggle(t("lbl.guardianFailClosed"), isOn: $session.preferences.guardianModel.failClosed)

                        if !guardianEndpointIsLocal {
                            HStack(spacing: 8) {
                                SecureField("API Key (Keychain)", text: $editingGuardianKey)
                                    .frame(minWidth: 200)
                                Button(t("btn.save")) {
                                    session.preferences.setGuardianAPIKey(editingGuardianKey)
                                    guardianKeySavedBadge = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        guardianKeySavedBadge = false
                                    }
                                }
                                if guardianKeySavedBadge {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                            .onAppear {
                                editingGuardianKey = session.preferences.guardianAPIKey()
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { loadKey() }
    }

    private func loadKey() {
        editingAPIKey = session.preferences.apiKey(for: session.preferences.selectedProfileID)
    }

    private static func presetCategoryLabel(_ category: ModelPreset.Category) -> String {
        switch category {
        case .localOffline: return "Local Offline"
        case .freeCloud: return "Free Cloud"
        case .byokCloud: return "BYOK"
        case .realtimeVoice: return "Realtime Voice"
        }
    }
}

// MARK: - 7. Developer & Diagnostics

private struct DeveloperSettingsTab: View {
    @Bindable var session: DesktopSession

    var body: some View {
        Form {
            RuntimeDiagnosticsSection(session: session)
        }
        .formStyle(.grouped)
    }
}

struct RuntimeDiagnostics: Equatable {
    enum SigningKind: Equatable {
        case persistentLocal(String)
        case developerID(String)
        case otherCertificate(String)
        case adHoc
        case unsigned
    }

    var bundleIdentifier: String?
    var bundlePath: String
    var version: String
    var signing: SigningKind

    static let persistentIdentityName = "Skydive Local Signing"

    static var installedAppURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Skydive.app", isDirectory: true)
    }

    static func current() -> RuntimeDiagnostics {
        let bundle = Bundle.main
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let version = [short, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        return RuntimeDiagnostics(
            bundleIdentifier: bundle.bundleIdentifier,
            bundlePath: bundle.bundleURL.path,
            version: version.isEmpty ? "Development build" : version,
            signing: currentSigning()
        )
    }

    private static func currentSigning() -> SigningKind {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { return .unsigned }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else { return .unsigned }

        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return .unsigned
        }

        if let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first {
            let summary = (SecCertificateCopySubjectSummary(leaf) as String?) ?? "Unknown certificate"
            if summary == persistentIdentityName || summary.contains("Local Signing") {
                return .persistentLocal(summary)
            }
            if summary.hasPrefix("Developer ID Application") { return .developerID(summary) }
            return .otherCertificate(summary)
        }
        if dict[kSecCodeInfoIdentifier as String] != nil { return .adHoc }
        return .unsigned
    }

    var signingTitle: String {
        switch signing {
        case .persistentLocal(let name): return "Persistent local certificate · \(name)"
        case .developerID(let name): return name
        case .otherCertificate(let name): return "Certificate · \(name)"
        case .adHoc: return "Ad-hoc signature"
        case .unsigned: return "Unsigned"
        }
    }

    var signingIsPersistent: Bool {
        switch signing {
        case .persistentLocal, .developerID: return true
        case .otherCertificate, .adHoc, .unsigned: return false
        }
    }
}

private struct RuntimeDiagnosticsSection: View {
    @Bindable var session: DesktopSession
    @State private var diagnostics = RuntimeDiagnostics.current()
    @State private var helperStatus: String = ""
    @State private var installedAppExists = FileManager.default.fileExists(atPath: RuntimeDiagnostics.installedAppURL.path)

    private var lang: AppLanguage { session.preferences.appLanguage }
    private func t(_ key: String) -> String { L10n.t(key, lang: lang) }

    private var bundleIDMatches: Bool {
        diagnostics.bundleIdentifier == SkydiveConstants.bundleIdentifier
    }

    var body: some View {
        Section {
            Toggle(t("lbl.devMenu"), isOn: $session.preferences.showsDeveloperSettings)

            LabeledContent(t("lbl.bundleID")) {
                HStack(spacing: 6) {
                    Text(diagnostics.bundleIdentifier ?? "None")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Image(systemName: bundleIDMatches ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(bundleIDMatches ? .green : .orange)
                }
            }

            LabeledContent(t("lbl.codeSignature")) {
                Label(
                    diagnostics.signingTitle,
                    systemImage: diagnostics.signingIsPersistent ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(diagnostics.signingIsPersistent ? .green : .orange)
                .lineLimit(1)
                .truncationMode(.middle)
            }

            LabeledContent(t("lbl.version"), value: diagnostics.version)

            LabeledContent(t("lbl.helperAgent")) {
                Text(helperStatus.isEmpty ? session.agentLink.helperRegistrationStatus : helperStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }

            LabeledContent(t("lbl.runningFrom")) {
                Text(diagnostics.bundlePath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 300, alignment: .trailing)
                    .textSelection(.enabled)
            }

            HStack {
                Button(installedAppExists ? "Reveal ~/Applications/Skydive.app" : "~/Applications/Skydive.app not installed") {
                    NSWorkspace.shared.activateFileViewerSelecting([RuntimeDiagnostics.installedAppURL])
                }
                .disabled(!installedAppExists)
                Spacer()
                Button {
                    diagnostics = RuntimeDiagnostics.current()
                    installedAppExists = FileManager.default.fileExists(atPath: RuntimeDiagnostics.installedAppURL.path)
                    helperStatus = session.agentLink.helperRegistrationStatus
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Label(t("sec.diagnostics"), systemImage: "stethoscope")
                .onAppear { helperStatus = session.agentLink.helperRegistrationStatus }
        }
    }
}

// MARK: - Shortcut Recorder Button

private struct ShortcutCaptureButton: View {
    @Binding var shortcut: GlobalShortcut
    var recordingPrompt: String = "Press shortcut… (Esc cancels)"
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording { stopRecording() } else { startRecording() }
        } label: {
            Text(isRecording ? recordingPrompt : shortcut.displayString)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
        }
        .buttonStyle(.bordered)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            let mods = GlobalShortcut.carbonModifiers(from: event.modifierFlags)
            guard mods != 0 else { return nil }
            let code = UInt32(event.keyCode)
            shortcut = GlobalShortcut(keyCode: code, modifiers: mods, key: GlobalShortcut.keyName(for: code))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
