import AppKit
import DesktopCapture
import Security
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

struct LocalMacSettingsTab: View {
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

                    LabeledContent("Silence Commit Delay") {
                        Stepper(
                            "\(session.preferences.localVoiceASR.silenceCommitMilliseconds) ms",
                            value: Binding(
                                get: { session.preferences.localVoiceASR.silenceCommitMilliseconds },
                                set: {
                                    session.preferences.localVoiceASR.silenceCommitMilliseconds = max(300, min(3000, $0))
                                    session.applyPreferencesToSubsystems()
                                }
                            ),
                            in: 300...3000,
                            step: 100
                        )
                    }

                    Toggle("Auto-start local qwen-asr server when microphone is clicked", isOn: $session.preferences.localVoiceASR.autoStartLocalServer)
                    Toggle("Speak replies locally (AVSpeechSynthesizer)", isOn: $session.preferences.localVoiceASR.speakReplies)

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

struct RecordingsSettingsTab: View {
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

struct ProvidersSettingsTab: View {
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
}

// MARK: - Appearance

struct AppearanceSettingsTab: View {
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

struct ShortcutCaptureButton: View {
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
