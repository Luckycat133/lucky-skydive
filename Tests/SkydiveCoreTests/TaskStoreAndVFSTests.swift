import AccessibilitySupport
import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import ImageIO
import Metal
import SkydiveSupport
import SkydiveTransceiver
import SkyPermissions
import UniformTypeIdentifiers
import XCTest

final class TaskStoreAndVFSTests: XCTestCase {
    private func makeTempStore(_ label: String) throws -> (TaskStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skydive-taskstore-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try TaskStore(directory: dir)
        return (store, dir)
    }

    func testSQLiteTaskStorePersistenceAndReset() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("skydive-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try TaskStore(directory: tempDir)
        let notes = await store.listNotes()
        XCTAssertTrue(notes.contains(where: { $0.path == "memory.md" }))
        XCTAssertTrue(notes.contains(where: { $0.path == "preferences.md" }))

        let activeTask = try await store.createTask(title: "Active work", request: "Keep running", state: .active)
        let doneTask = try await store.createTask(title: "Old work", request: "Already finished", state: .done)
        try await store.appendNote(taskID: 0, path: "memory.md", content: "- Test preference")

        let readBack = await store.readNote(taskID: 0, path: "memory.md") ?? ""
        XCTAssertTrue(readBack.contains("Test preference"))

        try await store.resetMemoryAndCompletedTasks()
        let remainingTasks = await store.listTasks()
        XCTAssertTrue(remainingTasks.contains(where: { $0.id == activeTask.id }))
        XCTAssertFalse(remainingTasks.contains(where: { $0.id == doneTask.id }))

        let resetMemory = await store.readNote(taskID: 0, path: "memory.md") ?? ""
        XCTAssertFalse(resetMemory.contains("Test preference"))
    }

    func testTaskStoreQueuePromotionAndCrashRecovery() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("skydive-queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try TaskStore(directory: tempDir)
        let crashed = try await store.createTask(title: "In-flight", request: "Finish report", state: .active)
        let q1 = try await store.createTask(title: "First queued", request: "Open Safari", state: .queued)
        _ = try await store.createTask(title: "Second queued", request: "Open Mail", state: .queued)

        let recoveredCount = try await store.recoverInterruptedTasks()
        XCTAssertEqual(recoveredCount, 1)

        let all = await store.listTasks()
        let crashedAfter = all.first(where: { $0.id == crashed.id })
        XCTAssertEqual(crashedAfter?.state, .paused)

        let next = await store.nextQueuedTask()
        XCTAssertEqual(next?.id, q1.id)
    }

    func testTaskStorePriorityQueuePromotesHigherPriorityAndKeepsFIFOForTies() async throws {
        let (store, dir) = try makeTempStore("priority")
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try await store.createTask(title: "Active VIP", request: "Not queued", state: .active, priority: 99)
        let low1 = try await store.createTask(title: "Low 1", request: "Oldest", state: .queued)
        let low2 = try await store.createTask(title: "Low 2", request: "Second", state: .queued, priority: 0)
        let high = try await store.createTask(title: "High", request: "Urgent", state: .queued, priority: 5)
        let mid = try await store.createTask(title: "Mid", request: "Soon", state: .queued, priority: 2)
        let mid2 = try await store.createTask(title: "Mid 2", request: "Soon too", state: .queued, priority: 2)

        XCTAssertEqual(high.priority, 5)
        let persistedHigh = await store.listTasks().first(where: { $0.id == high.id })
        XCTAssertEqual(persistedHigh?.priority, 5)

        var order: [Int] = []
        while let next = await store.nextQueuedTask() {
            XCTAssertEqual(next.state, .queued)
            order.append(next.id)
            try await store.updateTask(id: next.id, state: .done)
            if order.count > 10 { break }
        }
        XCTAssertEqual(order, [high.id, mid.id, mid2.id, low1.id, low2.id])
        let drained = await store.nextQueuedTask()
        XCTAssertNil(drained)
    }

