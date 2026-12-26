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

    var header: some View {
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

    var exportStatusBar: some View {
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

    func exportDiagnostics() {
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

