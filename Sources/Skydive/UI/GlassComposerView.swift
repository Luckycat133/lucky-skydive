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
            if session.runState == .connecting { return session.statusHeadline }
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
        case .retryVoice:
            session.noticeMessage = nil
            if !session.isVoiceActive {
                session.startVoiceMode()
            }
            return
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
                .strokeBorder(skydiveSkyRing.opacity(0.55), lineWidth: 1.25)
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
            let lang = session.preferences.appLanguage
            if availableEfforts.count > 1 || availableEfforts != [.none] {
                Section(L10n.t("menu.reasoning", lang: lang)) {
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

            Section(L10n.t("menu.provider", lang: lang)) {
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
                                session.statusHeadline = L10n.t("status.ready", lang: lang)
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

            Section("\(L10n.t("menu.model", lang: lang)) (\(active.name))") {
                ForEach(models) { item in
                    Button {
                        if item.id != active.model {
                            session.preferences.applyDiscoveredModel(item, toProfileID: active.id)
                            session.log.resetConnectionHealth()
                            if session.runState == .error {
                                session.runState = .idle
                                session.statusHeadline = L10n.t("status.ready", lang: lang)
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
                    Label(L10n.t("btn.refreshModels", lang: lang), systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Image(nsImage: iconImage)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.05), in: Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(active.name) · \(active.model) · \(currentReasoningEffort.displayName)")
        .accessibilityLabel("\(L10n.t("menu.reasoning", lang: session.preferences.appLanguage)): \(currentReasoningEffort.displayName)")
    }

    // MARK: - Context Menu (keeps main capsule 100% uncluttered)

    @ViewBuilder
    private var composerContextMenu: some View {
        let lang = session.preferences.appLanguage
        Menu("\(L10n.t("menu.model", lang: lang)): \(session.preferences.activeProfile.name)") {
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

        Menu("\(L10n.t("menu.reasoning", lang: lang)): \(currentReasoningEffort.displayName)") {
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

        Menu("\(L10n.t("menu.safety", lang: lang)): \(L10n.t("opt.safety.\(session.preferences.safetyStrictness.rawValue)", lang: lang))") {
            ForEach(SafetyStrictness.allCases) { level in
                Button {
                    session.preferences.safetyStrictness = level
                } label: {
                    if level == session.preferences.safetyStrictness {
                        Label(L10n.t("opt.safety.\(level.rawValue)", lang: lang), systemImage: "checkmark")
                    } else {
                        Text(L10n.t("opt.safety.\(level.rawValue)", lang: lang))
                    }
                }
            }
        }

        Divider()

        Button(L10n.t("menu.attachFile", lang: lang)) {
            presentFileAttachmentPicker()
        }
        Button(L10n.t("menu.pasteImage", lang: lang)) {
            if !session.pasteAttachmentFromClipboard() {
                session.noticeMessage = "No image or file found on the clipboard."
            }
        }
        if !session.pendingAttachments.isEmpty {
            Button("\(L10n.t("menu.clearAttachments", lang: lang)) (\(session.pendingAttachments.count))") {
                session.clearAttachments()
            }
        }

        Divider()

        if session.isVoiceActive {
            Button(session.isMicrophoneMuted ? L10n.t("menu.unmuteMic", lang: lang) : L10n.t("menu.muteMic", lang: lang)) {
                session.toggleMicrophoneMute()
            }
        }
        if session.runState == .working && canSubmit {
            Button(L10n.t("menu.queueDraft", lang: lang)) {
                session.queuePromptForNextTask()
            }
        }
        Button(L10n.t("menu.newConversation", lang: lang)) {
            session.startNewConversation()
        }
        Button(session.showsUsagePlatter ? L10n.t("menu.hideUsage", lang: lang) : L10n.t("menu.showUsage", lang: lang)) {
            session.showsUsagePlatter.toggle()
        }
        Button(L10n.t("menu.collapseBlossom", lang: lang)) { session.glassForm = .collapsed }
        if session.annotationCount > 0 {
            Button(L10n.t("menu.clearAnnotations", lang: lang)) { session.clearAnnotations() }
        }

        Divider()

        Button(L10n.t("menu.history", lang: lang), action: onOpenHistory)
        Button(L10n.t("menu.notes", lang: lang), action: onOpenNotes)
        if session.preferences.showsDeveloperSettings {
            Button(L10n.t("menu.inspector", lang: lang), action: onOpenInspector)
        }
        Button(L10n.t("menu.settings", lang: lang), action: onOpenSettings)
    }
}

// MARK: - Authentic Skydive Pill Subcomponents

/// Signature Skydive Stop button: crisp white circle containing a dark navy rounded square.
struct SkydiveWhiteStopButton: View {
    var diameter: CGFloat = 28
    var squareSize: CGFloat = 9.5
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(hovered ? 1.0 : 0.96))
                    .frame(width: diameter, height: diameter)
                    .shadow(color: Color.black.opacity(0.16), radius: 4, y: 1)

                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color(red: 0.10, green: 0.16, blue: 0.34))
                    .frame(width: squareSize, height: squareSize)
            }
            .scaleEffect(hovered ? 1.06 : 1.0)
            .animation(.easeOut(duration: 0.14), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Stop Skydive (or press Escape twice)")
    }
}

private struct FloatingTaskTitlePill: View {
    let title: String
    var shimmering: Bool = false

    var body: some View {
        Text(title)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.95))
            .lineLimit(1)
            .truncationMode(.tail)
            .titleShimmer(active: shimmering)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: 320)
            .clipShape(Capsule())
            .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
            .shadow(color: Color.black.opacity(0.16), radius: 12, y: 5)
    }
}

/// Compact translucent pill surfaced when `session.log.connectionStatus` is `.slow` or `.degraded`.
struct SlowConnectionPillView: View {
    let status: SlowConnectionDetector.Status
    var reason: String? = nil

    private var labelText: String {
        status == .degraded ? "Degraded connection" : "Slow connection"
    }

    private var accentColor: Color {
        status == .degraded ? .orange : .yellow
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(accentColor)
            Text(labelText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.92))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
        .help(reason?.isEmpty == false ? (reason ?? labelText) : labelText)
    }
}

/// Vector reasoning effort speedometer (`composer-gauge-*`) with active arc, angled needle,
/// and subtle cyan/indigo glow for `high`, `extraHigh`, `max`, and `pro`.
struct ReasoningGaugeIcon: View {
    let effort: ReasoningEffort

    private var isBoosted: Bool {
        switch effort {
        case .high, .extraHigh, .max, .pro:
            return true
        case .none, .low, .medium:
            return false
        }
    }

    private var gaugeColor: Color {
        switch effort {
        case .none:
            return Color.primary.opacity(0.55)
        case .low:
            return Color(red: 0.32, green: 0.68, blue: 0.98)
        case .medium:
            return Color(red: 0.22, green: 0.56, blue: 0.98)
        case .high:
            return Color(red: 0.18, green: 0.72, blue: 1.00)
        case .extraHigh:
            return Color(red: 0.24, green: 0.52, blue: 0.98)
        case .max:
            return Color(red: 0.36, green: 0.44, blue: 0.98)
        case .pro:
            return Color(red: 0.44, green: 0.38, blue: 0.98)
        }
    }

    var body: some View {
        let progress = max(0.0, min(1.0, effort.gaugeProgress))
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.54)
            let radius = min(size.width, size.height) * 0.38
            let startDeg = 140.0
            let sweepDeg = 260.0
            let endDeg = startDeg + sweepDeg
            let activeEndDeg = startDeg + sweepDeg * progress

            var track = Path()
            track.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(endDeg),
                clockwise: false
            )
            context.stroke(
                track,
                with: .color(Color.primary.opacity(0.22)),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
            )

            var active = Path()
            active.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(activeEndDeg),
                clockwise: false
            )
            context.stroke(
                active,
                with: .color(gaugeColor),
                style: StrokeStyle(lineWidth: 1.9, lineCap: .round)
            )

            // Needle angled by `effort.gaugeProgress`
            let needleRad = activeEndDeg * .pi / 180.0
            let tip = CGPoint(
                x: center.x + cos(needleRad) * (radius * 0.78),
                y: center.y + sin(needleRad) * (radius * 0.78)
            )
            var needle = Path()
            needle.move(to: center)
            needle.addLine(to: tip)
            context.stroke(
                needle,
                with: .color(isBoosted ? gaugeColor : Color.primary.opacity(0.86)),
                style: StrokeStyle(lineWidth: 1.65, lineCap: .round)
            )

            let pivotRect = CGRect(x: center.x - 1.7, y: center.y - 1.7, width: 3.4, height: 3.4)
            context.fill(Path(ellipseIn: pivotRect), with: .color(isBoosted ? gaugeColor : Color.primary.opacity(0.86)))
        }
        .frame(width: 20, height: 20)
        .shadow(color: isBoosted ? gaugeColor.opacity(0.55) : .clear, radius: isBoosted ? 3.5 : 0)
    }

    static func menuImage(for effort: ReasoningEffort) -> NSImage {
        let size = NSSize(width: 22, height: 22)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let progress = max(0.0, min(1.0, effort.gaugeProgress))
            let center = CGPoint(x: rect.midX, y: rect.height * 0.54)
            let radius = min(rect.width, rect.height) * 0.37
            let startRad = CGFloat(140.0 * .pi / 180.0)
            let sweepRad = CGFloat(260.0 * .pi / 180.0)
            let endRad = startRad + sweepRad
            let activeEndRad = startRad + sweepRad * CGFloat(progress)

            let activeNSColor: NSColor
            switch effort {
            case .none: activeNSColor = NSColor.labelColor.withAlphaComponent(0.55)
            case .low: activeNSColor = NSColor(srgbRed: 0.25, green: 0.62, blue: 0.96, alpha: 0.95)
            case .medium: activeNSColor = NSColor(srgbRed: 0.16, green: 0.52, blue: 0.96, alpha: 0.95)
            case .high: activeNSColor = NSColor(srgbRed: 0.10, green: 0.68, blue: 0.98, alpha: 1.0)
            case .extraHigh: activeNSColor = NSColor(srgbRed: 0.20, green: 0.48, blue: 0.96, alpha: 1.0)
            case .max: activeNSColor = NSColor(srgbRed: 0.34, green: 0.40, blue: 0.96, alpha: 1.0)
            case .pro: activeNSColor = NSColor(srgbRed: 0.44, green: 0.34, blue: 0.96, alpha: 1.0)
            }

            ctx.setLineCap(.round)
            // Track arc
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(1.6)
            ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: false)
            ctx.strokePath()

            // Active progress arc
            ctx.setStrokeColor(activeNSColor.cgColor)
            ctx.setLineWidth(1.85)
            ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: activeEndRad, clockwise: false)
            ctx.strokePath()

            // Needle
            let needleLen = radius * 0.72
            let tip = CGPoint(x: center.x + cos(activeEndRad) * needleLen, y: center.y + sin(activeEndRad) * needleLen)
            ctx.setStrokeColor(activeNSColor.cgColor)
            ctx.setLineWidth(1.6)
            ctx.move(to: center)
            ctx.addLine(to: tip)
            ctx.strokePath()

            // Pivot dot
            ctx.setFillColor(activeNSColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: center.x - 1.6, y: center.y - 1.6, width: 3.2, height: 3.2))
            return true
        }
        img.isTemplate = false
        return img
    }
}

