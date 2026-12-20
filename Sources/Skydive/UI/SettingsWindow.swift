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
    case localMac
    case recordings
    case providers
    case appearance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .localMac: return "Local Mac"
        case .recordings: return "Recordings"
        case .providers: return "Providers"
        case .appearance: return "Appearance"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .localMac: return "laptopcomputer"
        case .recordings: return "record.circle"
        case .providers: return "cpu.fill"
        case .appearance: return "sparkles"
        }
    }

    var iconTint: Color {
        switch self {
        case .general: return .gray
        case .localMac: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .recordings: return .red
        case .providers: return .purple
        case .appearance: return .cyan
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
                        Text(page.title)
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityLabel(page.title)
                    .tag(page)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 230)
        } detail: {
            Group {
                switch activePage {
                case .general:
                    GeneralSettingsTab(session: session, onOpenOnboarding: onOpenOnboarding, showResetMemoryAlert: $showResetMemoryAlert)
                case .localMac:
                    LocalMacSettingsTab(session: session)
                case .recordings:
                    RecordingsSettingsTab(session: session)
                case .providers:
                    ProvidersSettingsTab(session: session)
                case .appearance:
                    AppearanceSettingsTab(session: session)
                }
            }
            .navigationTitle(activePage.title)
        }
        .frame(minWidth: 740, minHeight: 540)
        .alert("Reset Skydive's Memory?", isPresented: $showResetMemoryAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                Task { await session.resetMemory() }
            }
        } message: {
            Text("This permanently deletes shared notes, completed tasks, and session history on this Mac. Unfinished tasks are kept.")
        }
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Bindable var session: DesktopSession
    var onOpenOnboarding: () -> Void
    @Binding var showResetMemoryAlert: Bool
    @State private var editingGuardianKey: String = ""
    @State private var guardianKeySavedBadge = false

    private var guardianEndpointIsLocal: Bool {
        let url = session.preferences.guardianModel.baseURL
        return url.contains("127.0.0.1") || url.contains("localhost")
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Show / Hide Composer") {
                    ShortcutCaptureButton(
                        shortcut: Binding(
                            get: { session.preferences.launcherShortcut },
                            set: { newVal in
                                session.preferences.launcherShortcut = newVal
                                session.agentLink.register(launcher: newVal, stop: session.preferences.stopShortcut)
                            }
                        )
                    )
                }

                LabeledContent("Emergency Stop") {
                    ShortcutCaptureButton(
                        shortcut: Binding(
                            get: { session.preferences.stopShortcut },
                            set: { newVal in
                                session.preferences.stopShortcut = newVal
                                session.agentLink.register(launcher: session.preferences.launcherShortcut, stop: newVal)
                            }
                        )
                    )
                }

                Toggle("Start in Voice Mode when summoned by shortcut", isOn: $session.preferences.opensWithVoice)
            } header: {
                Label("Shortcuts & Activation", systemImage: "command")
            } footer: {
                Text("Double-pressing Escape also stops Skydive immediately and releases all held keys or mouse buttons.")
            }

            Section {
                Picker("Safety confirmation policy", selection: $session.preferences.safetyStrictness) {
                    ForEach(SafetyStrictness.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }

                Toggle("Semantic AI Decision Model (Layer 2 Guardian)", isOn: $session.preferences.guardianModel.enabled)
                    .disabled(session.preferences.safetyStrictness == .off)

                if session.preferences.guardianModel.enabled && session.preferences.safetyStrictness != .off {
                    Picker("Layer 2 review trigger", selection: $session.preferences.guardianModel.reviewPolicy) {
                        ForEach(GuardianReviewPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    TextField("Guardian Endpoint", text: $session.preferences.guardianModel.baseURL)
                        .font(.system(.body, design: .monospaced))
                    TextField("Guardian Model", text: $session.preferences.guardianModel.model)
                        .font(.system(.body, design: .monospaced))
                    Toggle("Include screen frame for visual prompt-injection inspection", isOn: $session.preferences.guardianModel.inspectVisionFrame)
                    Toggle("Fail closed (require approval if Guardian is unreachable)", isOn: $session.preferences.guardianModel.failClosed)

                    if guardianEndpointIsLocal {
                        Label("Local Guardian endpoint · No key required", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 8) {
                            SecureField("Guardian API Key (Keychain)", text: $editingGuardianKey)
                                .frame(minWidth: 210)
                            Button("Save") {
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
            } header: {
                Label("Safety Guardian", systemImage: "shield.lefthalf.filled")
            } footer: {
                Text("Layer 1 enforces 0ms deterministic rules; Layer 2 audits mutating actions with a fast decision model (default: local gemini-4-auto) for prompt injection and irreversible actions. Moving your mouse or typing always pauses Skydive immediately.")
            }

            Section {
                HStack {
                    Button("Open Setup & Permissions Guide", action: onOpenOnboarding)
                    Spacer()
                    Button("Reset Skydive's Memory…", role: .destructive) {
                        showResetMemoryAlert = true
                    }
                }
            } header: {
                Label("Setup & Memory", systemImage: "arrow.counterclockwise")
            }

            RuntimeDiagnosticsSection(session: session)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Diagnostics & Runtime Info

/// Snapshot of how the running binary is identified and signed. macOS TCC grants (Screen Recording,
/// Accessibility) only survive rebuilds when the bundle is signed with the persistent local certificate.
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
        // Signed without a certificate chain (linker or `codesign --sign -`), or not signed at all.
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
    /// `AgentLink` is not observable, so the status is snapshotted on appear / refresh.
    @State private var helperStatus: String = ""
    @State private var installedAppExists = FileManager.default.fileExists(atPath: RuntimeDiagnostics.installedAppURL.path)

    private var bundleIDMatches: Bool {
        diagnostics.bundleIdentifier == SkydiveConstants.bundleIdentifier
    }

    var body: some View {
        Section {
            LabeledContent("Bundle Identifier") {
                HStack(spacing: 6) {
                    Text(diagnostics.bundleIdentifier ?? "None (unbundled `swift run`)")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Image(systemName: bundleIDMatches ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(bundleIDMatches ? .green : .orange)
                        .help(bundleIDMatches ? "Matches the expected Skydive bundle ID" : "Expected \(SkydiveConstants.bundleIdentifier)")
                }
            }

            LabeledContent("Code Signature") {
                Label(
                    diagnostics.signingTitle,
                    systemImage: diagnostics.signingIsPersistent ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(diagnostics.signingIsPersistent ? .green : .orange)
                .lineLimit(1)
                .truncationMode(.middle)
            }

            LabeledContent("Version", value: diagnostics.version)

            LabeledContent("Helper LaunchAgent") {
                Text(helperStatus.isEmpty ? session.agentLink.helperRegistrationStatus : helperStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }

            Toggle("Show Skydive in Dock (live 6-petal Blossom icon)", isOn: Binding(
                get: { session.preferences.showInDock },
                set: { val in
                    session.preferences.showInDock = val
                    NSApp.setActivationPolicy(val ? .regular : .accessory)
                }
            ))

            LabeledContent("Running From") {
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
                .help("Refresh diagnostics")
            }
        } header: {
            Label("Diagnostics & Runtime Info", systemImage: "stethoscope")
                .onAppear { helperStatus = session.agentLink.helperRegistrationStatus }
        } footer: {
            Text(diagnostics.signingIsPersistent
                 ? "Signed with a stable certificate, so macOS privacy permissions persist across rebuilds."
                 : "Without the persistent \"\(RuntimeDiagnostics.persistentIdentityName)\" certificate, macOS may ask for Screen Recording and Accessibility again after every rebuild. Run scripts/bundle_app.sh to sign and install.")
        }
    }
}

// MARK: - Local Mac

private struct LocalMacSettingsTab: View {
    @Bindable var session: DesktopSession
    @State private var displays: [LocalDisplayInfo] = DisplaySelection.currentDisplays()
    @State private var asrHealth: LocalQwenASRHealth?
    @State private var checkingASR = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Picker("Capture Display", selection: Binding(
                        get: { session.preferences.captureSettings.preferredDisplayUUID ?? "" },
                        set: { session.preferences.captureSettings.preferredDisplayUUID = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("Follow Mouse Display (Automatic)").tag("")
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
                    .help("Refresh displays")
                }

                Toggle("Multi-display thumbnail strip (with red active outline)", isOn: $session.preferences.captureSettings.includeMultiDisplayStrip)
                Toggle("Include Accessibility Tree Context (AXUIElement)", isOn: $session.preferences.includeAccessibilityTree)
                Toggle("Let the model see Skydive’s own UI", isOn: $session.preferences.captureSettings.includeSkydiveUI)
                Toggle("Composite cursor into captured frames", isOn: $session.preferences.captureSettings.compositeCursor)
            } header: {
                Label("Display & Capture", systemImage: "display")
            }

            Section {
                Toggle("Use local Qwen3-ASR for voice with non-realtime models", isOn: $session.preferences.localVoiceASR.enabled)

                if session.preferences.localVoiceASR.enabled {
                    TextField("Qwen3-ASR Server URL", text: $session.preferences.localVoiceASR.baseURL)
                        .font(.system(.body, design: .monospaced))

                    Picker("Qwen3-ASR Model", selection: $session.preferences.localVoiceASR.model) {
                        Text("0.6b (Fast · MLX 8-bit)").tag("0.6b")
                        Text("1.7b (High Accuracy · MLX 8-bit)").tag("1.7b")
                    }

                    Picker("Recognition Language", selection: $session.preferences.localVoiceASR.language) {
                        Text("Auto-detect").tag("auto")
                        Text("Chinese (zh)").tag("zh")
                        Text("English (en)").tag("en")
                    }

                    LabeledContent("Near-Field Voice Threshold") {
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
                            // Live mic level bar with threshold marker so users can calibrate desk/room mics visually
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

                    Toggle(
                        "Push-to-Talk (Hold Right Option ⌥ to Speak)",
                        isOn: Binding(
                            get: { session.preferences.localVoiceASR.pushToTalkEnabled },
                            set: {
                                session.preferences.localVoiceASR.pushToTalkEnabled = $0
                                session.applyPreferencesToSubsystems()
                            }
                        )
                    )

                    LabeledContent("Pause Before Sending") {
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

                    Toggle("Apple Voice Isolation & Echo Cancellation (VPIO)", isOn: $session.preferences.localVoiceASR.enableVoiceProcessing)

                    TextField(
                        "Wake Word Filter (Optional)",
                        text: $session.preferences.localVoiceASR.wakeWord,
                        prompt: Text("Blank = hands-free · e.g. 小天, Sky")
                    )

                    Toggle("Fallback to Apple On-Device Speech if Qwen3-ASR is unavailable", isOn: $session.preferences.localVoiceASR.allowAppleOfflineFallback)

                    Toggle("Auto-start local qwen-asr server when microphone is clicked", isOn: $session.preferences.localVoiceASR.autoStartLocalServer)
                    Toggle("Speak replies locally (Sentence-Streaming TTS)", isOn: $session.preferences.localVoiceASR.speakReplies)
                    if session.preferences.localVoiceASR.speakReplies {
                        TextField(
                            "Optional Neural TTS Endpoint (OpenAI /v1/audio/speech)",
                            text: Binding(
                                get: { session.preferences.localVoiceASR.ttsBaseURL },
                                set: {
                                    session.preferences.localVoiceASR.ttsBaseURL = $0
                                    session.applyPreferencesToSubsystems()
                                }
                            ),
                            prompt: Text("Blank = macOS voice · e.g. http://127.0.0.1:8880 (Kokoro / Qwen3-TTS)")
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

                    Toggle("Visual Set-of-Marks Badges on Model Screenshots", isOn: $session.preferences.captureSettings.enableSetOfMarks)

                    HStack {
                        Button(checkingASR ? "Checking…" : "Check Qwen3-ASR Status") {
                            checkingASR = true
                            Task {
                                asrHealth = await session.checkLocalQwenASRHealth()
                                checkingASR = false
                            }
                        }
                        .disabled(checkingASR)
                        if asrHealth?.isReachable == false {
                            Button("Start Server") {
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
                }
            } header: {
                Label("Local Voice (Qwen3-ASR)", systemImage: "waveform")
            } footer: {
                Text("Pairs your local Qwen3-ASR server (`qwen-asr serve --port 8990`) with Gemini Web API (Hydrogen) or OpenRouter :free for 100% free voice control.")
            }

            Section {
                Picker("Cursor Speed", selection: Binding(
                    get: { session.preferences.inputSettings.cursorSpeed },
                    set: {
                        session.preferences.inputSettings.cursorSpeed = $0
                        session.applyPreferencesToSubsystems()
                    }
                )) {
                    ForEach(CursorSpeed.allCases) { speed in
                        Text(speed.displayName).tag(speed)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent("Pre-Click Review Pause") {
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

                Toggle("Enable macOS Symbolic Hotkeys", isOn: Binding(
                    get: { session.preferences.inputSettings.symbolicHotKeysEnabled },
                    set: {
                        session.preferences.inputSettings.symbolicHotKeysEnabled = $0
                        session.applyPreferencesToSubsystems()
                    }
                ))
                Toggle("Keep synthetic cursor below menu bar", isOn: $session.preferences.inputSettings.keepMouseBelowMenuBar)
                Toggle("Avoid Dock edges", isOn: $session.preferences.inputSettings.avoidDock)
            } header: {
                Label("Pointer & Keyboard", systemImage: "cursorarrow.motionlines")
            }

            Section {
                PermissionGuidePanel(manager: session.permissions, includeMicrophone: true)
                    .padding(.vertical, 4)
            } header: {
                Label("macOS Permissions", systemImage: "lock.shield")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Recordings

private struct RecordingsSettingsTab: View {
    @Bindable var session: DesktopSession

    var body: some View {
        Form {
            Section {
                Toggle("Save task recordings (MP4)", isOn: $session.preferences.recordingConfig.enabled)
                Toggle("Include microphone audio", isOn: $session.preferences.recordingConfig.includeMicrophone)
                    .disabled(!session.preferences.recordingConfig.enabled)

                LabeledContent("Output Folder") {
                    HStack(spacing: 8) {
                        Text(session.preferences.recordingConfig.directoryPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .trailing)
                        Button("Open") {
                            let url = URL(fileURLWithPath: session.preferences.recordingConfig.directoryPath)
                            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            } header: {
                Label("Session Video Capture", systemImage: "video.fill")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Providers & Models

private struct ProvidersSettingsTab: View {
    @Bindable var session: DesktopSession
    @State private var editingAPIKey: String = ""
    @State private var keySavedBadge = false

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

    private var discoveredModels: [DiscoveredCatalogModel] {
        session.preferences.discoveredModelsByProfile[session.preferences.selectedProfileID] ?? []
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Picker("Active Profile", selection: $session.preferences.selectedProfileID) {
                        ForEach(session.preferences.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    .onChange(of: session.preferences.selectedProfileID) { _, _ in
                        session.log.resetConnectionHealth()
                        loadKey()
                    }

                    Menu("Add Preset…") {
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
                    .help("Add a curated provider preset without replacing existing profiles")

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
                    .help("Add new engine profile")
                }

                TextField("Profile Name", text: activeProfileBinding.name)

                Picker("Protocol", selection: activeProfileBinding.provider) {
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

                TextField("Base URL", text: activeProfileBinding.baseURL)
                    .font(.system(.body, design: .monospaced))

                LabeledContent("Model ID") {
                    HStack(spacing: 8) {
                        TextField("Model ID", text: Binding(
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
                                Label("Refresh Models", systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(session.preferences.isRefreshingModels)
                        .help("Discover available models and supported reasoning levels from /models")
                    }
                }

                if !discoveredModels.isEmpty {
                    Picker(
                        "Discovered Models",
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

                if let status = session.preferences.modelCatalogStatus, !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if session.preferences.activeProfile.provider.supportsNativeVoiceStream {
                    TextField("Voice Name", text: activeProfileBinding.voiceName)
                }

                LabeledContent("Credentials") {
                    if isLocalEndpoint {
                        Label("Local gateway · No key required", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 8) {
                            SecureField("API Key (macOS Keychain)", text: $editingAPIKey)
                                .frame(minWidth: 210)
                            Button("Save") {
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
                    "Reasoning Effort",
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

                if let supported = session.preferences.activeProfile.supportedEffortLevels, !supported.isEmpty {
                    Text("Supported by model: \(supported.map(\.displayName).joined(separator: " · "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Stepper(
                    "Max autonomous steps per turn: \(session.preferences.activeProfile.maxStepsPerTurn)",
                    value: activeProfileBinding.maxStepsPerTurn,
                    in: 1...60
                )
            } header: {
                Label("Engine Profile", systemImage: "cpu")
            }

            Section {
                LabeledContent("Max Image Dimension") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { Double(session.preferences.captureSettings.maxDimension) },
                                set: { session.preferences.captureSettings.maxDimension = Int($0) }
                            ),
                            in: 720...2560,
                            step: 160
                        )
                        .frame(width: 190)
                        Text("\(session.preferences.captureSettings.maxDimension) px")
                            .font(.caption.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }
                }

                LabeledContent("JPEG Quality") {
                    HStack {
                        Slider(value: $session.preferences.captureSettings.jpegQuality, in: 0.35...0.95)
                            .frame(width: 190)
                        Text(String(format: "%.0f%%", session.preferences.captureSettings.jpegQuality * 100))
                            .font(.caption.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }
                }

                LabeledContent("Realtime Video FPS") {
                    HStack {
                        Slider(value: $session.preferences.captureSettings.fps, in: 0.5...5.0, step: 0.5)
                            .frame(width: 190)
                        Text(String(format: "%.1f fps", session.preferences.captureSettings.fps))
                            .font(.caption.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }
                }
            } header: {
                Label("Capture & Encoding", systemImage: "film")
            }

            Section {
                TextEditor(text: activeProfileBinding.customInstructions)
                    .font(.system(size: 12.5))
                    .frame(minHeight: 76)
            } header: {
                Label("Custom Instructions", systemImage: "text.alignleft")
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

// MARK: - Appearance

private struct AppearanceSettingsTab: View {
    @Bindable var session: DesktopSession

    var body: some View {
        Form {
            Section {
                AppearanceLivePreviewCard(
                    cursorTreatment: session.preferences.cursorTreatment,
                    blossomTiming: session.preferences.blossomTiming
                )
            } header: {
                Label("Live Preview", systemImage: "eye")
            }

            Section {
                Picker("Agent Cursor Treatment", selection: Binding(
                    get: { session.preferences.cursorTreatment },
                    set: {
                        session.preferences.cursorTreatment = $0
                        session.applyPreferencesToSubsystems()
                    }
                )) {
                    ForEach(CursorTreatment.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }

                Picker("Blossom Voice Timing", selection: Binding(
                    get: { session.preferences.blossomTiming },
                    set: {
                        session.preferences.blossomTiming = $0
                        session.applyPreferencesToSubsystems()
                    }
                )) {
                    ForEach(BlossomTimingPreset.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }

                LabeledContent("Composer Top Offset") {
                    HStack {
                        Slider(value: $session.preferences.composerTopOffset, in: 8...120, step: 4)
                            .frame(width: 190)
                        Text("\(Int(session.preferences.composerTopOffset)) pt")
                            .font(.caption.monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            } header: {
                Label("Blossom HUD & Cursor", systemImage: "sparkles")
            }

            Section {
                Toggle("Smooth pen and eraser ink strokes", isOn: Binding(
                    get: { session.preferences.drawingSmoothing },
                    set: {
                        session.preferences.drawingSmoothing = $0
                        session.applyPreferencesToSubsystems()
                    }
                ))

                LabeledContent("Ink Playback Speed") {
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
                Label("Screen Annotations & Ink", systemImage: "pencil.tip")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shortcut Recorder Button

private struct ShortcutCaptureButton: View {
    @Binding var shortcut: GlobalShortcut
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording { stopRecording() } else { startRecording() }
        } label: {
            Text(isRecording ? "Press shortcut… (Esc cancels)" : shortcut.displayString)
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
