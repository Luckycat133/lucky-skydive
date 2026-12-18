import SkydiveTransceiver
import SwiftUI

/// Persistent Memory & Task Notes editor mirroring `Skydive.SkydiveNotesView`.
struct SkydiveNotesWindowView: View {
    @Bindable var session: DesktopSession

    @State private var selectedNoteID: String?
    @State private var draftContent: String = ""
    @State private var isDirty = false

    private var selectedNote: NoteFileRecord? {
        session.savedNotes.first(where: { $0.id == selectedNoteID }) ?? session.savedNotes.first
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedNoteID) {
                Section("Shared Memory") {
                    ForEach(session.savedNotes.filter { $0.taskID == 0 }) { note in
                        HStack(spacing: 8) {
                            Image(systemName: note.path == "memory.md" ? "brain.head.profile" : "slider.horizontal.3")
                                .foregroundStyle(Color(red: 53/255, green: 102/255, blue: 240/255))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(note.path)
                                    .font(.system(size: 13, weight: .medium))
                                Text(note.updatedAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .tag(note.id)
                    }
                }

                let taskNotes = session.savedNotes.filter { $0.taskID > 0 }
                if !taskNotes.isEmpty {
                    Section("Task Notes") {
                        ForEach(taskNotes) { note in
                            Label("task\(note.taskID)/\(note.path)", systemImage: "doc.text")
                                .tag(note.id)
                        }
                    }
                }

                Section("Recent Tasks") {
                    if session.recentTasks.isEmpty {
                        Text("No tasks yet")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(session.recentTasks.prefix(15)) { task in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(taskDotColor(task.state))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(task.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Text("#\(task.id) · \(task.state.rawValue)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                if task.state == .paused {
                                    Button {
                                        session.resumeTask(task)
                                    } label: {
                                        Image(systemName: "play.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(Color(red: 53/255, green: 102/255, blue: 240/255))
                                    }
                                    .buttonStyle(.plain)
                                    .help("Resume interrupted task")
                                } else if task.state == .queued {
                                    Button {
                                        session.cancelQueuedTask(task)
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Remove from queue")
                                }
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            if let note = selectedNote {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.plaintext")
                            .foregroundStyle(.secondary)
                        Text(note.taskID == 0 ? note.path : "task\(note.taskID)/\(note.path)")
                            .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        Spacer()
                        Label(isDirty ? "Unsaved" : "Saved", systemImage: isDirty ? "circle.fill" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(isDirty ? .orange : .green)
                        Button("Save") {
                            Task {
                                await session.saveNote(taskID: note.taskID, path: note.path, content: draftContent)
                                isDirty = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!isDirty)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.bar)

                    Divider()

                    TextEditor(text: $draftContent)
                        .font(.system(size: 13, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(14)
                        .onChange(of: draftContent) { _, newValue in
                            isDirty = (newValue != note.content)
                        }

                    Divider()

                    HStack {
                        let words = draftContent.split { $0.isWhitespace || $0.isNewline }.count
                        Text("\(words) words · \(draftContent.count) characters")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text("SQLite · skydive.sqlite3")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.bar)
                }
            } else {
                ContentUnavailableView("Select a Note", systemImage: "note.text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 740, minHeight: 480)
        .onAppear {
            Task {
                await session.reloadTasksAndNotes()
                if selectedNoteID == nil, let first = session.savedNotes.first {
                    selectedNoteID = first.id
                    draftContent = first.content
                }
            }
        }
        .onChange(of: selectedNoteID) { _, _ in
            if let note = selectedNote {
                draftContent = note.content
                isDirty = false
            }
        }
    }

    private func taskDotColor(_ state: TaskLifecycleState) -> Color {
        switch state {
        case .active: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .queued: return .orange
        case .done: return .green
        case .paused: return .secondary
        }
    }
}
