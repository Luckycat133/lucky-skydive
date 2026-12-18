import AppKit
import DesktopCapture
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
        case .general: return "gearshape"
        case .localMac: return "laptopcomputer"
        case .recordings: return "record.circle"
        case .providers: return "cpu"
        case .appearance: return "sparkles"
        }
    }
}

struct SkydiveSettingsView: View {
    @Bindable var session: DesktopSession
    var onOpenOnboarding: () -> Void

    @State private var selectedPage: SettingsPage = .general
    @State private var showResetMemoryAlert = false

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: $selectedPage) { page in
                Label(page.title, systemImage: page.icon)
                    .tag(page)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 185, max: 210)
        } detail: {
            ScrollView {
                Group {
                    switch selectedPage {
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
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 700, minHeight: 500)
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
    @State private var recordingLauncherKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("General")
                .font(.title2.bold())

            GroupBox("Shortcuts & Activation") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Show / Hide Skydive Composer")
                                .font(.headline)
                            Text("Press anywhere on macOS to summon or dismiss Skydive.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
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

                    Divider()

                    HStack {
                        VStack(alignment: .leading) {
                            Text("Emergency Stop Shortcut")
                                .font(.headline)
                            Text("Double-pressing Escape also stops Skydive immediately at any time.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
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

                    Divider()

                    Toggle("Start in Voice Mode when opened via shortcut", isOn: $session.preferences.opensWithVoice)
                }
                .padding(8)
            }

            GroupBox("Safety Guardian") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Safety confirmation policy", selection: $session.preferences.safetyStrictness) {
                        ForEach(SafetyStrictness.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    Text("Moving your mouse or typing while Skydive is acting automatically pauses and returns control to you.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("Setup & Memory") {
                HStack(spacing: 12) {
                    Button("Open Setup & Permissions Guide") {
                        onOpenOnboarding()
                    }
                    Button("Reset Skydive's Memory…", role: .destructive) {
                        showResetMemoryAlert = true
                    }
                }
                .padding(8)
            }
        }
    }
}

// MARK: - Local Mac

private struct LocalMacSettingsTab: View {
    @Bindable var session: DesktopSession
    @State private var displays: [LocalDisplayInfo] = DisplaySelection.currentDisplays()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Local Mac")
                .font(.title2.bold())

            GroupBox("Display & Capture") {
                VStack(alignment: .leading, spacing: 12) {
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
                        Button("Refresh") {
                            displays = DisplaySelection.currentDisplays()
                        }
                    }

                    Toggle("Include Accessibility Tree Context (AXUIElement)", isOn: $session.preferences.includeAccessibilityTree)
                    Toggle("Let the model see Skydive’s own UI", isOn: $session.preferences.captureSettings.includeSkydiveUI)
                    Toggle("Composite cursor into captured frames", isOn: $session.preferences.captureSettings.compositeCursor)
                }
                .padding(8)
            }

            GroupBox("Pointer & Keyboard Control") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Cursor Speed Preset", selection: Binding(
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

                    HStack {
                        Text("Pre-Click Review Pause")
                        Spacer()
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

                    Toggle("Enable macOS Symbolic Hotkeys (Mission Control, Spotlight, Screenshots)", isOn: Binding(
                        get: { session.preferences.inputSettings.symbolicHotKeysEnabled },
                        set: {
                            session.preferences.inputSettings.symbolicHotKeysEnabled = $0
                            session.applyPreferencesToSubsystems()
                        }
                    ))
                    Toggle("Keep synthetic cursor below macOS menu bar", isOn: $session.preferences.inputSettings.keepMouseBelowMenuBar)
                    Toggle("Avoid Dock edges", isOn: $session.preferences.inputSettings.avoidDock)
                }
                .padding(8)
            }

            GroupBox("macOS Permissions") {
                PermissionGuidePanel(manager: session.permissions, includeMicrophone: true)
                    .padding(6)
            }
        }
    }
}

// MARK: - Recordings

private struct RecordingsSettingsTab: View {
    @Bindable var session: DesktopSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Recordings")
                .font(.title2.bold())

            GroupBox("Session Video Capture") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Save task recordings (MP4)", isOn: $session.preferences.recordingConfig.enabled)
                    Toggle("Include microphone audio in recordings", isOn: $session.preferences.recordingConfig.includeMicrophone)
                        .disabled(!session.preferences.recordingConfig.enabled)

                    HStack {
                        Text("Folder:")
                        Text(session.preferences.recordingConfig.directoryPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Open Recordings Folder") {
                            let url = URL(fileURLWithPath: session.preferences.recordingConfig.directoryPath)
                            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .padding(8)
            }
        }
    }
}

