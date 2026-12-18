import AppKit
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

/// Live Session Inspector & AVAS Latency Visualizer mirroring `Skydive.WebSocketLogView`.
struct WebSocketLogWindowView: View {
    @Bindable var session: DesktopSession

    @State private var tab: InspectorTab = .events
    @State private var searchText: String = ""
    @State private var exportMessage: String?
    @State private var exportedURL: URL?
    @State private var exportFailed: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            Group {
                switch tab {
                case .events:
                    EventStreamTab(log: session.log, searchText: searchText)
                case .context:
                    ContextWindowTab(log: session.log, searchText: searchText)
                case .health:
                    LatencyHealthTab(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if exportMessage != nil {
                Divider()
                exportStatusBar
            }
        }
        .frame(minWidth: 780, minHeight: 480)
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Picker("View", selection: $tab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 380)

                Spacer(minLength: 8)

                ConnectionHealthBadge(
                    status: session.log.connectionStatus,
                    reason: session.log.slowConnectionReason,
                    compact: true
                )

                SessionIDCopyButton(sessionID: session.log.sessionID, shortID: session.log.shortSessionID)

                Button {
                    exportDiagnostics()
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                .controlSize(.small)
                .fixedSize()
                .help("Export the session's events, AVAS timings and token usage as JSONL or JSON (secrets redacted)")

                Button("Clear") {
                    session.log.clear()
                }
                .controlSize(.small)
                .fixedSize()
            }

            HStack(spacing: 8) {
                MetricPill(label: "Turns", value: "\(session.statistics.turns)", tint: .blue)
                MetricPill(label: "Actions", value: "\(session.statistics.completedActions)", tint: .teal)
                MetricPill(label: "Frames", value: "\(session.statistics.sentFrames)", tint: .indigo)
                MetricPill(label: "In Tok", value: "\(session.statistics.inputTokens)", tint: .secondary)
                MetricPill(label: "Out Tok", value: "\(session.statistics.outputTokens)", tint: .secondary)

                Spacer(minLength: 8)

                if tab != .health {
                    InspectorSearchField(text: $searchText)
                        .frame(width: 210)
                }
            }

            if tab == .events {
                HStack(spacing: 8) {
                    FilterPill(title: "Commands", systemImage: "cursorarrow.click.2", tint: .teal, isOn: $session.log.showCommands)
                    FilterPill(title: "Reasoning", systemImage: "brain", tint: .purple, isOn: $session.log.showReasoning)
                    FilterPill(title: "Safety", systemImage: "shield.lefthalf.filled", tint: .orange, isOn: $session.log.showSafety)
                    FilterPill(title: "Raw JSON", systemImage: "curlybraces", tint: .gray, isOn: $session.log.rawMode)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var exportStatusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: exportFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(exportFailed ? Color.orange : Color.green)
            Text(exportMessage ?? "")
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let exportedURL {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                }
                .controlSize(.small)
            }
            Button {
                exportMessage = nil
                exportedURL = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func exportDiagnostics() {
        let report = SessionDiagnosticsExporter.makeReport(
            log: session.log,
            statistics: session.statistics,
            profile: session.preferences.activeProfile
        )
        SessionDiagnosticsExporter.presentSavePanel(for: report, attachedTo: NSApp.keyWindow) { outcome in
            switch outcome {
            case .saved(let url):
                exportFailed = false
                exportedURL = url
                exportMessage = "Diagnostics exported to \(url.path)"
            case .failed(let message):
                exportFailed = true
                exportedURL = nil
                exportMessage = "Export failed: \(message)"
            case .cancelled:
                break
            }
        }
    }
}

private enum InspectorTab: String, CaseIterable, Identifiable {
    case events
    case context
    case health

    var id: String { rawValue }

    var title: String {
        switch self {
        case .events: return "Event Stream"
        case .context: return "Context Window"
        case .health: return "Latency & Health"
        }
    }
}

// MARK: - Event Stream

private struct EventStreamTab: View {
    let log: WebSocketLogModel
    let searchText: String

    var body: some View {
        let visible = log.filteredEntries(matching: searchText)
        if visible.isEmpty {
            if log.entries.isEmpty {
                ContentUnavailableView(
                    "No Session Activity Yet",
                    systemImage: "waveform.path.ecg",
                    description: Text("Submit an instruction or start Voice Mode to inspect live frames, model reasoning, commands, and AVAS latency timings.")
                )
            } else {
                ContentUnavailableView.search(text: searchText)
            }
        } else {
            ScrollViewReader { proxy in
                List(visible) { entry in
                    TimelineLogRow(entry: entry, showTiming: log.showTimings, rawMode: log.rawMode)
                        .id(entry.id)
                }
                .listStyle(.inset)
                .onChange(of: log.entries.count) { _, _ in
                    guard searchText.isEmpty, let last = log.filteredEntries.last else { return }
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }
}

private struct TimelineLogRow: View {
    let entry: SessionLogEntry
    let showTiming: Bool
    let rawMode: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(entry.channel.badgeColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    ChannelBadge(channel: entry.channel)

                    Text(entry.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .textSelection(.enabled)
                        .lineLimit(rawMode ? 1 : nil)

                    Spacer()

                    Text(entry.timestamp, format: .dateTime.hour().minute().second())
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                if rawMode {
                    Text(entry.rawRepresentation)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if let thumbnail = entry.thumbnailJPEG {
                    FrameThumbnailButton(
                        jpeg: thumbnail,
                        cacheKey: entry.id.uuidString,
                        caption: entry.title,
                        timestamp: entry.timestamp,
                        size: CGSize(width: 128, height: 80)
                    )
                }

                if showTiming, let t = entry.timing {
                    AVASTimingBar(sample: t)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Context Window

private struct ContextWindowTab: View {
    let log: WebSocketLogModel
    let searchText: String

    var body: some View {
        let turns = log.contextTurns(matching: searchText)
        if turns.isEmpty {
            if log.contextTurns.isEmpty {
                ContentUnavailableView(
                    "Context Window Is Empty",
                    systemImage: "text.bubble",
                    description: Text("Each prompt, the model's reply, the captured frame it saw, and the tools it ran will appear here turn by turn.")
                )
            } else {
                ContentUnavailableView.search(text: searchText)
            }
        } else {
            ScrollViewReader { proxy in
                List(turns) { turn in
                    ContextTurnCard(turn: turn)
                        .id(turn.id)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.inset)
                .onChange(of: log.contextTurns.count) { _, _ in
                    guard searchText.isEmpty, let last = log.contextTurns.last else { return }
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }
}

private struct ContextTurnCard: View {
    let turn: ContextWindowTurnRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("TURN \(turn.turnIndex)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.12), in: Capsule())

                Text(turn.timestamp, format: .dateTime.hour().minute().second())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                if let latency = turn.latencyMs {
                    Label(LatencyMath.format(latency), systemImage: "timer")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if turn.completedAt == nil {
                    Label("In progress", systemImage: "ellipsis")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                Spacer()

                if turn.totalTokens > 0 {
                    Text("in \(turn.inputTokens) · out \(turn.outputTokens) tok")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    if !turn.userPrompt.isEmpty {
                        ContextMessageBlock(role: "User", text: turn.userPrompt, tint: SessionLogChannel.user.badgeColor)
                    }
                    if !turn.assistantReply.isEmpty {
                        ContextMessageBlock(role: "Assistant", text: turn.assistantReply, tint: .indigo)
                    } else if turn.completedAt == nil {
                        Text("Awaiting model reply…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let thumbnail = turn.thumbnailJPEG {
                    FrameThumbnailButton(
                        jpeg: thumbnail,
                        cacheKey: "turn-\(turn.id.uuidString)",
                        caption: "Turn \(turn.turnIndex) captured frame",
                        timestamp: turn.timestamp,
                        size: CGSize(width: 160, height: 100)
                    )
                }
            }

            if !turn.toolSummaries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TOOLS · \(turn.toolSummaries.count)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.teal)
                    ForEach(Array(turn.toolSummaries.enumerated()), id: \.offset) { _, summary in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "cursorarrow.click.2")
                                .font(.system(size: 9))
                                .foregroundStyle(.teal)
                            Text(summary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07))
        )
        .padding(.vertical, 3)
    }
}

private struct ContextMessageBlock: View {
    let role: String
    let text: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(role.uppercased())
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Latency & Health

private struct LatencyHealthTab: View {
    let session: DesktopSession

    var body: some View {
        let samples = SessionDiagnosticsExporter.mergedTimings(log: session.log, statistics: session.statistics)
        let stats = AVASLatencyStats(samples: samples)
        let evaluation = session.log.connectionEvaluation

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ConnectionHealthBadge(status: evaluation.status, reason: evaluation.reason, compact: false)
                    .frame(maxWidth: .infinity, alignment: .leading)

                SectionHeader(title: "AVAS Command Latency", subtitle: "\(stats.sampleCount) samples")

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    LatencyStatCard(title: "Capture → Ready", subtitle: "model response", stats: stats.captureToReady, tint: .blue)
                    LatencyStatCard(title: "Ready → Start", subtitle: "queue & pacing", stats: stats.readyToStart, tint: .purple)
                    LatencyStatCard(title: "Execution", subtitle: "local input", stats: stats.execution, tint: .green)
                    LatencyStatCard(title: "Total", subtitle: "end to end", stats: stats.total, tint: .primary)
                }

                if !samples.isEmpty {
                    SectionHeader(title: "Recent Commands", subtitle: "last \(min(samples.count, 48))")
                    LatencySparkline(samples: Array(samples.suffix(48)))
                        .frame(height: 90)
                }

                SectionHeader(title: "Connection", subtitle: nil)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    HealthValueCard(title: "Model RTT (median)", value: evaluation.medianModelRoundTripMs.map(LatencyMath.format) ?? "—")
                    HealthValueCard(title: "Turn latency (median)", value: evaluation.medianTurnLatencyMs.map(LatencyMath.format) ?? "—")
                    HealthValueCard(
                        title: "Network RTT",
                        value: session.statistics.networkRTTMs > 0
                            ? LatencyMath.format(session.statistics.networkRTTMs)
                            : (evaluation.medianNetworkRTTMs.map(LatencyMath.format) ?? "—")
                    )
                    HealthValueCard(title: "Network errors (2 min)", value: "\(evaluation.recentNetworkFailures)")
                    HealthValueCard(
                        title: "First token (avg)",
                        value: session.statistics.averageFirstTokenMs > 0 ? LatencyMath.format(session.statistics.averageFirstTokenMs) : "—"
                    )
                    HealthValueCard(
                        title: "Execution (avg)",
                        value: session.statistics.averageExecutionMs > 0 ? LatencyMath.format(session.statistics.averageExecutionMs) : "—"
                    )
                    HealthValueCard(title: "Total tokens", value: "\(session.statistics.inputTokens + session.statistics.reasoningTokens + session.statistics.outputTokens)")
                    HealthValueCard(title: "Session started", value: session.log.sessionStartedAt.formatted(date: .omitted, time: .standard))
                }
            }
            .padding(16)
        }
    }
}

private struct SectionHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

private struct LatencyStatCard: View {
    let title: String
    let subtitle: String
    let stats: LatencyStageStats
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 14) {
                StatValue(label: "AVG", value: stats.count > 0 ? LatencyMath.format(stats.averageMs) : "—")
                StatValue(label: "P95", value: stats.count > 0 ? LatencyMath.format(stats.p95Ms) : "—")
            }
            .padding(.top, 2)

            if stats.count > 0 {
                Text("min \(LatencyMath.format(stats.minMs)) · max \(LatencyMath.format(stats.maxMs))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct StatValue: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
        }
    }
}

private struct HealthValueCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Stacked per-command latency bars (Capture→Ready / Ready→Start / Execution).
private struct LatencySparkline: View {
    let samples: [CommandTimingSample]

    var body: some View {
        let peak = max(1, samples.map(\.totalMs).max() ?? 1)
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(samples) { sample in
                    let height = geo.size.height * CGFloat(sample.totalMs / peak)
                    VStack(spacing: 0) {
                        Rectangle().fill(Color.green.opacity(0.85))
                            .frame(height: height * CGFloat(sample.executionMs / max(1, sample.totalMs)))
                        Rectangle().fill(Color.purple.opacity(0.85))
                            .frame(height: height * CGFloat(sample.readyToStartMs / max(1, sample.totalMs)))
                        Rectangle().fill(Color.blue.opacity(0.85))
                            .frame(height: height * CGFloat(sample.captureToReadyMs / max(1, sample.totalMs)))
                    }
                    .frame(maxWidth: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .help("\(sample.commandSummary) — \(LatencyMath.format(sample.totalMs))")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Shared components

private struct ConnectionHealthBadge: View {
    let status: SlowConnectionDetector.Status
    let reason: String?
    let compact: Bool

    private var tint: Color {
        switch status {
        case .unknown: return .gray
        case .healthy: return .green
        case .degraded: return .orange
        case .slow: return .red
        }
    }

    private var symbol: String {
        switch status {
        case .unknown: return "antenna.radiowaves.left.and.right"
        case .healthy: return "checkmark.circle.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .slow: return "tortoise.fill"
        }
    }

    var body: some View {
        if compact {
            Label(status.label, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(tint.opacity(0.13), in: Capsule())
                .help(reason ?? "Connection: \(status.label)")
        } else {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connection \(status.label)")
                        .font(.system(size: 13, weight: .semibold))
                    Text(reason ?? defaultDescription)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tint.opacity(0.25))
            )
        }
    }

    private var defaultDescription: String {
        switch status {
        case .unknown: return "Not enough turns or commands yet to assess connection quality."
        case .healthy: return "Recent model round-trips and turn latencies are within normal ranges."
        case .degraded: return "Responses are slower than usual."
        case .slow: return "The provider or network is responding slowly."
        }
    }
}

/// Shows the short session ID; clicking copies the full UUID with checkmark feedback.
private struct SessionIDCopyButton: View {
    let sessionID: String
    let shortID: String

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(sessionID, forType: .string)
            withAnimation(.easeOut(duration: 0.15)) { copied = true }
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.2)) { copied = false }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Color.green : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Copied" : shortID)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            .frame(minWidth: 86)
        }
        .controlSize(.small)
        .help("Session \(sessionID) — click to copy")
    }
}

private struct FilterPill: View {
    let title: String
    let systemImage: String
    let tint: Color
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(title, systemImage: systemImage)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .foregroundStyle(isOn ? tint : Color.secondary)
                .background(isOn ? tint.opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? tint.opacity(0.35) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(isOn ? "Hide \(title)" : "Show \(title)")
    }
}

private struct InspectorSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct MetricPill: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct ChannelBadge: View {
    let channel: SessionLogChannel

    var body: some View {
        Text(channel.rawValue.uppercased())
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundStyle(channel.badgeColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(channel.badgeColor.opacity(0.14), in: Capsule())
    }
}

private extension SessionLogChannel {
    var badgeColor: Color {
        switch self {
        case .user: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .assistant: return .indigo
        case .thinking: return .purple
        case .command: return .teal
        case .safety: return .orange
        case .system: return .gray
        case .error: return .red
        }
    }
}

// MARK: - Captured frame thumbnails

@MainActor
private enum FrameThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    static func image(for key: String, jpeg: Data) -> NSImage? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard let image = NSImage(data: jpeg) else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

/// Inline clickable captured-frame preview that opens an enlarged popover.
private struct FrameThumbnailButton: View {
    let jpeg: Data
    let cacheKey: String
    let caption: String
    let timestamp: Date
    let size: CGSize

    @State private var isEnlarged = false

    var body: some View {
        if let image = FrameThumbnailCache.image(for: cacheKey, jpeg: jpeg) {
            Button {
                isEnlarged = true
            } label: {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15))
                    )
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(4)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to enlarge captured frame")
            .popover(isPresented: $isEnlarged, arrowEdge: .trailing) {
                EnlargedFrameView(image: image, caption: caption, timestamp: timestamp)
            }
        } else {
            Label("Frame unavailable (\(jpeg.count) bytes)", systemImage: "photo.badge.exclamationmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct EnlargedFrameView: View {
    let image: NSImage
    let caption: String
    let timestamp: Date

    var body: some View {
        let natural = image.size
        let scale = min(1, 760 / max(1, natural.width), 480 / max(1, natural.height))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(caption)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Text(timestamp, format: .dateTime.hour().minute().second())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("\(Int(natural.width))×\(Int(natural.height))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                } label: {
                    Label("Copy Image", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
            }
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(
                    width: max(240, natural.width * scale),
                    height: max(150, natural.height * scale)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(14)
    }
}

// MARK: - AVAS timing bar

private struct AVASTimingBar: View {
    let sample: CommandTimingSample

    var body: some View {
        let total = max(1.0, sample.totalMs)
        let capFrac = max(0.04, sample.captureToReadyMs / total)
        let readyFrac = max(0.04, sample.readyToStartMs / total)
        let execFrac = max(0.04, sample.executionMs / total)
        let norm = capFrac + readyFrac + execFrac

        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.blue.opacity(0.85))
                        .frame(width: geo.size.width * (capFrac / norm))
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.purple.opacity(0.85))
                        .frame(width: geo.size.width * (readyFrac / norm))
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.green.opacity(0.85))
                        .frame(width: geo.size.width * (execFrac / norm))
                }
            }
            .frame(height: 5)

            HStack(spacing: 12) {
                Label(String(format: "model %.0fms", sample.captureToReadyMs), systemImage: "circle.fill")
                    .foregroundStyle(.blue)
                Label(String(format: "queue %.0fms", sample.readyToStartMs), systemImage: "circle.fill")
                    .foregroundStyle(.purple)
                Label(String(format: "exec %.0fms", sample.executionMs), systemImage: "circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Text(String(format: "total %.0fms", sample.totalMs))
                    .foregroundStyle(.secondary)
                    .bold()
            }
            .font(.system(size: 10, design: .monospaced))
        }
        .padding(.top, 2)
    }
}
