import SkydiveTransceiver
import SwiftUI

/// Persistent Memory & Task Notes editor mirroring `Skydive.SkydiveNotesView`.
struct SkydiveNotesWindowView: View {
    @Bindable var session: DesktopSession

    @State private var selectedNoteID: String?
    @State private var draftContent: String = ""
    @State private var isDirty = false
    @State private var newHotword = ""
    @State private var newAliasPhrase = ""
    @State private var newAliasTarget = ""
    @State private var newMisheard = ""
    @State private var newCorrection = ""

    private static let learnedKnowledgeTabID = "__learned_knowledge__"

    private var selectedNote: NoteFileRecord? {
        guard selectedNoteID != Self.learnedKnowledgeTabID else { return nil }
        return session.savedNotes.first(where: { $0.id == selectedNoteID }) ?? session.savedNotes.first
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedNoteID) {
                Section("Shared Memory") {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.purple)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Learned Memory")
                                .font(.system(size: 13, weight: .medium))
                            Text("\(session.learnedKnowledge.hotwords.count) hotwords · \(session.learnedKnowledge.aliases.count) aliases · \(session.learnedKnowledge.workflows.count) workflows")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .tag(Self.learnedKnowledgeTabID)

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
            if selectedNoteID == Self.learnedKnowledgeTabID {
                learnedMemoryDetailView
            } else if let note = selectedNote {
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

    private var learnedMemoryDetailView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Auto-Learned Memory", systemImage: "sparkles")
                        .font(.headline)
                    Text("Skydive automatically learns your ASR hotwords, phonetic corrections, shorthand references, and proven multi-step procedures. You can inspect, add, or delete anything below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                GroupBox("ASR Hotwords (\(session.learnedKnowledge.hotwords.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Add hotword (e.g. Antigravity, GEMINI-4-NEON)", text: $newHotword)
                            Button("Add") {
                                let term = newHotword.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !term.isEmpty else { return }
                                newHotword = ""
                                Task {
                                    await session.adaptiveMemory.learnHotword(term)
                                    await session.reloadLearnedKnowledge()
                                }
                            }
                            .disabled(newHotword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if session.learnedKnowledge.hotwords.isEmpty {
                            Text("No learned hotwords yet — Skydive harvests app & technical terms automatically as you talk.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], alignment: .leading, spacing: 6) {
                                ForEach(session.learnedKnowledge.hotwords) { hw in
                                    HStack(spacing: 4) {
                                        Text(hw.term)
                                            .font(.caption)
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        Button {
                                            Task {
                                                await session.adaptiveMemory.removeHotword(term: hw.term)
                                                await session.reloadLearnedKnowledge()
                                            }
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Voice ASR Corrections (\(session.learnedKnowledge.asrCorrections.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Misheard (e.g. 詹姆斯尼昂)", text: $newMisheard)
                            Text("→").foregroundStyle(.secondary)
                            TextField("Correct (e.g. GEMINI-4-NEON)", text: $newCorrection)
                            Button("Add") {
                                let m = newMisheard.trimmingCharacters(in: .whitespacesAndNewlines)
                                let r = newCorrection.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !m.isEmpty, !r.isEmpty else { return }
                                newMisheard = ""
                                newCorrection = ""
                                Task {
                                    await session.adaptiveMemory.learnASRCorrection(misheard: m, replacement: r)
                                    await session.reloadLearnedKnowledge()
                                }
                            }
                            .disabled(newMisheard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newCorrection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        ForEach(session.learnedKnowledge.asrCorrections) { rule in
                            HStack {
                                Text("“\(rule.misheard)” → “\(rule.replacement)”")
                                    .font(.system(size: 12, design: .monospaced))
                                Spacer()
                                Button {
                                    Task {
                                        await session.adaptiveMemory.removeASRCorrection(misheard: rule.misheard)
                                        await session.reloadLearnedKnowledge()
                                    }
                                } label: {
                                    Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("User References & Aliases (\(session.learnedKnowledge.aliases.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("When I say… (e.g. 工作室)", text: $newAliasPhrase)
                            Text("→").foregroundStyle(.secondary)
                            TextField("Target (e.g. Gemini Web Studio)", text: $newAliasTarget)
                            Button("Add") {
                                let p = newAliasPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
                                let t = newAliasTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !p.isEmpty, !t.isEmpty else { return }
                                newAliasPhrase = ""
                                newAliasTarget = ""
                                Task {
                                    await session.adaptiveMemory.learnAlias(phrase: p, target: t)
                                    await session.reloadLearnedKnowledge()
                                }
                            }
                            .disabled(newAliasPhrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newAliasTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        ForEach(session.learnedKnowledge.aliases) { alias in
                            HStack {
                                Text("“\(alias.phrase)” → \(alias.target)")
                                    .font(.system(size: 12.5))
                                Spacer()
                                Button {
                                    Task {
                                        await session.adaptiveMemory.removeAlias(phrase: alias.phrase)
                                        await session.reloadLearnedKnowledge()
                                    }
                                } label: {
                                    Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Learned Fixed Procedures (\(session.learnedKnowledge.workflows.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        if session.learnedKnowledge.workflows.isEmpty {
                            Text("Completed desktop tasks are distilled here automatically so Skydive reuses proven methods next time.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        } else {
                            ForEach(session.learnedKnowledge.workflows) { wf in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(wf.trigger)
                                            .font(.system(size: 12.5, weight: .medium))
                                        Text(wf.steps.joined(separator: " → "))
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("×\(wf.successCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                    Button {
                                        Task {
                                            await session.adaptiveMemory.removeWorkflow(id: wf.id)
                                            await session.reloadLearnedKnowledge()
                                        }
                                    } label: {
                                        Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(16)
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