// MARK: - Providers & Developer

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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Providers & Models")
                    .font(.title2.bold())
                Spacer()
                Button {
                    let custom = EngineProfile(
                        name: "Custom Profile",
                        provider: .openAICompatible,
                        baseURL: "https://api.openai.com/v1",
                        model: "gpt-4o"
                    )
                    session.preferences.profiles.append(custom)
                    session.preferences.selectedProfileID = custom.id
                    loadKey()
                } label: {
                    Label("Add Profile", systemImage: "plus")
                }
            }

            GroupBox("Active Engine Profile") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Profile", selection: $session.preferences.selectedProfileID) {
                        ForEach(session.preferences.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    .onChange(of: session.preferences.selectedProfileID) { _, _ in
                        loadKey()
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
                        session.preferences.activeProfile = p
                    }

                    TextField("Base URL / WebSocket Endpoint", text: activeProfileBinding.baseURL)
                        .font(.system(.body, design: .monospaced))

                    TextField("Model ID", text: activeProfileBinding.model)
                        .font(.system(.body, design: .monospaced))

                    if session.preferences.activeProfile.provider.supportsNativeVoiceStream {
                        TextField("Voice Name (e.g. alloy, verse, Aoede)", text: activeProfileBinding.voiceName)
                    }

                    HStack {
                        SecureField("API Key (stored securely in macOS Keychain)", text: $editingAPIKey)
                        Button("Save Key") {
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

                    Picker("Reasoning Effort", selection: activeProfileBinding.reasoningEffort) {
                        ForEach(ReasoningEffort.allCases) { eff in
                            Text(eff.displayName).tag(eff)
                        }
                    }

                    Stepper(
                        "Max autonomous steps per turn: \(session.preferences.activeProfile.maxStepsPerTurn)",
                        value: activeProfileBinding.maxStepsPerTurn,
                        in: 1...60
                    )
                }
                .padding(8)
            }

            GroupBox("Capture & Encoding Tuning") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Max Image Dimension: \(session.preferences.captureSettings.maxDimension) px")
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { Double(session.preferences.captureSettings.maxDimension) },
                                set: { session.preferences.captureSettings.maxDimension = Int($0) }
                            ),
                            in: 720...2560,
                            step: 160
                        )
                        .frame(width: 220)
                    }

                    HStack {
                        Text(String(format: "JPEG Quality: %.0f%%", session.preferences.captureSettings.jpegQuality * 100))
                        Spacer()
                        Slider(value: $session.preferences.captureSettings.jpegQuality, in: 0.35...0.95)
                            .frame(width: 220)
                    }

                    HStack {
                        Text(String(format: "Realtime Video FPS: %.1f fps", session.preferences.captureSettings.fps))
                        Spacer()
                        Slider(value: $session.preferences.captureSettings.fps, in: 0.5...5.0, step: 0.5)
                            .frame(width: 220)
                    }
                }
                .padding(8)
            }

            GroupBox("Custom Instructions") {
                TextEditor(text: activeProfileBinding.customInstructions)
                    .font(.system(size: 12.5))
                    .frame(minHeight: 80)
                    .padding(4)
            }
        }
        .onAppear {
            loadKey()
        }
    }

    private func loadKey() {
        editingAPIKey = session.preferences.apiKey(for: session.preferences.selectedProfileID)
    }
}

// MARK: - Appearance

private struct AppearanceSettingsTab: View {
    @Bindable var session: DesktopSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Appearance")
                .font(.title2.bold())

            GroupBox("Agent Cursor & Blossom HUD") {
                VStack(alignment: .leading, spacing: 12) {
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

                    HStack {
                        Text("Composer Top Offset: \(Int(session.preferences.composerTopOffset)) pt")
                        Spacer()
                        Slider(value: $session.preferences.composerTopOffset, in: 8...120, step: 4)
                            .frame(width: 220)
                    }
                }
                .padding(8)
            }

            GroupBox("Screen Annotations & Ink") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Smooth pen and eraser ink strokes", isOn: Binding(
                        get: { session.preferences.drawingSmoothing },
                        set: {
                            session.preferences.drawingSmoothing = $0
                            session.applyPreferencesToSubsystems()
                        }
                    ))

                    HStack {
                        Text(String(format: "Ink Playback Speed: %.1f×", session.preferences.drawingSpeedMultiplier))
                        Spacer()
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
                        .frame(width: 220)
                    }
                }
                .padding(8)
            }
        }
    }
}

// MARK: - Shortcut Recorder Button

private struct ShortcutCaptureButton: View {
    @Binding var shortcut: GlobalShortcut
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? "Press shortcut… (Esc cancels)" : shortcut.displayString)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 /* Escape */ && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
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