/// Custom vector terminal-shield badge (`composer-terminal-shield`) for Guardian safety cards.
struct ComposerTerminalShieldBadge: View {
    var accent: Color = .orange

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.14, blue: 0.28),
                            Color(red: 0.04, green: 0.08, blue: 0.18)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(accent.opacity(0.75), lineWidth: 1.1)
                )
                .frame(width: 22, height: 22)

            Canvas { context, size in
                // Tiny `>_` terminal glyph inside the shielded badge
                var chevron = Path()
                chevron.move(to: CGPoint(x: size.width * 0.26, y: size.height * 0.34))
                chevron.addLine(to: CGPoint(x: size.width * 0.46, y: size.height * 0.50))
                chevron.addLine(to: CGPoint(x: size.width * 0.26, y: size.height * 0.66))
                context.stroke(
                    chevron,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )

                var cursor = Path()
                cursor.move(to: CGPoint(x: size.width * 0.53, y: size.height * 0.66))
                cursor.addLine(to: CGPoint(x: size.width * 0.75, y: size.height * 0.66))
                context.stroke(
                    cursor,
                    with: .color(Color.white.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
            }
            .frame(width: 22, height: 22)
        }
        .shadow(color: accent.opacity(0.32), radius: 4, y: 1)
    }
}

private extension View {
    @ViewBuilder
    func skydiveGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }
}

