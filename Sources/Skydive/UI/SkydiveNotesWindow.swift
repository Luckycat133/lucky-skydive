import SkydiveTransceiver
import SwiftUI

/// Persistent Memory & Task Notes browser/editor mirroring `Skydive.SkydiveNotesView`.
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
                        Label(note.path, systemImage: note.path == "memory.md" ? "brain" : "slider.horizontal.3")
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
                    ForEach(session.recentTasks.prefix(15)) { task in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text("#\(task.id) · \(task.state.rawValue)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            if let note = selectedNote {
                VStack(spacing: 0) {
                    HStack {
                        Text(note.taskID == 0 ? note.path : "task\(note.taskID)/\(note.path)")
                            .font(.headline.monospaced())
                        Spacer()
                        if isDirty {
                            Text("Unsaved changes")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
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
                    .padding(12)
                    .background(.bar)

                    Divider()

                    TextEditor(text: $draftContent)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(12)
                        .onChange(of: draftContent) { _, newValue in
                            isDirty = (newValue != note.content)
                        }
                }
            } else {
                ContentUnavailableView("Select a Note", systemImage: "note.text")
            }
        }
        .frame(minWidth: 720, minHeight: 460)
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
}
