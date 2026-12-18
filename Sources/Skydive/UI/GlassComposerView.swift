import AVFoundation
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

// MARK: - Native macOS 26/27 Liquid Glass Surface Helper

private struct SkydiveLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if let tint {
                content.glassEffect(Glass.regular.tint(tint), in: shape)
            } else {
                content.glassEffect(Glass.regular, in: shape)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.9)
                )
        }
    }
}

extension View {
    func skydiveGlass<S: InsettableShape>(in shape: S, tint: Color? = nil) -> some View {
        modifier(SkydiveLiquidGlassModifier(shape: shape, tint: tint))
    }
}

/// Authentic minimal Skydive Liquid-Glass Composer & Blossom Activity Platter HUD.
/// Faithfully models Skydive's real visual states:
/// - `.expanded`: Single pristine Liquid-Glass capsule with cobalt focus glow, `"Skydive"` input,
///   sleek outline mic button, circular white `[■]` stop button when active, hover-revealed glass `×`,
///   and a separate floating activity pill underneath.
/// - `.collapsed`: Iconic 7-petal Metal Liquid-Glass Blossom floating gently over a tucked
///   `"Listening [■]"` / task-title frosted glass pill.
/// - `.orb`: Pure breathing 7-petal Metal Liquid-Glass Blossom.
struct GlassComposerView: View {
    @Bindable var session: DesktopSession
    var onOpenSettings: () -> Void
    var onOpenInspector: () -> Void
    var onOpenNotes: () -> Void
    var onHidePanel: () -> Void
    var onContentHeightChanged: ((CGFloat) -> Void)? = nil

    @FocusState private var editorFocused: Bool
    @State private var historyIndex: Int?
    @State private var submitPulse = 0

    private let skydiveCobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    private var isWorkingOrVoice: Bool {
        session.runState == .working || session.runState == .connecting || session.isVoiceActive
    }

    private var hasDraftText: Bool {
        !session.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var pillStatusLabel: String {
        if session.isTranscribingLocalVoice { return "Transcribing…" }
        if session.runState == .working { return session.statusHeadline }
        if session.isVoiceActive {
            if session.isMicrophoneMuted { return "Muted" }
            return session.isLocalVoiceMode ? "Listening · Qwen ASR" : "Listening"
        }
        return session.statusHeadline
    }

    /// Active task titles get the metallic `TitleShimmer` sheen while the agent works.
    private var isWorkingOnTask: Bool {
        session.runState == .working || session.runState == .connecting
    }

    /// Submits the draft with a tactile press → recoil pulse on the capsule.
    private func submitWithPulse() {
        guard hasDraftText else { return }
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
        if !session.lastAssistantReply.isEmpty && session.glassForm != .orb { candidates.insert(.assistantReply) }
        if !session.queuedTasks.isEmpty { candidates.insert(.queuedTasks) }
        if session.annotationCount > 0 { candidates.insert(.annotations) }
        let hasNotice = !(session.noticeMessage ?? "").isEmpty
        return ActivityPlatterModel(candidates: candidates, hasNotice: hasNotice)
    }

    var body: some View {
        let platters = activityPlatters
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
                    onAction: performNoticeAction,
                    onDismiss: { session.noticeMessage = nil }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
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
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingGuardianAssessment?.id)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingClickReview?.id)
        .animation(.easeInOut(duration: 0.2), value: session.noticeMessage)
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
        switch session.glassForm {
        case .orb:
            blossomOrbView
        case .collapsed:
            blossomWithActivityPillView
        case .expanded:
            expandedLiquidGlassCapsule
        }
    }

    // MARK: - State 1: Pure 7-Petal Liquid-Glass Blossom Orb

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
            .shadow(color: skydiveCobalt.opacity(isWorkingOrVoice ? 0.42 : 0.25), radius: 18, y: 7)
        }
        .buttonStyle(.plain)
        .help("Open Skydive (\(session.preferences.launcherShortcut.displayString))")
    }

    // MARK: - State 2: Iconic 7-Petal Blossom Tucked Above Floating Glass Activity Pill

    private var blossomWithActivityPillView: some View {
        VStack(spacing: -14) {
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
                .frame(width: 84, height: 84)
                .shadow(color: skydiveCobalt.opacity(0.42), radius: 20, y: 8)
            }
            .buttonStyle(.plain)
            .zIndex(2)

            HStack(spacing: 10) {
                if session.isVoiceActive {
                    GlassMicrophoneWaveform(level: session.speechLevel)
                        .frame(width: 16, height: 14)
                }

                Text(pillStatusLabel)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: true, vertical: false)
                    .titleShimmer(active: session.runState == .working && !session.isTranscribingLocalVoice)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        session.glassForm = .expanded
                        editorFocused = true
                    }

                if session.isVoiceActive {
                    Button {
                        session.toggleMicrophoneMute()
                    } label: {
                        Image(systemName: session.isMicrophoneMuted ? "mic.slash" : "mic")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(session.isMicrophoneMuted ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(session.isMicrophoneMuted ? "Unmute microphone" : "Mute microphone")
                }

                if isWorkingOrVoice {
                    SkydiveWhiteStopButton {
                        session.stopEverything(reason: "Stopped from pill")
                    }
                } else {
                    Button {
                        session.glassForm = .orb
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Collapse to Blossom")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, isWorkingOrVoice ? 8 : 12)
            .padding(.vertical, 8)
            .skydiveGlass(in: Capsule())
            .shadow(color: Color.black.opacity(0.24), radius: 18, y: 8)
            .zIndex(1)
        }
    }

    // MARK: - State 3: Minimal Single-Line Liquid Glass Composer Capsule

    private var expandedLiquidGlassCapsule: some View {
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

                // Sleek outline microphone button matching Skydive's native capsule
                Button {
                    session.toggleVoiceMode()
                } label: {
                    Image(systemName: session.isVoiceActive ? "waveform" : "mic")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(session.isVoiceActive ? skydiveCobalt : Color.primary.opacity(0.86))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help(session.isVoiceActive ? "Stop voice mode" : "Speak to Skydive")

                if isWorkingOrVoice {
                    SkydiveWhiteStopButton {
                        session.stopEverything(reason: "Stopped by user")
                    }
                    .transition(.scale.combined(with: .opacity))
                } else if hasDraftText {
                    Button {
                        submitWithPulse()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(skydiveCobalt)
                    }
                    .buttonStyle(.plain)
                    .help("Send instruction (Return)")
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, (isWorkingOrVoice || hasDraftText) ? 10 : 14)
            .padding(.vertical, 11)
            .frame(width: 410, alignment: .leading)
            .frame(minHeight: 48)
            .skydiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        editorFocused
                            ? skydiveCobalt.opacity(0.85)
                            : Color.white.opacity(0.22),
                        lineWidth: editorFocused ? 1.8 : 0.9
                    )
            )
            .shadow(
                color: editorFocused ? skydiveCobalt.opacity(0.28) : Color.black.opacity(0.24),
                radius: editorFocused ? 22 : 18,
                y: 8
            )
            .submitRecoil(trigger: submitPulse)
        }
        .onAppear {
            editorFocused = true
        }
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

/// Signature Skydive Stop button: crisp white circle containing a dark navy rounded square.
struct SkydiveWhiteStopButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(hovered ? 1.0 : 0.94))
                    .frame(width: 28, height: 28)
                    .shadow(color: Color.black.opacity(0.18), radius: 4, y: 1)

                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color(red: 0.10, green: 0.16, blue: 0.34))
                    .frame(width: 9.5, height: 9.5)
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
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary.opacity(0.92))
            .lineLimit(1)
            .truncationMode(.tail)
            .titleShimmer(active: shimmering)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .frame(maxWidth: 320)
            .skydiveGlass(in: Capsule())
            .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
    }
}

