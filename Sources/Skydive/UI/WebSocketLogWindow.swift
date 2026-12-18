import SkydiveSupport
import SwiftUI

/// Live Session Inspector & AVAS Latency Visualizer mirroring `Skydive.WebSocketLogView`.
struct WebSocketLogWindowView: View {
    @Bindable var session: DesktopSession

    var body: some View {
        VStack(spacing: 0) {
            // Top pinned metrics & filter toolbar
            HStack(spacing: 10) {
                MetricPill(label: "Turns", value: "\(session.statistics.turns)", tint: .blue)
                MetricPill(label: "Actions", value: "\(session.statistics.completedActions)", tint: .teal)
                MetricPill(label: "Frames", value: "\(session.statistics.sentFrames)", tint: .indigo)
                MetricPill(label: "In Tok", value: "\(session.statistics.inputTokens)", tint: .secondary)
                MetricPill(label: "Out Tok", value: "\(session.statistics.outputTokens)", tint: .secondary)

                Spacer()

                Toggle("Reasoning", isOn: $session.log.showReasoning)
                    .toggleStyle(.checkbox)
                Toggle("Commands", isOn: $session.log.showCommands)
                    .toggleStyle(.checkbox)
                Toggle("AVAS", isOn: $session.log.showTimings)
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
                    description: Text("Submit an instruction or start Voice Mode to inspect live frames, model reasoning, commands, and AVAS latency timings.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(session.log.filteredEntries) { entry in
                        TimelineLogRow(entry: entry, showTiming: session.log.showTimings)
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
        .frame(minWidth: 780, minHeight: 480)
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
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct TimelineLogRow: View {
    let entry: SessionLogEntry
    let showTiming: Bool

    private var badgeColor: Color {
        switch entry.channel {
        case .user: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .assistant: return .indigo
        case .thinking: return .purple
        case .command: return .teal
        case .safety: return .orange
        case .system: return .gray
        case .error: return .red
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(badgeColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(entry.channel.rawValue.uppercased())
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.14), in: Capsule())

                    Text(entry.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .textSelection(.enabled)

                    Spacer()

                    Text(entry.timestamp, style: .time)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if showTiming, let t = entry.timing {
                    AVASTimingBar(sample: t)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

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
