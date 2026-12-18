import DesktopControl
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

/// Floating Skydive Liquid-Glass Composer & Activity Platter stack mirroring
/// `Skydive.GlassComposer`, `Skydive.ActivityPlatter`, `Skydive.GuardianCard`, and `Skydive.ClickPausePill`.
struct GlassComposerView: View {
    @Bindable var session: DesktopSession
    var onOpenSettings: () -> Void
    var onOpenInspector: () -> Void
    var onOpenNotes: () -> Void
    var onHidePanel: () -> Void

    @FocusState private var editorFocused: Bool
    @State private var historyIndex: Int?

    private var isWorkingOrVoice: Bool {
        session.runState == .working || session.runState == .connecting || session.isVoiceActive
    }

    var body: some View {
        VStack(spacing: 10) {
            composerHeader

            // Activity platters below composer
            if let assessment = session.pendingGuardianAssessment {
                GuardianCardView(
                    assessment: assessment,
                    onApprove: { session.approveGuardianAction() },
                    onDeny: { session.denyGuardianAction() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let review = session.pendingClickReview {
                ClickPausePillView(
                    review: review,
                    onContinue: { session.continuePendingClick() },
                    onCancel: { session.cancelPendingClick() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let notice = session.noticeMessage, !notice.isEmpty {
                GlassNoticePillView(
                    message: notice,
                    isError: session.runState == .error,
                    onDismiss: { session.noticeMessage = nil }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if session.annotationCount > 0 {
                AnnotationPillView(
                    count: session.annotationCount,
                    onClear: { session.clearAnnotations() }
                )
                .transition(.opacity)
            }

            if !session.lastAssistantReply.isEmpty && session.glassForm != .orb {
                AssistantReplyPlatter(
                    text: session.lastAssistantReply,
                    onDismiss: { session.lastAssistantReply = "" }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: session.glassForm)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingGuardianAssessment?.id)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: session.pendingClickReview?.id)
        .animation(.easeInOut(duration: 0.2), value: session.noticeMessage)
    }

    @ViewBuilder
    private var composerHeader: some View {
        switch session.glassForm {
        case .orb:
            orbView
        case .collapsed:
            collapsedPillView
        case .expanded:
            expandedComposerView
        }
    }

    // MARK: - Form 1: Compact Blossom Orb

    private var orbView: some View {
        Button {
            session.glassForm = .expanded
            editorFocused = true
        } label: {
            ZStack {
                BlossomMetalSurface(
                    voiceActive: session.isVoiceActive,
                    working: session.runState == .working,
                    speechLevel: session.speechLevel,
                    isOrb: true
                )
                .frame(width: 54, height: 54)
                .clipShape(Circle())
                .shadow(color: Color.black.opacity(0.28), radius: 14, y: 6)

                if session.isVoiceActive {
                    GlassMicrophoneWaveform(level: session.speechLevel)
                        .frame(width: 24, height: 18)
                } else if session.runState == .working {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .buttonStyle(.plain)
        .help("Open Skydive (\(session.preferences.launcherShortcut.displayString))")
    }

    // MARK: - Form 2: Collapsed Activity Pill

    private var collapsedPillView: some View {
        HStack(spacing: 10) {
            Button {
                session.glassForm = .expanded
                editorFocused = true
            } label: {
                ZStack {
                    BlossomMetalSurface(
                        voiceActive: session.isVoiceActive,
                        working: session.runState == .working,
                        speechLevel: session.speechLevel,
                        isOrb: true
                    )
                    .frame(width: 30, height: 30)
                    .clipShape(Circle())

                    if session.isVoiceActive {
                        GlassMicrophoneWaveform(level: session.speechLevel)
                            .frame(width: 16, height: 12)
                    }
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                Text(session.statusHeadline)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\(session.preferences.activeProfile.name) · Esc × 2 to stop")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: 260, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                session.glassForm = .expanded
                editorFocused = true
            }

            if session.isVoiceActive {
                Button {
                    session.toggleMicrophoneMute()
                } label: {
                    Image(systemName: session.isMicrophoneMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(session.isMicrophoneMuted ? .orange : .primary)
                        .frame(width: 28, height: 28)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .help(session.isMicrophoneMuted ? "Unmute microphone" : "Mute microphone")
            }

            if isWorkingOrVoice {
                GlassStopButton {
                    session.stopEverything(reason: "Stopped from pill")
                }
            } else {
                Button {
                    session.glassForm = .orb
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Collapse to Blossom orb")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 18, y: 8)
    }

    // MARK: - Form 3: Expanded Glass Composer

    private var expandedComposerView: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    BlossomMetalSurface(
                        voiceActive: session.isVoiceActive,
                        working: session.runState == .working,
                        speechLevel: session.speechLevel,
                        isOrb: true
                    )
                    .frame(width: 34, height: 34)
                    .clipShape(Circle())

                    if session.isVoiceActive {
                        GlassMicrophoneWaveform(level: session.speechLevel)
                            .frame(width: 18, height: 12)
                    }
                }
                .onTapGesture {
                    session.glassForm = .orb
                }
                .help("Collapse to Blossom orb")

                TextField("Ask Skydive to see, guide, or act on your Mac…", text: $session.draftText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...5)
                    .focused($editorFocused)
                    .onSubmit {
                        session.submitPrompt()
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

                // Voice toggle button
                Button {
                    session.toggleVoiceMode()
                } label: {
                    Image(systemName: session.isVoiceActive ? "waveform.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(session.isVoiceActive ? Color(red: 53/255, green: 102/255, blue: 240/255) : .secondary)
                }
                .buttonStyle(.plain)
                .help(session.isVoiceActive ? "Stop voice mode" : "Speak to Skydive")

                if isWorkingOrVoice {
                    GlassStopButton {
                        session.stopEverything(reason: "Stopped by user")
                    }
                } else {
                    Button {
                        session.submitPrompt()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(
                                session.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.secondary.opacity(0.45)
                                    : Color(red: 53/255, green: 102/255, blue: 240/255)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(session.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send instruction (Return)")
                }
            }

            Divider()
                .opacity(0.35)

            // Bottom utility bar (provider picker, safety mode, inspector, notes, settings)
            HStack(spacing: 10) {
                Menu {
                    ForEach(session.preferences.profiles) { profile in
                        Button {
                            session.preferences.selectedProfileID = profile.id
                        } label: {
                            HStack {
                                Text(profile.name)
                                if profile.id == session.preferences.selectedProfileID {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: session.preferences.activeProfile.provider.supportsNativeVoiceStream ? "waveform" : "sparkles")
                            .font(.system(size: 10.5))
                        Text(session.preferences.activeProfile.name)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(.quaternary.opacity(0.8), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Menu {
                    ForEach(SafetyStrictness.allCases) { level in
                        Button {
                            session.preferences.safetyStrictness = level
                        } label: {
                            HStack {
                                Text(level.displayName)
                                if level == session.preferences.safetyStrictness {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: session.preferences.safetyStrictness == .off ? "shield.slash" : "shield.lefthalf.filled")
                            .font(.system(size: 10.5))
                        Text(session.preferences.safetyStrictness.rawValue.capitalized)
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer()

                Button(action: onOpenNotes) {
                    Image(systemName: "note.text")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Memory & Task Notes")

                Button(action: onOpenInspector) {
                    Image(systemName: "terminal")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Session Inspector & Timing Log")

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Skydive Settings")

                Button(action: onHidePanel) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Hide Composer")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 560)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 26, y: 12)
        .onAppear {
            editorFocused = true
        }
    }
}

// MARK: - Subcomponents

struct GlassStopButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 9, height: 9)
                Text("Stop")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color.red.opacity(0.88), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Stop Skydive (or press Escape twice)")
    }
}

struct GlassMicrophoneWaveform: View {
    var level: Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<4, id: \.self) { idx in
                    let wave = abs(sin(t * 7.0 + Double(idx) * 1.15))
                    let h = max(3.5, CGFloat(level) * 14.0 * CGFloat(0.45 + 0.55 * wave) + 3.0)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: min(16, h))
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Safety Check Required")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }

            Text(assessment.reason)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            Text(assessment.actionSummary)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Spacer()
                Button("Block Action", role: .destructive, action: onDeny)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Allow Once", action: onApprove)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1.2)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 16, y: 6)
    }
}

struct ClickPausePillView: View {
    let review: PendingClickReview
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cursorarrow.click.badge.clock")
                .foregroundStyle(Color(red: 53/255, green: 102/255, blue: 240/255))
            Text("\(review.description) at (\(Int(review.point.x)), \(Int(review.point.y)))")
                .font(.system(size: 12.5, weight: .medium))
            Spacer(minLength: 8)
            Button("Continue (Tab)", action: onContinue)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("Cancel", action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: 440)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.2), radius: 12, y: 6)
    }
}

struct GlassNoticePillView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? .orange : .blue)
            Text(message)
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer(minLength: 6)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
    }
}

struct AnnotationPillView: View {
    let count: Int
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil.tip.crop.circle")
                .foregroundStyle(Color(red: 53/255, green: 102/255, blue: 240/255))
            Text("\(count) screen annotation\(count == 1 ? "" : "s") active")
                .font(.system(size: 12, weight: .medium))
            Button("Clear", action: onClear)
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
    }
}

struct AssistantReplyPlatter: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(red: 53/255, green: 102/255, blue: 240/255))
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 12.5))
                .textSelection(.enabled)
                .lineLimit(6)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 540, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.2), radius: 14, y: 6)
    }
}
