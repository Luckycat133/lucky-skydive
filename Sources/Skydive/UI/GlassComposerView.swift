import AppKit
import AVFoundation
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI
import UniformTypeIdentifiers

/// Authentic minimal Skydive Liquid-Glass Composer & Blossom Activity Platter HUD.
/// Faithfully models Skydive's real visual states:
/// - `.expanded`: Single pristine Liquid-Glass capsule (`NSGlassEffectView`) with sky-blue focus ring,
///   `"Skydive"` input, delicate outline mic button, circular white `[■]` stop button when active,
///   hover-revealed glass `×`, and separate floating activity platters underneath.
/// - `.collapsed`: Iconic 6-petal icy-cyan Metal Blossom tucked into the top edge of a translucent
///   `"Listening [■]"` / task-title Liquid-Glass pill.
/// - `.orb`: Pure breathing 6-petal icy-cyan Metal Blossom.
struct GlassComposerView: View {
    @Bindable var session: DesktopSession
    var onOpenSettings: () -> Void
    var onOpenInspector: () -> Void
    var onOpenNotes: () -> Void
    var onOpenHistory: () -> Void = {}
    var onHidePanel: () -> Void
    var onContentHeightChanged: ((CGFloat) -> Void)? = nil

    @FocusState private var editorFocused: Bool
    @State private var historyIndex: Int?
    @State private var submitPulse = 0
    @State private var submittedInkText = ""
    @State private var submittedInkTrigger = 0
    @State private var isDropTargeted = false