struct GuardianCardView: View {
    let assessment: GuardianAssessment
    let onApprove: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ComposerTerminalShieldBadge(accent: .orange)
                Text("Task stopped for safety")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(assessment.source == .semanticLLM ? "AI Guardian" : "Rule Guard")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(assessment.source == .semanticLLM ? .orange : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.orange.opacity(assessment.source == .semanticLLM ? 0.16 : 0.08), in: Capsule())
            }

            if let cat = assessment.riskCategory, !cat.isEmpty, cat != "safe" {
                Text(cat.replacingOccurrences(of: "_", with: " ").capitalized)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.orange.opacity(0.9))
            }

            Text(assessment.reason)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let app = assessment.targetAppName, !app.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "app.badge.checkmark")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text("Target app: \(app)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            if let previewData = assessment.targetPreviewJPEG,
               let previewImage = NSImage(data: previewData) {
                ZStack {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity, maxHeight: 96)
                        .clipped()
                    Circle()
                        .strokeBorder(Color.orange.opacity(0.92), lineWidth: 2)
                        .frame(width: 22, height: 22)
                        .shadow(color: .black.opacity(0.45), radius: 2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.42), lineWidth: 0.9)
                )
            }

            Text(assessment.actionSummary)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack {
                Spacer()
                Button("Stop Task", role: .destructive, action: onDeny)
                    .skydiveGlassButton(prominent: false)
                    .controlSize(.small)
                Button("Allow Once", action: onApprove)
                    .skydiveGlassButton(prominent: true)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 404)
        .skydiveGlassRoundedRect(cornerRadius: 16, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.50), lineWidth: 1.1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 18, y: 8)
    }
}

