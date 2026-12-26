import AppKit
import AVFoundation
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI
import UniformTypeIdentifiers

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
        .padding(.vertical, 8)
        .frame(maxWidth: 440)
        .skydiveGlassRoundedRect(cornerRadius: 18, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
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
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(5)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            HStack(spacing: 8) {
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
                }
                .buttonStyle(.plain)
                .help(copied ? "Copied reply" : "Copy reply")

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .frame(width: 420, alignment: .leading)
        .skydiveGlassRoundedRect(cornerRadius: 18, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.20), radius: 16, y: 6)
    }
}

// MARK: - Glass Hover Close (`GlassHoverClose`)

/// Wraps the composer capsule with a hover-revealed glass `×`. The trailing reveal slot is part of
/// the hovered container itself, so moving the pointer from the capsule onto `×` never crosses a
/// dead gap; a short 120 ms grace period on exit absorbs pointer jitter. Negative trailing padding
/// keeps the capsule's layout width (and therefore the panel's magnetic anchoring) unchanged.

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