    private let skydiveCobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)
    private let skydiveSkyRing = Color(red: 0.24, green: 0.58, blue: 1.00)
    private let blossomGlowCyan = Color(red: 0.22, green: 0.68, blue: 1.00)
    private let adaptiveGlassTint = Color(nsColor: .windowBackgroundColor).opacity(0.22)

    private var currentReasoningEffort: ReasoningEffort {
        session.preferences.activeProfile.effectiveReasoningEffort
    }

    private func setReasoningEffort(_ effort: ReasoningEffort) {
        if let idx = session.preferences.profiles.firstIndex(where: { $0.id == session.preferences.selectedProfileID }) {
            let available = session.preferences.profiles[idx].availableEffortLevels
            session.preferences.profiles[idx].reasoningEffort = effort.clamped(to: available)
        }
    }

    private var isWorkingOrVoice: Bool {
        session.runState == .working || session.runState == .connecting || session.isVoiceActive
    }

    private var hasDraftText: Bool {
        !session.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSubmit: Bool {
        hasDraftText || !session.pendingAttachments.isEmpty
    }

    private var pillStatusLabel: String {
        if session.isTranscribingLocalVoice { return "Transcribing…" }
        if session.runState == .working { return session.statusHeadline }
        if session.isVoiceActive {
            if session.isMicrophoneMuted { return "Muted" }
            if session.isAssistantSpeaking { return "Speaking…" }
            if session.isUserSpeaking { return "Hearing you…" }
            return session.isLocalVoiceMode ? "Listening · Duplex" : "Listening"
        }
        // When idle with an AssistantReplyPlatter already showing the full summary
        // below, keep the Blossom pill compact ("Done") rather than duplicating a
        // truncated 80-char sentence inside the tiny status pill.
        if session.runState == .idle && !session.lastAssistantReply.isEmpty {
            return "Done"
        }
        return session.statusHeadline
    }

    /// Active task titles get the metallic `TitleShimmer` sheen while the agent works.
    private var isWorkingOnTask: Bool {
        session.runState == .working || session.runState == .connecting
    }

    /// Submits the draft with a tactile press → recoil pulse and GPU `SubmittedInk.metal` dissolve sweep.
    private func submitWithPulse() {
        let trimmed = session.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !session.pendingAttachments.isEmpty else { return }
        if trimmed.isEmpty {
            submittedInkText = session.pendingAttachments.count == 1
                ? session.pendingAttachments[0].displayName
                : "\(session.pendingAttachments.count) attachments"
        } else {
            submittedInkText = trimmed
        }
        submittedInkTrigger &+= 1
        submitPulse &+= 1
        session.submitPrompt()
    }

    /// Every platter that currently *wants* a row; `ActivityPlatterModel` bounds what is shown.
    private var activityPlatters: ActivityPlatterModel {
        var candidates: Set<ActivityPlatterKind> = []
        if session.pendingGuardianAssessment != nil { candidates.insert(.guardian) }
        if session.pendingClickReview != nil { candidates.insert(.clickReview) }
        if session.glassForm == .expanded && isWorkingOrVoice && !session.statusHeadline.isEmpty {
            candidates.insert(.taskTitle)
        }
        if session.glassForm != .orb &&
            (session.log.connectionStatus == .slow || session.log.connectionStatus == .degraded) {
            candidates.insert(.connectionWarning)
        }
        if !session.lastAssistantReply.isEmpty && session.glassForm != .orb { candidates.insert(.assistantReply) }
        if !session.queuedTasks.isEmpty { candidates.insert(.queuedTasks) }
        if session.annotationCount > 0 { candidates.insert(.annotations) }
        if session.showsUsagePlatter && session.glassForm != .orb { candidates.insert(.usage) }
        let hasNotice = !(session.noticeMessage ?? "").isEmpty
        return ActivityPlatterModel(candidates: candidates, hasNotice: hasNotice)
    }

    var body: some View {
        let platters = activityPlatters
        Group {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: 14) {
                    composerStack(platters: platters)
                }
            } else {
                composerStack(platters: platters)
            }
            #else
            composerStack(platters: platters)
            #endif
        }
        .padding(.horizontal, 52)
        .padding(.vertical, 16)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            onContentHeightChanged?(newHeight)
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: session.glassForm)
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: isWorkingOrVoice)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: platters)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingAttachments)
        .animation(.spring(response: 0.24, dampingFraction: 0.85), value: isDropTargeted)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingGuardianAssessment?.id)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingClickReview?.id)
        .animation(.easeInOut(duration: 0.2), value: session.noticeMessage)
    }

    @ViewBuilder
    private func composerStack(platters: ActivityPlatterModel) -> some View {
        VStack(spacing: 10) {
            composerHeader
                .contextMenu { composerContextMenu }

            // Bounded floating Activity Platters beneath the header: ≤ 2 primary rows + 1 notice.
            ForEach(platters.primaryRows, id: \.self) { kind in
                activityPlatter(kind)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if platters.showsNotice, let notice = session.noticeMessage {
                GlassNoticePillView(
                    message: notice,
                    isError: session.runState == .error,
                    action: GlassNoticeAction.infer(
                        from: notice,
                        microphoneStatus: AVCaptureDevice.authorizationStatus(for: .audio)
                    ),
                    recovery: session.pendingIssueRecovery,
                    onAction: performNoticeAction,
                    onRetry: { session.retryLastFailedTask() },
                    onSwitchAndRetry: { session.switchToFallbackModelAndRetry() },
                    onDismiss: {
                        session.noticeMessage = nil
                        session.pendingIssueRecovery = nil
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder
    private func activityPlatter(_ kind: ActivityPlatterKind) -> some View {
        switch kind {
        case .guardian:
            if let assessment = session.pendingGuardianAssessment {
                GuardianCardView(
                    assessment: assessment,
                    onApprove: { session.approveGuardianAction() },
                    // "Stop Task" ends the whole run (and resolves the pending check as denied).
                    onDeny: { session.stopEverything(reason: "Stopped at safety check") }
                )
            }
        case .clickReview:
            if let review = session.pendingClickReview {
                ClickPausePillView(
                    review: review,
                    onContinue: { session.continuePendingClick() },
                    onCancel: { session.cancelPendingClick() }
                )
            }
        case .taskTitle:
            FloatingTaskTitlePill(title: session.statusHeadline, shimmering: isWorkingOnTask)
        case .connectionWarning:
            SlowConnectionPillView(
                status: session.log.connectionStatus,
                reason: session.log.slowConnectionReason
            )
        case .assistantReply:
            AssistantReplyPlatter(
                text: session.lastAssistantReply,
                onDismiss: { session.lastAssistantReply = "" }
            )
        case .queuedTasks:
            QueuedTasksPlatter(
                tasks: session.queuedTasks,
                onPromote: { session.promoteQueuedTask($0) },
                onCancel: { session.cancelQueuedTask($0) }
            )
        case .annotations:
            AnnotationPillView(
                count: session.annotationCount,
                onClear: { session.clearAnnotations() }
            )
        case .usage:
            UsageActivityPillView(
                summary: session.sessionUsageSummary,
                onDismiss: { session.showsUsagePlatter = false }
            )
        }
    }

    private func performNoticeAction(_ action: GlassNoticeAction) {
        switch action {
        case .permission(let kind, _):
            session.permissions.request(kind)
        case .appSettings:
            onOpenSettings()
        }
        session.noticeMessage = nil
    }

    @ViewBuilder
    private var composerHeader: some View {
        ZStack(alignment: .top) {
            Group {
                switch session.glassForm {
                case .orb:
                    blossomOrbView
                case .collapsed:
                    blossomWithActivityPillView
                case .expanded:
                    expandedLiquidGlassCapsule
                }
            }

            // Mounted at header scope so the 0.42s SubmittedInk.metal dissolve sweep plays
            // uninterrupted even when idle submit transitions immediately to `.collapsed`.
            SubmittedInkOverlayView(text: submittedInkText, trigger: submittedInkTrigger)
                .frame(width: 404, height: 42)
                .clipShape(Capsule())
                .allowsHitTesting(false)
        }
    }

    // MARK: - State 1: Pure 6-Petal Icy-Cyan Blossom Orb

    private var blossomOrbView: some View {
        Button {
            session.glassForm = .expanded
            editorFocused = true
        } label: {
            BlossomMetalSurface(
                voiceActive: session.isVoiceActive,
                working: session.runState == .working,
                speechLevel: session.speechLevel,
                isOrb: true,
                showsCenterMark: true
            )
            .frame(width: 78, height: 78)
            .shadow(color: blossomGlowCyan.opacity(isWorkingOrVoice ? 0.36 : 0.22), radius: 16, y: 6)
        }
        .buttonStyle(.plain)
        .help("Open Skydive (\(session.preferences.launcherShortcut.displayString))")
    }

    // MARK: - State 2: 6-Petal Blossom Tucked Into Floating Liquid Glass Pill

    private var blossomWithActivityPillView: some View {
        VStack(spacing: -8) {
            Button {
                session.glassForm = .expanded
                editorFocused = true
            } label: {
                BlossomMetalSurface(
                    voiceActive: session.isVoiceActive || session.runState == .connecting,
                    working: session.runState == .working,
                    speechLevel: session.speechLevel,
                    isOrb: true,
                    showsCenterMark: true
                )
                .frame(width: 78, height: 78)
                .shadow(color: blossomGlowCyan.opacity(isWorkingOrVoice ? 0.34 : 0.22), radius: 16, y: 6)
            }
            .buttonStyle(.plain)
            .zIndex(2)

            HStack(spacing: 10) {
                if session.isVoiceActive && session.isMicrophoneMuted {
                    Button {
                        session.toggleMicrophoneMute()
                    } label: {
                        Image(systemName: "mic.slash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                    .help("Unmute microphone")
                }

                Text(pillStatusLabel)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 260)
                    .titleShimmer(active: isWorkingOnTask && !session.isTranscribingLocalVoice)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        session.glassForm = .expanded
                        editorFocused = true
                    }

                // Compact live mic / GlassMicrophoneWaveform toggle right inside the collapsed pill
                // so users can talk to steer an active run (or interrupt spoken replies) anytime.
                Button {
                    session.toggleVoiceMode()
                } label: {
                    if session.isVoiceActive {
                        GlassMicrophoneWaveform(
                            speechLevel: session.speechLevel,
                            isUserSpeaking: session.isUserSpeaking,
                            isAssistantSpeaking: session.isAssistantSpeaking,
                            isMuted: session.isMicrophoneMuted
                        )
                        .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "mic")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .frame(width: 24, height: 24)
                    }
                }
                .buttonStyle(.plain)
                .help(session.isVoiceActive ? "Stop voice mode" : "Start full-duplex voice")

                if isWorkingOrVoice {
                    SkydiveWhiteStopButton(diameter: 26, squareSize: 9) {
                        if session.runState == .working && session.isVoiceActive {
                            session.stopCurrentTaskKeepVoice(reason: "Stopped task from pill")
                        } else {
                            session.stopEverything(reason: "Stopped from pill")
                        }
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, isWorkingOrVoice ? 7 : 10)
            .padding(.vertical, 7)
            .skydiveGlassCapsule(style: .regular, tint: adaptiveGlassTint)
            .shadow(color: Color.black.opacity(0.20), radius: 16, y: 6)
            .zIndex(1)
        }
    }

    // MARK: - State 3: Minimal Single-Line Liquid Glass Composer Capsule

    private var expandedLiquidGlassCapsule: some View {
        VStack(spacing: 7) {
            GlassHoverClose(onClose: onHidePanel) {
                HStack(alignment: .center, spacing: 10) {
                    TextField("Skydive", text: $session.draftText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16, weight: .regular))
                        .lineLimit(1...4)
                        .focused($editorFocused)
                        .onSubmit {
                            submitWithPulse()
                        }
                        .onKeyPress(.upArrow) {
                            guard session.draftText.isEmpty || historyIndex != nil, !session.promptHistory.isEmpty else {
                                return .ignored
                            }
                            let nextIdx = historyIndex.map { max(0, $0 - 1) } ?? (session.promptHistory.count - 1)
                            historyIndex = nextIdx
                            session.draftText = session.promptHistory[nextIdx]
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            guard let idx = historyIndex else { return .ignored }
                            if idx + 1 < session.promptHistory.count {
                                historyIndex = idx + 1
                                session.draftText = session.promptHistory[idx + 1]
                            } else {
                                historyIndex = nil
                                session.draftText = ""
                            }
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            if isWorkingOrVoice {
                                session.stopEverything(reason: "Escape pressed")
                            } else {
                                session.glassForm = .collapsed
                            }
                            return .handled
                        }

                    // Compact reasoning effort gauge (`composer-gauge-*`) beside the mic button
                    reasoningGaugeMenu

                    // Delicate thin-stroke microphone button (transitions to live GlassMicrophoneWaveform when active)
                    Button {
                        session.toggleVoiceMode()
                    } label: {
                        if session.isVoiceActive {
                            GlassMicrophoneWaveform(
                                speechLevel: session.speechLevel,
                                isUserSpeaking: session.isUserSpeaking,
                                isAssistantSpeaking: session.isAssistantSpeaking,
                                isMuted: session.isMicrophoneMuted
                            )
                            .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: "mic")
                                .font(.system(size: 16.5, weight: .light))
                                .foregroundStyle(Color.primary.opacity(0.88))
                                .frame(width: 28, height: 28)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(session.isVoiceActive ? "Stop voice mode" : "Speak to Skydive")

                    if canSubmit {
                        Button {
                            submitWithPulse()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(skydiveCobalt)
                        }
                        .buttonStyle(.plain)
                        .help(session.runState == .working ? "Steer running task (Return)" : "Send instruction (Return)")
                        .transition(.scale.combined(with: .opacity))
                    }

                    if isWorkingOrVoice {
                        SkydiveWhiteStopButton(diameter: 28, squareSize: 9.5) {
                            if session.runState == .working && session.isVoiceActive {
                                session.stopCurrentTaskKeepVoice(reason: "Stopped task")
                            } else {
                                session.stopEverything(reason: "Stopped by user")
                            }
                        }
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, (isWorkingOrVoice || canSubmit) ? 9 : 14)
                .padding(.vertical, 8)
                .frame(width: 404, alignment: .leading)
                .frame(minHeight: 42)
                .skydiveGlassCapsule(style: .regular, tint: adaptiveGlassTint)
                .overlay {
                    dropOutlineOverlay
                }
                .shadow(
                    color: isDropTargeted
                        ? skydiveSkyRing.opacity(0.46)
                        : (editorFocused ? skydiveSkyRing.opacity(0.28) : Color.black.opacity(0.20)),
                    radius: isDropTargeted ? 20 : (editorFocused ? 16 : 18),
                    y: isDropTargeted ? 4 : (editorFocused ? 5 : 8)
                )
                .submitRecoil(trigger: submitPulse)
            }

            if !session.pendingAttachments.isEmpty {
                ComposerAttachmentChipsBar(
                    attachments: session.pendingAttachments,
                    onRemove: { session.removeAttachment(id: $0) }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onDrop(
            of: [.fileURL, .image, .png, .jpeg, .tiff, .utf8PlainText],
            isTargeted: $isDropTargeted
        ) { providers in
            handleComposerDrop(providers)
        }
        .onAppear {
            editorFocused = true
        }
    }

    @ViewBuilder
    private var dropOutlineOverlay: some View {
        if isDropTargeted {
            ZStack {
                Capsule()
                    .fill(skydiveSkyRing.opacity(0.11))
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color(red: 0.36, green: 0.78, blue: 1.00),
                                skydiveSkyRing,
                                Color(red: 0.42, green: 0.76, blue: 1.00)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 2.5
                    )
                    .shadow(color: blossomGlowCyan.opacity(0.65), radius: 6)
            }
            .allowsHitTesting(false)
        } else if editorFocused {
            Capsule()
                .strokeBorder(skydiveSkyRing.opacity(0.92), lineWidth: 2.0)
                .allowsHitTesting(false)
        }
    }

    private func presentFileAttachmentPicker() {
        let panel = NSOpenPanel()
        panel.title = "Attach Files to Skydive"
        panel.prompt = "Attach"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            session.attachFiles(panel.urls)
        }
    }

    private func handleComposerDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        let imageTypes: [UTType] = [.png, .jpeg, .tiff, .image]

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let url = item as? URL {
                        resolvedURL = url
                    } else if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let str = item as? String {
                        resolvedURL = URL(string: str)
                    } else {
                        resolvedURL = nil
                    }
                    guard let resolvedURL else { return }
                    Task { @MainActor in
                        session.attachFiles([resolvedURL])
                    }
                }
            } else if let matchedType = imageTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
                accepted = true
                let suggestedName = provider.suggestedName
                provider.loadDataRepresentation(forTypeIdentifier: matchedType.identifier) { data, _ in
                    guard let data, !data.isEmpty else { return }
                    Task { @MainActor in
                        _ = session.attachImageData(data, name: suggestedName)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                accepted = true
                let suggestedName = provider.suggestedName
                provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
                    guard let data, let text = String(data: data, encoding: .utf8) else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task { @MainActor in
                        if let url = URL(string: trimmed), url.isFileURL {
                            session.attachFiles([url])
                        } else if trimmed.contains("\n") || trimmed.count > 160 {
                            _ = session.attachTextSnippet(trimmed, name: suggestedName)
                        } else if session.draftText.isEmpty {
                            session.draftText = trimmed
                        } else {
                            session.draftText += " " + trimmed
                        }
                    }
                }
            }
        }
        return accepted
    }

    private var quickModelChoices: [DiscoveredCatalogModel] {
        let active = session.preferences.activeProfile
        let fallbackActive = DiscoveredCatalogModel(
            id: active.model,
            displayName: active.model,
            effortLevels: active.availableEffortLevels
        )
        guard let discovered = session.preferences.discoveredModelsByProfile[active.id], !discovered.isEmpty else {
            return [fallbackActive]
        }
        let isOpenRouterFree = active.baseURL.lowercased().contains("openrouter.ai")
            && (active.model.hasSuffix(":free") || active.model == "openrouter/free")
        let filtered: [DiscoveredCatalogModel]
        if isOpenRouterFree {
            let freeOnly = discovered.filter { $0.id.hasSuffix(":free") || $0.id == "openrouter/free" }
            filtered = freeOnly.isEmpty ? discovered : freeOnly
        } else {
            filtered = discovered
        }
        // Keep the floating Composer menu crisp and fast (max 12 items, active model always included).
        var limited = Array(filtered.prefix(12))
        if !limited.contains(where: { $0.id == active.model }) {
            let activeEntry = filtered.first(where: { $0.id == active.model }) ?? fallbackActive
            limited.insert(activeEntry, at: 0)
            if limited.count > 12 { limited.removeLast() }
        }
        return limited
    }

    private var reasoningGaugeMenu: some View {
        let active = session.preferences.activeProfile
        let iconImage = ReasoningGaugeIcon.menuImage(for: currentReasoningEffort)
        let availableEfforts = active.availableEffortLevels
        let models = quickModelChoices
        return Menu {
            if availableEfforts.count > 1 || availableEfforts != [.none] {
                Section("Reasoning Effort") {
                    ForEach(availableEfforts) { effort in
                        Button {
                            setReasoningEffort(effort)
                        } label: {
                            if effort == currentReasoningEffort {
                                Label(effort.displayName, systemImage: "checkmark")
                            } else {
                                Text(effort.displayName)
                            }
                        }
                    }
                }
                Divider()
            }

            Section("Provider Profile") {
                ForEach(session.preferences.profiles) { profile in
                    let label = profile.name.hasSuffix(profile.model)
                        ? profile.name
                        : "\(profile.name) (\(profile.model))"
                    Button {
                        if session.preferences.selectedProfileID != profile.id {
                            session.preferences.selectedProfileID = profile.id
                            session.log.resetConnectionHealth()
                            if session.runState == .error {
                                session.runState = .idle
                                session.statusHeadline = "Ready"
                                session.noticeMessage = nil
                            }
                        }
                        Task { await session.preferences.refreshModelsForActiveProfile() }
                    } label: {
                        if profile.id == active.id {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }

            Divider()

            Section("Model (\(active.name))") {
                ForEach(models) { item in
                    Button {
                        if item.id != active.model {
                            session.preferences.applyDiscoveredModel(item, toProfileID: active.id)
                            session.log.resetConnectionHealth()
                            if session.runState == .error {
                                session.runState = .idle
                                session.statusHeadline = "Ready"
                                session.noticeMessage = nil
                            }
                        }
                    } label: {
                        if item.id == active.model {
                            Label(item.displayName, systemImage: "checkmark")
                        } else {
                            Text(item.displayName)
                        }
                    }
                }
                Button {
                    Task { await session.preferences.refreshModelsForActiveProfile() }
                } label: {
                    Label("Refresh Models…", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Image(nsImage: iconImage)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(active.name) · \(active.model) · Effort: \(currentReasoningEffort.displayName)")
        .accessibilityLabel("Reasoning Effort: \(currentReasoningEffort.displayName)")
    }

    // MARK: - Context Menu (keeps main capsule 100% uncluttered)

    @ViewBuilder
    private var composerContextMenu: some View {
        Menu("Model: \(session.preferences.activeProfile.name)") {
            ForEach(session.preferences.profiles) { profile in
                Button {
                    session.preferences.selectedProfileID = profile.id
                } label: {
                    if profile.id == session.preferences.selectedProfileID {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(profile.name)
                    }
                }
            }
        }

        Menu("Reasoning: \(currentReasoningEffort.displayName)") {
            ForEach(session.preferences.activeProfile.availableEffortLevels) { effort in
                Button {
                    setReasoningEffort(effort)
                } label: {
                    if effort == currentReasoningEffort {
                        Label(effort.displayName, systemImage: "checkmark")
                    } else {
                        Text(effort.displayName)
                    }
                }
            }
        }

        Menu("Safety: \(session.preferences.safetyStrictness.rawValue.capitalized)") {
            ForEach(SafetyStrictness.allCases) { level in
                Button {
                    session.preferences.safetyStrictness = level
                } label: {
                    if level == session.preferences.safetyStrictness {
                        Label(level.displayName, systemImage: "checkmark")
                    } else {
                        Text(level.displayName)
                    }
                }
            }
        }

        Divider()

        Button("Attach File…") {
            presentFileAttachmentPicker()
        }
        Button("Paste Image") {
            if !session.pasteAttachmentFromClipboard() {
                session.noticeMessage = "No image or file found on the clipboard."
            }
        }
        if !session.pendingAttachments.isEmpty {
            Button("Clear Attachments (\(session.pendingAttachments.count))") {
                session.clearAttachments()
            }
        }

        Divider()

        if session.isVoiceActive {
            Button(session.isMicrophoneMuted ? "Unmute Microphone" : "Mute Microphone") {
                session.toggleMicrophoneMute()
            }
        }
        if session.runState == .working && canSubmit {
            Button("Queue Draft as Next Task") {
                session.queuePromptForNextTask()
            }
        }
        Button("New Conversation") {
            session.startNewConversation()
        }
        Button(session.showsUsagePlatter ? "Hide Session Usage Pill" : "Show Session Usage Pill") {
            session.showsUsagePlatter.toggle()
        }
        Button("Collapse to Blossom") { session.glassForm = .collapsed }
        if session.annotationCount > 0 {
            Button("Clear Screen Annotations") { session.clearAnnotations() }
        }

        Divider()

        Button("Memory & Notes…", action: onOpenNotes)
        Button("Session Inspector…", action: onOpenInspector)
        Button("Settings…", action: onOpenSettings)
    }
}

// MARK: - Authentic Skydive Pill Subcomponents