struct ClickPausePillView: View {
    let review: PendingClickReview
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cursorarrow.click.badge.clock")
                .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
            Text("\(review.description) (\(Int(review.point.x)), \(Int(review.point.y)))")
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 6)
            Button("Tab", action: onContinue)
                .skydiveGlassButton(prominent: true)
                .controlSize(.small)
            Button("Cancel", action: onCancel)
                .skydiveGlassButton(prominent: false)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: 404)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.20), radius: 14, y: 6)
    }
}

struct GlassNoticePillView: View {
    let message: String
    let isError: Bool
    var action: GlassNoticeAction? = nil
    var recovery: ComposerIssueRecovery? = nil
    var onAction: (GlassNoticeAction) -> Void = { _ in }
    var onRetry: () -> Void = {}
    var onSwitchAndRetry: () -> Void = {}
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(isError ? .orange : Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                Text(message)
                    .font(.system(size: 12.5))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let action {
                    Button {
                        onAction(action)
                    } label: {
                        Label(action.title, systemImage: action.symbolName)
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .skydiveGlassButton(prominent: true)
                    .tint(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                    .controlSize(.small)
                    .help(action.helpText)
                }
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if isError, let recovery {
                HStack(spacing: 8) {
                    Button {
                        onRetry()
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .skydiveGlassButton(prominent: false)
                    .controlSize(.small)

                    if let fallbackName = recovery.fallbackProfileName {
                        Button {
                            onSwitchAndRetry()
                        } label: {
                            Label("Switch to \(fallbackName) & Retry", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .skydiveGlassButton(prominent: true)
                        .tint(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                        .controlSize(.small)
                    }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 440)
        .skydiveGlassRoundedRect(cornerRadius: 16, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 5)
    }
}

struct AnnotationPillView: View {
    let count: Int
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil.tip.crop.circle")
                .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
            Text("\(count) annotation\(count == 1 ? "" : "s")")
                .font(.system(size: 12.5, weight: .medium))
            Button("Clear", action: onClear)
                .skydiveGlassButton(prominent: false)
                .controlSize(.mini)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: 4)
    }
}

/// Compact Liquid Glass attachment chips bar (`PendingAppAttachments`) shown directly beneath the composer capsule.
struct ComposerAttachmentChipsBar: View {
    let attachments: [ComposerAttachment]
    let onRemove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    ComposerAttachmentChipView(attachment: attachment) {
                        onRemove(attachment.id)
                    }
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
        }
        .frame(width: 404, alignment: .leading)
    }
}

private struct ComposerAttachmentChipView: View {
    let attachment: ComposerAttachment
    let onRemove: () -> Void

    private var thumbnailImage: NSImage? {
        guard let data = attachment.imageJPEGData else { return nil }
        return NSImage(data: data)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let nsImage = thumbnailImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: attachment.symbolName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                    .frame(width: 18, height: 18)
            }

            VStack(alignment: .leading, spacing: 0.5) {
                Text(attachment.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.94))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 118, alignment: .leading)

                Text(attachment.formattedByteCount)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Remove \(attachment.displayName)")
            .accessibilityLabel("Remove \(attachment.displayName)")
        }
        .padding(.leading, 7)
        .padding(.trailing, 6)
        .padding(.vertical, 4.5)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
        .help("\(attachment.displayName) (\(attachment.mimeType), \(attachment.formattedByteCount))")
    }
}

