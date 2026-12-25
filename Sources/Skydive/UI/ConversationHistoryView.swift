import AppKit
import SkydiveTransceiver
import SwiftUI

/// Native macOS utility window displaying queued/paused tasks and recent conversation history
/// with one-click queue management, task resume, copy, and prompt reuse actions.
struct ConversationHistoryView: View {
    @Bindable var session: DesktopSession
    var onReusePrompt: (() -> Void)? = nil

    @State private var searchText: String = ""
    @State private var copiedToken: String?

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredQueuedTasks: [SessionTaskRecord] {
        filterTasks(session.queuedTasks)
    }

    private var filteredPausedTasks: [SessionTaskRecord] {
        filterTasks(session.pausedTasks)
    }

    private var filteredRecentTasks: [SessionTaskRecord] {
        filterTasks(session.recentTasks)
    }

    private var recentConversationEntries: [SessionLogEntry] {
        let base = session.log.entries
            .filter { $0.channel == .user || $0.channel == .assistant }
            .reversed()
        guard !trimmedQuery.isEmpty else {
            return Array(base.prefix(100))
        }
        return Array(base.filter { entry in
            entry.title.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.detail.localizedCaseInsensitiveContains(trimmedQuery)
        }.prefix(100))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            List {
                queuedAndPausedSection
                recentConversationSection
                recentTasksSection
            }
            .listStyle(.inset)
        }
        .frame(minWidth: 720, minHeight: 500)
        .onAppear {
            Task { await session.reloadTasksAndNotes() }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Conversation History & Task Queue")
                    .font(.system(size: 14, weight: .semibold))
                Text("\(session.queuedTasks.count) queued · \(session.pausedTasks.count) paused · \(recentConversationEntries.count) messages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("Search history or tasks…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(width: 240)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Button {
                Task { await session.reloadTasksAndNotes() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Refresh queued and paused tasks")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private var queuedAndPausedSection: some View {
        Section {
            if filteredQueuedTasks.isEmpty && filteredPausedTasks.isEmpty {
                Text("No queued or paused tasks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(filteredQueuedTasks) { task in
                    queuedTaskRow(task)
                }
                ForEach(filteredPausedTasks) { task in
                    pausedTaskRow(task)
                }
            }
        } header: {
            Label("Queued & Paused Tasks", systemImage: "tray.full")
        }
    }

    @ViewBuilder
    private var recentConversationSection: some View {
        Section {
            if recentConversationEntries.isEmpty {
                Text("No conversation messages yet in this session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(recentConversationEntries) { entry in
                    conversationEntryRow(entry)
                }
            }
        } header: {
            Label("Recent Conversation", systemImage: "bubble.left.and.bubble.right")
        }
    }

    @ViewBuilder
    private var recentTasksSection: some View {
        Section {
            if filteredRecentTasks.isEmpty {
                Text("No recorded tasks yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(filteredRecentTasks) { task in
                    recentTaskRow(task)
                }
            }
        } header: {
            Label("Recent Tasks", systemImage: "clock.arrow.circlepath")
        }
    }

    private func queuedTaskRow(_ task: SessionTaskRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    stateBadge("Queued", color: .orange)
                    Text("#\(task.id)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if task.priority > 0 {
                        stateBadge("Priority", color: .blue)
                    }
                    Text(task.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(task.createdAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if !task.request.isEmpty {
                    Text(task.request)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }

            HStack(spacing: 6) {
                Button("Run Next") {
                    if session.runState == .working {
                        session.promoteQueuedTask(task)
                    } else {
                        session.resumeTask(task)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Cancel", role: .destructive) {
                    session.cancelQueuedTask(task)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func pausedTaskRow(_ task: SessionTaskRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    stateBadge("Paused", color: .indigo)
                    Text("#\(task.id)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(task.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(task.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if !task.request.isEmpty {
                    Text(task.request)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }

                if let summary = task.completionSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 6) {
                Button("Resume") {
                    session.resumeTask(task)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(session.runState == .working)

                Button("Cancel", role: .destructive) {
                    session.cancelQueuedTask(task)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func conversationEntryRow(_ entry: SessionLogEntry) -> some View {
        let promptText = Self.cleanedPromptText(entry.title)
        let copyKey = "entry-\(entry.id.uuidString)"
        let isUser = entry.channel == .user

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    stateBadge(isUser ? "You" : "Skydive", color: isUser ? Color(red: 53/255, green: 102/255, blue: 240/255) : .teal)
                    Text(entry.timestamp, style: .time)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                Text(promptText)
                    .font(.system(size: 12.5))
                    .lineLimit(4)
                    .textSelection(.enabled)

                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button {
                    copyToClipboard(promptText, token: copyKey)
                } label: {
                    Label(copiedToken == copyKey ? "Copied" : "Copy", systemImage: copiedToken == copyKey ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Reuse Prompt") {
                    reusePrompt(promptText)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func recentTaskRow(_ task: SessionTaskRecord) -> some View {
        let copyKey = "task-\(task.id)"
        let textToReuse = task.request.isEmpty ? task.title : task.request

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    stateBadge(task.state.rawValue.capitalized, color: taskStateColor(task.state))
                    Text("#\(task.id)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(task.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text(task.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if !task.request.isEmpty && task.request != task.title {
                    Text(task.request)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }

                if let summary = task.completionSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button {
                    copyToClipboard(textToReuse, token: copyKey)
                } label: {
                    Label(copiedToken == copyKey ? "Copied" : "Copy", systemImage: copiedToken == copyKey ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Reuse Prompt") {
                    reusePrompt(textToReuse)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func stateBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func taskStateColor(_ state: TaskLifecycleState) -> Color {
        switch state {
        case .active: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .queued: return .orange
        case .done: return .green
        case .paused: return .indigo
        }
    }

    private func filterTasks(_ tasks: [SessionTaskRecord]) -> [SessionTaskRecord] {
        guard !trimmedQuery.isEmpty else { return tasks }
        return tasks.filter { task in
            task.title.localizedCaseInsensitiveContains(trimmedQuery)
                || task.request.localizedCaseInsensitiveContains(trimmedQuery)
                || (task.completionSummary?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    }

    private func copyToClipboard(_ text: String, token: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedToken = token
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedToken == token {
                copiedToken = nil
            }
        }
    }

    private func reusePrompt(_ text: String) {
        session.draftText = text
        session.glassForm = .expanded
        onReusePrompt?()
    }

    private static func cleanedPromptText(_ raw: String) -> String {
        if raw.hasPrefix("🎙️ ") {
            return String(raw.dropFirst("🎙️ ".count))
        }
        return raw
    }
}