    func testTaskStoreHistoryReplayIsChronologicalAndScopedToTask() async throws {
        let (store, dir) = try makeTempStore("history")
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = try await store.createTask(title: "A", request: "Task A", state: .paused)
        let b = try await store.createTask(title: "B", request: "Task B", state: .paused)

        await store.appendHistory(taskID: a.id, role: "user", channel: "voice", text: "a1")
        await store.appendHistory(taskID: b.id, role: "user", channel: "text", text: "b1")
        await store.appendHistory(taskID: a.id, role: "assistant", channel: "text", text: "a2")
        await store.appendHistory(taskID: nil, role: "system", channel: "text", text: "global")
        await store.appendHistory(taskID: a.id, role: "user", channel: "text", text: "a3")

        let historyA = await store.listHistory(taskID: a.id)
        XCTAssertEqual(historyA.map(\.text), ["a1", "a2", "a3"])
        XCTAssertEqual(historyA.map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(historyA.map(\.channel), ["voice", "text", "text"])
        XCTAssertTrue(historyA.allSatisfy { $0.taskID == a.id })
        XCTAssertEqual(historyA.map(\.id), historyA.map(\.id).sorted())

        // A limit keeps the most recent entries, still oldest-first.
        let tailA = await store.listHistory(taskID: a.id, limit: 2)
        XCTAssertEqual(tailA.map(\.text), ["a2", "a3"])

        let historyB = await store.listHistory(taskID: b.id)
        XCTAssertEqual(historyB.map(\.text), ["b1"])

        let none = await store.listHistory(taskID: 9_999)
        XCTAssertTrue(none.isEmpty)
    }

    func testTaskStoreDeleteTaskCascadesButPreservesSharedMemory() async throws {
        let (store, dir) = try makeTempStore("cascade")
        defer { try? FileManager.default.removeItem(at: dir) }

        let doomed = try await store.createTask(title: "Doomed", request: "Delete me", state: .paused)
        let keeper = try await store.createTask(title: "Keeper", request: "Keep me", state: .paused)
        let doomedPath = "task\(doomed.id)/notes.md"
        let keeperPath = "task\(keeper.id)/notes.md"

        try await store.writeNote(taskID: doomed.id, path: doomedPath, content: "doomed notes")
        try await store.writeNote(taskID: keeper.id, path: keeperPath, content: "keeper notes")
        try await store.appendNote(taskID: 0, path: "memory.md", content: "- Shared fact survives")
        await store.appendHistory(taskID: doomed.id, role: "user", channel: "text", text: "doomed history")
        await store.appendHistory(taskID: keeper.id, role: "user", channel: "text", text: "keeper history")

        try await store.deleteTask(id: doomed.id)

        let tasks = await store.listTasks()
        XCTAssertFalse(tasks.contains(where: { $0.id == doomed.id }))
        XCTAssertTrue(tasks.contains(where: { $0.id == keeper.id }))

        let doomedNotes = await store.listNotes(taskID: doomed.id)
        XCTAssertTrue(doomedNotes.isEmpty)
        let doomedRead = await store.readNote(taskID: doomed.id, path: doomedPath)
        XCTAssertNil(doomedRead)
        let doomedHistory = await store.listHistory(taskID: doomed.id)
        XCTAssertTrue(doomedHistory.isEmpty)

        let keeperNote = await store.readNote(taskID: keeper.id, path: keeperPath)
        XCTAssertEqual(keeperNote, "keeper notes")
        let keeperHistory = await store.listHistory(taskID: keeper.id)
        XCTAssertEqual(keeperHistory.map(\.text), ["keeper history"])

        let memory = await store.readNote(taskID: 0, path: "memory.md") ?? ""
        XCTAssertTrue(memory.contains("Shared fact survives"))
        let preferences = await store.readNote(taskID: 0, path: "preferences.md")
        XCTAssertNotNil(preferences)

        // Deleting the shared namespace id never wipes memory.md / preferences.md.
        try await store.deleteTask(id: 0)
        let shared = await store.listNotes(taskID: 0).map(\.path)
        XCTAssertEqual(Set(shared), ["memory.md", "preferences.md"])
        let memoryAfter = await store.readNote(taskID: 0, path: "memory.md") ?? ""
        XCTAssertTrue(memoryAfter.contains("Shared fact survives"))
    }

    // MARK: - SkydiveSystemPrompt multi-display peek guidance

    func testTaskVFSScopeResolverSharedMemoryAndPreferences() {
        for raw in ["memory.md", "/memory.md", "MEMORY.md", "preferences.md", "/Preferences.md"] {
            let target = TaskVFSScopeResolver.resolve(path: raw, activeTaskID: 7)
            XCTAssertEqual(target.taskID, 0, "Expected shared scope 0 for \(raw)")
            XCTAssertTrue(target.isShared)
            XCTAssertEqual(target.relativePath, raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased())
            XCTAssertEqual(target.scopedDisplayPath, target.relativePath)
        }
    }

    func testTaskVFSScopeResolverUnprefixedAndExplicitTaskPaths() {
        let activeScoped = TaskVFSScopeResolver.resolve(path: "notes.md", activeTaskID: 3)
        XCTAssertEqual(activeScoped, VFSScopeTarget(taskID: 3, relativePath: "notes.md"))
        XCTAssertFalse(activeScoped.isShared)
        XCTAssertEqual(activeScoped.scopedDisplayPath, "task3/notes.md")

        let nestedScoped = TaskVFSScopeResolver.resolve(path: "/scratch/plan.md", activeTaskID: 3)
        XCTAssertEqual(nestedScoped, VFSScopeTarget(taskID: 3, relativePath: "scratch/plan.md"))
        XCTAssertEqual(nestedScoped.scopedDisplayPath, "task3/scratch/plan.md")

        let noActiveTask = TaskVFSScopeResolver.resolve(path: "notes.md", activeTaskID: nil)
        XCTAssertEqual(noActiveTask, VFSScopeTarget(taskID: 0, relativePath: "notes.md"))

        let explicitTask = TaskVFSScopeResolver.resolve(path: "task5/notes.md", activeTaskID: 3)
        XCTAssertEqual(explicitTask, VFSScopeTarget(taskID: 5, relativePath: "notes.md"))
        XCTAssertEqual(explicitTask.scopedDisplayPath, "task5/notes.md")

        let explicitWithSlash = TaskVFSScopeResolver.resolve(path: "/task12/checkpoints/step1.md", activeTaskID: nil)
        XCTAssertEqual(explicitWithSlash, VFSScopeTarget(taskID: 12, relativePath: "checkpoints/step1.md"))
    }

    // MARK: - TaskResumeContextBuilder

    func testTaskResumeContextBuilderChronologicalReplayAndNotes() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        // Intentionally out-of-order inputs
        let history = [
            HistoryEntryRecord(id: 3, taskID: 4, role: "user", channel: "text", text: "Now click Save", createdAt: t0.addingTimeInterval(20)),
            HistoryEntryRecord(id: 1, taskID: 4, role: "user", channel: "voice", text: "Open Notes app", createdAt: t0),
            HistoryEntryRecord(id: 2, taskID: 4, role: "assistant", channel: "text", text: "Opened Notes", createdAt: t0.addingTimeInterval(10))
        ]
        let notes = [
            NoteFileRecord(taskID: 4, path: "notes.md", content: "Draft saved in window 1.")
        ]

        let context = TaskResumeContextBuilder.build(
            taskID: 4,
            completionSummary: "Paused by user",
            history: history,
            notes: notes
        )
        let unwrapped = try? XCTUnwrap(context)
        XCTAssertNotNil(unwrapped)
        let text = unwrapped ?? ""

        XCTAssertTrue(text.contains("RESUMING paused task #4."))
        XCTAssertTrue(text.contains("Last status: Paused by user"))
        XCTAssertTrue(text.contains("### notes.md\nDraft saved in window 1."))

        // Verify chronological oldest-first ordering
        let idx1 = text.range(of: "Open Notes app")?.lowerBound
        let idx2 = text.range(of: "Opened Notes")?.lowerBound
        let idx3 = text.range(of: "Now click Save")?.lowerBound
        XCTAssertNotNil(idx1)
        XCTAssertNotNil(idx2)
        XCTAssertNotNil(idx3)
        if let idx1, let idx2, let idx3 {
            XCTAssertLessThan(idx1, idx2)
            XCTAssertLessThan(idx2, idx3)
        }

        XCTAssertNil(TaskResumeContextBuilder.build(taskID: 4, completionSummary: nil, history: [], notes: []))
        XCTAssertNil(TaskResumeContextBuilder.build(taskID: 4, completionSummary: "   \n ", history: [], notes: []))
    }