/// Sleek translucent session usage telemetry pill (`ActivityPlatterModel.Activity.usage`).
struct UsageActivityPillView: View {
    let summary: SessionUsageSummary
    let onDismiss: () -> Void

    private var detailedTooltip: String {
        var lines: [String] = [
            "Model: \(summary.modelName.isEmpty ? summary.shortModelName : summary.modelName)",
            "Turns: \(summary.turns)",
            "Tokens: \(summary.formattedInputTokens) in / \(summary.formattedOutputTokens) out (\(summary.formattedTotalTokens) total)"
        ]
        if summary.cachedTokens > 0 {
            lines.append("Cached: \(summary.formattedCachedTokens)")
        }
        if summary.estimatedActiveSeconds >= 1 {
            lines.append("Active time: \(summary.formattedActiveDuration)")
        }
        return lines.joined(separator: "\n")
    }

    private var compactModelLabel: String {
        let name = summary.shortModelName
        guard name.count > 24 else { return name }
        return String(name.prefix(23)) + "…"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color(red: 0.24, green: 0.58, blue: 1.00))

            Text(summary.badgeLabel)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.primary.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.tail)

            if summary.turns > 0 || summary.totalTokens > 0 {
                Text(compactModelLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Hide Session Usage Pill")
            .accessibilityLabel("Hide Session Usage Pill")
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.16), radius: 11, y: 4)
        .help(detailedTooltip)
    }
}

struct QueuedTasksPlatter: View {
    let tasks: [SessionTaskRecord]
    var onPromote: ((SessionTaskRecord) -> Void)? = nil
    let onCancel: (SessionTaskRecord) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                Text("Up Next (\(tasks.count))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            ForEach(tasks.prefix(3)) { task in
                HStack(spacing: 8) {
                    Text(task.title)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let onPromote {
                        Button {
                            onPromote(task)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .skydiveGlassButton(prominent: true)
                        .controlSize(.mini)
                        .help("Run Next")
                        .accessibilityLabel("Run Next")
                    }
                    Button {
                        onCancel(task)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .skydiveGlassButton(prominent: false)
                    .controlSize(.mini)
                    .help("Remove from queue")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: 404, alignment: .leading)
        .skydiveGlassRoundedRect(cornerRadius: 16, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
    }
}

struct AssistantReplyPlatter: View {
    let text: String
    let onDismiss: () -> Void
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 13))
                .lineSpacing(2.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(5)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(copied ? .green : .secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help(copied ? "Copied reply" : "Copy reply")

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 420, alignment: .leading)
        .skydiveGlassRoundedRect(cornerRadius: 16, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.20), radius: 16, y: 6)
    }
}

// MARK: - Glass Hover Close (`GlassHoverClose`)

/// Wraps the composer capsule with a hover-revealed glass `×`. The trailing reveal slot is part of
/// the hovered container itself, so moving the pointer from the capsule onto `×` never crosses a
/// dead gap; a short 120 ms grace period on exit absorbs pointer jitter. Negative trailing padding
/// keeps the capsule's layout width (and therefore the panel's magnetic anchoring) unchanged.
struct GlassHoverClose<Content: View>: View {
    static var slotWidth: CGFloat { 40 }
    static var hideDelay: Duration { .milliseconds(120) }

    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var revealed = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        content()
            .padding(.trailing, Self.slotWidth)
            .overlay(alignment: .trailing) {
                if revealed {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .skydiveGlassCircle(style: .regular, interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Hide Composer")
                    .frame(width: Self.slotWidth - 4)
                    .transition(.scale(scale: 0.72).combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
            .onHover(perform: setHovering)
            .padding(.trailing, -Self.slotWidth)
            .onDisappear { hideTask?.cancel() }
    }

    private func setHovering(_ hovering: Bool) {
        hideTask?.cancel()
        hideTask = nil
        if hovering {
            withAnimation(.easeOut(duration: 0.16)) { revealed = true }
        } else {
            hideTask = Task { @MainActor in
                try? await Task.sleep(for: Self.hideDelay)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.16)) { revealed = false }
            }
        }
    }
}

// MARK: - Bounded Activity Platter Stack (`ActivityPlatterModel`)

/// Platter kinds that can stack beneath the composer, declared in display priority order:
/// blocking safety prompts first, then live task context, then passive extras.
enum ActivityPlatterKind: Int, CaseIterable, Comparable, Hashable, Sendable {
    case guardian
    case clickReview
    case taskTitle
    case connectionWarning
    case assistantReply
    case queuedTasks
    case annotations
    case usage