struct GlassMicrophoneWaveform: View {
    var level: Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<4, id: \.self) { idx in
                    let wave = abs(sin(t * 7.5 + Double(idx) * 1.15))
                    let h = max(3.5, CGFloat(level) * 13.0 * CGFloat(0.45 + 0.55 * wave) + 3.0)
                    Capsule()
                        .fill(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                        .frame(width: 2.5, height: min(15, h))
                }
            }
        }
    }
}

struct GuardianCardView: View {
    let assessment: GuardianAssessment
    let onApprove: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.orange)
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

            Text(assessment.actionSummary)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack {
                Spacer()
                Button("Stop Task", role: .destructive, action: onDeny)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Allow Once", action: onApprove)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 410)
        .skydiveGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.55), lineWidth: 1.2)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 18, y: 8)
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
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("Cancel", action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: 410)
        .skydiveGlass(in: Capsule())
        .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
    }
}

struct GlassNoticePillView: View {
    let message: String
    let isError: Bool
    var action: GlassNoticeAction? = nil
    var onAction: (GlassNoticeAction) -> Void = { _ in }
    let onDismiss: () -> Void

    var body: some View {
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
                .buttonStyle(.borderedProminent)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 440)
        .skydiveGlass(in: Capsule())
        .shadow(color: Color.black.opacity(0.20), radius: 14, y: 5)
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
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .skydiveGlass(in: Capsule())
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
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
                            Image(systemName: "arrow.up.circle")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                        }
                        .buttonStyle(.plain)
                        .help("Run Next")
                        .accessibilityLabel("Run Next")
                    }
                    Button {
                        onCancel(task)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove from queue")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: 410, alignment: .leading)
        .skydiveGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
    }
}

struct AssistantReplyPlatter: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(8)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .frame(width: 430, alignment: .leading)
        .skydiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.22), radius: 16, y: 6)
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
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .skydiveGlass(in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Hide Composer")
                .frame(width: Self.slotWidth - 4)
                .scaleEffect(revealed ? 1 : 0.7)
                .opacity(revealed ? 1 : 0)
                .allowsHitTesting(revealed)
                .accessibilityHidden(!revealed)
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
    case assistantReply
    case queuedTasks
    case annotations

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

    var title: String {
        switch self {
        case .permission(_, let title): return title
        case .appSettings: return "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .permission(let kind, _): return kind.symbolName
        case .appSettings(let section): return section == "Providers" ? "key.fill" : "gearshape.fill"
        }
    }

    var helpText: String {
        switch self {
        case .permission(let kind, _): return "Grant \(kind.title) access in System Settings"
        case .appSettings(let section): return "Open Skydive Settings → \(section)"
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
        if text.contains("microphone") {
            return .permission(.microphone, title: microphoneStatus == .notDetermined ? "Allow" : "Open Settings")
        }
        if text.contains("api key") {
            return .appSettings(section: "Providers")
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
