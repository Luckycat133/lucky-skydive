import Foundation
import SkydiveSupport
import SQLite3

public enum TaskLifecycleState: String, Codable, Sendable {
    case active
    case queued
    case done
    case paused
}

public struct SessionTaskRecord: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public var title: String
    public var request: String
    public var state: TaskLifecycleState
    public var createdAt: Date
    public var updatedAt: Date
    public var completionSummary: String?

    public init(
        id: Int,
        title: String,
        request: String,
        state: TaskLifecycleState = .active,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        completionSummary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.request = request
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completionSummary = completionSummary
    }
}

public struct NoteFileRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(taskID):\(path)" }
    public let taskID: Int // 0 = shared memory (memory.md, preferences.md)
    public let path: String
    public var content: String
    public var updatedAt: Date

    public init(taskID: Int, path: String, content: String, updatedAt: Date = Date()) {
        self.taskID = taskID
        self.path = path
        self.content = content
        self.updatedAt = updatedAt
    }
}

/// Persistent SQLite3 task & memory store mirroring Skydive's `skydive.sqlite3` schema
/// (`tasks`, `note_files` including `memory.md` and `preferences.md`, and `history_entries`).
public actor TaskStore {
    private var db: OpaquePointer?
    private let dbURL: URL

    public init(directory: URL = SkydiveConstants.applicationSupportURL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.dbURL = directory.appendingPathComponent("skydive.sqlite3")
        var handle: OpaquePointer?
        if sqlite3_open(dbURL.path, &handle) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            sqlite3_close(handle)
            throw SkydiveError.storageError("Failed to open skydive.sqlite3: \(msg)")
        }
        self.db = handle
        try Self.bootstrapSchema(db: handle)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private static func bootstrapSchema(db: OpaquePointer?) throws {
        let sql = """
        PRAGMA journal_mode=WAL;
        PRAGMA foreign_keys=ON;

        CREATE TABLE IF NOT EXISTS tasks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            request TEXT NOT NULL,
            state TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            completion_summary TEXT
        );

        CREATE TABLE IF NOT EXISTS note_files (
            task_id INTEGER NOT NULL DEFAULT 0,
            path TEXT NOT NULL,
            content TEXT NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (task_id, path)
        );

        CREATE TABLE IF NOT EXISTS history_entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            task_id INTEGER,
            role TEXT NOT NULL,
            channel TEXT NOT NULL,
            text TEXT NOT NULL,
            created_at REAL NOT NULL
        );

        INSERT OR IGNORE INTO note_files (task_id, path, content, updated_at)
        VALUES (0, 'memory.md', '# Skydive Memory\n\nLong-term observations and user workflow notes.\n', strftime('%s','now'));

        INSERT OR IGNORE INTO note_files (task_id, path, content, updated_at)
        VALUES (0, 'preferences.md', '# User Preferences\n\nRecord preferred apps, shortcuts, and habits here.\n', strftime('%s','now'));
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "Schema error"
            sqlite3_free(errMsg)
            throw SkydiveError.storageError(msg)
        }
    }

    // MARK: - Tasks

    public func createTask(title: String, request: String, state: TaskLifecycleState = .active) throws -> SessionTaskRecord {
        let now = Date()
        let sql = "INSERT INTO tasks (title, request, state, created_at, updated_at) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError("prepare createTask")
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: title)
        bindText(stmt, index: 2, value: request)
        bindText(stmt, index: 3, value: state.rawValue)
        sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step createTask")
        }
        let rowID = Int(sqlite3_last_insert_rowid(db))
        return SessionTaskRecord(id: rowID, title: title, request: request, state: state, createdAt: now, updatedAt: now)
    }

    public func updateTask(id: Int, title: String? = nil, state: TaskLifecycleState? = nil, completionSummary: String? = nil) throws {
        var sets: [String] = ["updated_at = ?"]
        if title != nil { sets.append("title = ?") }
        if state != nil { sets.append("state = ?") }
        if completionSummary != nil { sets.append("completion_summary = ?") }
        let sql = "UPDATE tasks SET \(sets.joined(separator: ", ")) WHERE id = ?;"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError("prepare updateTask")
        }
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        sqlite3_bind_double(stmt, idx, Date().timeIntervalSince1970); idx += 1
        if let title { bindText(stmt, index: idx, value: title); idx += 1 }
        if let state { bindText(stmt, index: idx, value: state.rawValue); idx += 1 }
        if let completionSummary { bindText(stmt, index: idx, value: completionSummary); idx += 1 }
        sqlite3_bind_int64(stmt, idx, Int64(id))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step updateTask")
        }
    }

    public func listTasks(limit: Int = 50) -> [SessionTaskRecord] {
        let sql = "SELECT id, title, request, state, created_at, updated_at, completion_summary FROM tasks ORDER BY updated_at DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var out: [SessionTaskRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(stmt, 0))
            let title = colText(stmt, 1)
            let req = colText(stmt, 2)
            let state = TaskLifecycleState(rawValue: colText(stmt, 3)) ?? .done
            let created = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
            let summary = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : colText(stmt, 6)
            out.append(SessionTaskRecord(id: id, title: title, request: req, state: state, createdAt: created, updatedAt: updated, completionSummary: summary))
        }
        return out
    }

    /// On startup, converts any leftover `.active` tasks (e.g. after crash/quit) into `.paused`
    /// so the user can resume them cleanly.
    @discardableResult
    public func recoverInterruptedTasks() throws -> Int {
        let now = Date().timeIntervalSince1970
        let sql = """
        UPDATE tasks
        SET state = 'paused',
            updated_at = ?,
            completion_summary = COALESCE(completion_summary, 'Paused when Skydive closed — click Resume to continue')
        WHERE state = 'active';
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError("prepare recoverInterruptedTasks")
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step recoverInterruptedTasks")
        }
        return Int(sqlite3_changes(db))
    }

    /// Returns the oldest `.queued` task in FIFO order so multi-task execution promotes cleanly.
    public func nextQueuedTask() -> SessionTaskRecord? {
        let sql = "SELECT id, title, request, state, created_at, updated_at, completion_summary FROM tasks WHERE state = 'queued' ORDER BY created_at ASC, id ASC LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return SessionTaskRecord(
            id: Int(sqlite3_column_int64(stmt, 0)),
            title: colText(stmt, 1),
            request: colText(stmt, 2),
            state: TaskLifecycleState(rawValue: colText(stmt, 3)) ?? .queued,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
            completionSummary: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : colText(stmt, 6)
        )
    }

    public func deleteTask(id: Int) throws {
        let sql = "DELETE FROM tasks WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError("prepare deleteTask")
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(id))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step deleteTask")
        }
    }

    // MARK: - VFS Memory Notes

    public func listNotes() -> [NoteFileRecord] {
        let sql = "SELECT task_id, path, content, updated_at FROM note_files ORDER BY task_id ASC, path ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var out: [NoteFileRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(NoteFileRecord(
                taskID: Int(sqlite3_column_int64(stmt, 0)),
                path: colText(stmt, 1),
                content: colText(stmt, 2),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            ))
        }
        return out
    }

    public func readNote(taskID: Int = 0, path: String) -> String? {
        let sql = "SELECT content FROM note_files WHERE task_id = ? AND path = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(taskID))
        bindText(stmt, index: 2, value: path)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return colText(stmt, 0)
        }
        return nil
    }

    public func writeNote(taskID: Int = 0, path: String, content: String) throws {
        let sql = """
        INSERT INTO note_files (task_id, path, content, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(task_id, path) DO UPDATE SET content = excluded.content, updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError("prepare writeNote")
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(taskID))
        bindText(stmt, index: 2, value: path)
        bindText(stmt, index: 3, value: content)
        sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step writeNote")
        }
    }

    public func appendNote(taskID: Int = 0, path: String, content: String) throws {
        let existing = readNote(taskID: taskID, path: path) ?? ""
        let combined = existing.isEmpty ? content : (existing.hasSuffix("\n") ? existing + content : existing + "\n" + content)
        try writeNote(taskID: taskID, path: path, content: combined)
    }

    public func memoryPromptSummary() -> String {
        let shared = listNotes().filter { $0.taskID == 0 }
        return shared.map { "### \($0.path)\n\($0.content.prefix(1500))" }.joined(separator: "\n\n")
    }

    public func appendHistory(taskID: Int?, role: String, channel: String, text: String) {
        let sql = "INSERT INTO history_entries (task_id, role, channel, text, created_at) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        if let taskID { sqlite3_bind_int64(stmt, 1, Int64(taskID)) } else { sqlite3_bind_null(stmt, 1) }
        bindText(stmt, index: 2, value: role)
        bindText(stmt, index: 3, value: channel)
        bindText(stmt, index: 4, value: text)
        sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func resetMemoryAndCompletedTasks() throws {
        let sql = """
        DELETE FROM tasks WHERE state = 'done';
        DELETE FROM history_entries;
        DELETE FROM note_files;
        INSERT INTO note_files (task_id, path, content, updated_at)
        VALUES (0, 'memory.md', '# Skydive Memory\n\nLong-term observations and user workflow notes.\n', strftime('%s','now'));
        INSERT INTO note_files (task_id, path, content, updated_at)
        VALUES (0, 'preferences.md', '# User Preferences\n\nRecord preferred apps, shortcuts, and habits here.\n', strftime('%s','now'));
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "Reset failed"
            sqlite3_free(errMsg)
            throw SkydiveError.storageError(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, transient) }
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: ptr)
    }

    private func lastError(_ op: String) -> SkydiveError {
        let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite failure"
        return SkydiveError.storageError("\(op): \(msg)")
    }
}