    func testTaskResumeContextBuilderCapsAt4000Characters() {
        let base = Date(timeIntervalSince1970: 2_000)
        let history = (1...20).map { i in
            HistoryEntryRecord(
                id: i,
                taskID: 9,
                role: i % 2 == 0 ? "assistant" : "user",
                channel: "text",
                text: "Entry \(i): " + String(repeating: "a", count: 350),
                createdAt: base.addingTimeInterval(Double(i))
            )
        }
        let notes = (1...8).map { i in
            NoteFileRecord(
                taskID: 9,
                path: "note\(i).md",
                content: String(repeating: "n", count: 800)
            )
        }

        let context = TaskResumeContextBuilder.build(
            taskID: 9,
            completionSummary: String(repeating: "s", count: 300),
            history: history,
            notes: notes
        )
        XCTAssertNotNil(context)
        XCTAssertLessThanOrEqual(context?.count ?? Int.max, 4_000)
        XCTAssertTrue(context?.hasSuffix("…(truncated)") == true)
    }

    // MARK: - TaskPriorityClassifier

    func testTaskPriorityClassifierNormalVoiceUrgentAndRunNext() {
        XCTAssertEqual(TaskPriorityClassifier.classify(request: "Organize my desktop folders"), 0)
        // Words containing "now" as a substring must not trigger urgent priority.
        XCTAssertEqual(TaskPriorityClassifier.classify(request: "Close the Safari window"), 0)
        XCTAssertEqual(TaskPriorityClassifier.classify(request: "Check what I know"), 0)

        XCTAssertEqual(TaskPriorityClassifier.classify(request: "Check my inbox", source: .voice), 10)

        for urgent in [
            "This is urgent, reply to Alice",
            "Stop the export immediately",
            "Send the status update now",
            "马上保存当前文档",
            "立刻切回终端",
            "紧急：取消订单"
        ] {
            XCTAssertEqual(TaskPriorityClassifier.classify(request: urgent, source: .text), 10, "Expected 10 for \(urgent)")
        }

        XCTAssertEqual(TaskPriorityClassifier.classify(request: "Low priority background task", source: .text, promoteRunNext: true), 20)
        XCTAssertEqual(TaskPriorityClassifier.classify(request: "Voice task", source: .runNext), 20)
    }

    // MARK: - GuardianApprovalGate
}