    static func < (lhs: ActivityPlatterKind, rhs: ActivityPlatterKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Caps the HUD at ``maxPrimaryRows`` primary platters plus at most one notice pill, so the
/// composer never grows into a chaotic 6–7 pill tower. Lower-priority platters are deferred
/// (not discarded) and reappear as soon as a higher-priority row clears.
struct ActivityPlatterModel: Equatable, Sendable {
    static let maxPrimaryRows = 2

    /// Visible primary rows, highest priority first.
    let primaryRows: [ActivityPlatterKind]
    /// Whether the single notice pill slot is shown.
    let showsNotice: Bool
    /// Platters that wanted a row but were deferred by the cap.
    let deferred: [ActivityPlatterKind]

    init(candidates: Set<ActivityPlatterKind>, hasNotice: Bool) {
        let ordered = candidates.sorted()
        primaryRows = Array(ordered.prefix(Self.maxPrimaryRows))
        deferred = Array(ordered.dropFirst(Self.maxPrimaryRows))
        showsNotice = hasNotice
    }

    var visibleCount: Int { primaryRows.count + (showsNotice ? 1 : 0) }
}

// MARK: - Typed Notice Actions (`GlassNoticeAction`)

/// One-click remedy inferred from a notice's wording (e.g. a missing permission or API key).
enum GlassNoticeAction: Equatable, Sendable {
    /// Request (or open System Settings for) a macOS privacy permission.
    case permission(SkydivePermissionKind, title: String)
    /// Open Skydive's Settings window; `section` names the page the notice refers to.
    case appSettings(section: String)
    /// Start voice mode again after a runtime microphone / voice startup failure.
    case retryVoice

    var title: String {
        switch self {
        case .permission(_, let title): return title
        case .appSettings: return "Settings"
        case .retryVoice: return "Retry"
        }
    }

    var symbolName: String {
        switch self {
        case .permission(let kind, _): return kind.symbolName
        case .appSettings(let section): return section == "Providers" ? "key.fill" : "gearshape.fill"
        case .retryVoice: return "arrow.clockwise"
        }
    }

    var helpText: String {
        switch self {
        case .permission(let kind, _): return "Grant \(kind.title) access in System Settings"
        case .appSettings(let section): return "Open Skydive Settings → \(section)"
        case .retryVoice: return "Try starting voice again"
        }
    }

    /// Infers the most useful action for `message`, or `nil` when the notice is purely informational.
    static func infer(from message: String, microphoneStatus: AVAuthorizationStatus) -> GlassNoticeAction? {
        let text = message.lowercased()
        if text.contains("screen recording") || text.contains("screen & system audio") {
            return .permission(.screenRecording, title: "Open Settings")
        }
        if text.contains("accessibility") {
            return .permission(.accessibility, title: "Open Settings")
        }
        if text.contains("api key") {
            return .appSettings(section: "Providers")
        }
        // Startup failures with mic access already granted are device/runtime errors; offer Retry
        // rather than a misleading "Open Settings".
        if microphoneStatus == .authorized,
           text.hasPrefix("couldn’t start microphone") || text.hasPrefix("couldn’t start voice") {
            return .retryVoice
        }
        if text.contains("microphone") {
            return .permission(.microphone, title: microphoneStatus == .notDetermined ? "Allow" : "Open Settings")
        }
        if let range = message.range(of: "Settings → ") {
            let tail = message[range.upperBound...]
            let section = tail.prefix { $0 != "," && $0 != "." && $0 != ";" && $0 != "\n" }
                .trimmingCharacters(in: .whitespaces)
            if !section.isEmpty { return .appSettings(section: section) }
        }
        return nil
    }
}
