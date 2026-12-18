import SkydiveSupport
import SwiftUI

/// Live session inspector, event log, and AVAS timing breakdown mirroring `Skydive.WebSocketLogView`.
struct WebSocketLogWindowView: View {
    @Bindable var session: DesktopSession

    var body: some View {
        VStack(spacing: 0) {
            // Top summary metrics bar
            HStack(spacing: 16) {
                MetricBadge(label: "Turns", value: "\(session.statistics.turns)")
                MetricBadge(label: "Actions", value: "\(session.statistics.completedActions)")
                MetricBadge(label: "Frames", value: "\(session.statistics.sentFrames)")
                MetricBadge(label: "Input Tokens", value: "\(session.statistics.inputTokens)")
                MetricBadge(label: "Output Tokens", value: "\(session.statistics.outputTokens)")
                Spacer()
                Toggle("Reasoning", isOn: $session.log.showReasoning)
                    .toggleStyle(.checkbox)
                Toggle("Commands", isOn: $session.log.showCommands)
                    .toggleStyle(.checkbox)
                Toggle("Timing", isOn: $session.log.showTimings)
                    .toggleStyle(.checkbox)
                Button("Clear") {
                    session.log.clear()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            if session.log.filteredEntries.isEmpty {
                ContentUnavailableView(
                    "No Session Activity Yet",
                    systemImage: "waveform.path.ecg",
                    description: Text("Submit an instruction or start Voice Mode to inspect live frames, model reasoning, commands, and latency timings.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(session.log.filteredEntries) { entry in
                        LogEntryRow(entry: entry, showTiming: session.log.showTimings)
                            .id(entry.id)
                    }
                    .listStyle(.inset)
                    .onChange(of: session.log.entries.count) { _, _ in
                        if let last = session.log.filteredEntries.last {
                            withAnimation {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
        .frame(minWidth: 740, minHeight: 460)
    }
}

private struct MetricBadge: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
    }
}

private struct LogEntryRow: View {
    let entry: SessionLogEntry
    let showTiming: Bool

    private var badgeColor: Color {
        switch entry.channel {
        case .user: return .blue
        case .assistant: return .indigo
        case .thinking: return .purple
        case .command: return .teal
        case .safety: return .orange
        case .system: return .gray
        case .error: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(entry.channel.rawValue.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeColor, in: Capsule())

                Text(entry.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .textSelection(.enabled)

                Spacer()

                Text(entry.timestamp, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !entry.detail.isEmpty {
                Text(entry.detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 4)
            }

            if showTiming, let t = entry.timing {
                HStack(spacing: 12) {
                    Text(String(format: "capture→ready: %.0fms", t.captureToReadyMs))
                    Text(String(format: "ready→start: %.0fms", t.readyToStartMs))
                    Text(String(format: "exec: %.0fms", t.executionMs))
                    Text(String(format: "total: %.0fms", t.totalMs))
                        .bold()
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .padding(.leading, 4)
            }
        }
        .padding(.vertical, 4)
    }
}
