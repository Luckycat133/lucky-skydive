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
    /// Queue priority; higher values are promoted first by `nextQueuedTask()`.
    public var priority: Int

    public init(
        id: Int,
        title: String,
        request: String,
        state: TaskLifecycleState = .active,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        completionSummary: String? = nil,
        priority: Int = 0
    ) {
        self.id = id
        self.title = title
        self.request = request
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completionSummary = completionSummary
        self.priority = priority
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, request, state, createdAt, updatedAt, completionSummary, priority
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        request = try c.decode(String.self, forKey: .request)
        state = try c.decode(TaskLifecycleState.self, forKey: .state)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        completionSummary = try c.decodeIfPresent(String.self, forKey: .completionSummary)
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
    }
}

/// A persisted conversation/history line for a task, used to replay context when resuming.
public struct HistoryEntryRecord: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let taskID: Int?
    public let role: String
    public let channel: String
    public let text: String
    public let createdAt: Date

    public init(id: Int, taskID: Int?, role: String, channel: String, text: String, createdAt: Date = Date()) {
        self.id = id
        self.taskID = taskID
        self.role = role
        self.channel = channel
        self.text = text
        self.createdAt = createdAt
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
        try Self.ensureSecureDirectory(directory)
        let candidateURL = directory.appendingPathComponent("skydive.sqlite3")
        try Self.rejectSymlinkIfPresent(at: candidateURL)
        self.dbURL = candidateURL
        var handle: OpaquePointer?
        if sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            if let handle { sqlite3_close_v2(handle) }
            throw SkydiveError.storageError("Failed to open skydive.sqlite3: \(msg)")
        }
        self.db = handle
        do {
            try Self.bootstrapSchema(db: handle)
            try Self.migrateSchema(db: handle)
            Self.enforceOwnerOnlyMode(path: dbURL.path)
        } catch {
            Self.finalizeAllStatements(db: handle)
            if let handle { sqlite3_close_v2(handle) }
            self.db = nil
            throw error
        }
    }

    deinit {
        if let db {
            Self.finalizeAllStatements(db: db)
            sqlite3_close_v2(db)
        }
    }

    private static func ensureSecureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rejectSymlinkIfPresent(at: directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private static func rejectSymlinkIfPresent(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw SkydiveError.storageError("Refusing symlink at \(url.path)")
        }
    }

    private static func enforceOwnerOnlyMode(path: String) {
        _ = chmod(path, 0o600)
    }

    private static func finalizeAllStatements(db: OpaquePointer?) {
        guard let db else { return }
        while let stmt = sqlite3_next_stmt(db, nil) {
            sqlite3_finalize(stmt)
        }
    }

    public static func validateNotePath(_ path: String) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw SkydiveError.invalidConfiguration("Invalid note path")
        }
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        for comp in components {
            if comp == ".." {
                throw SkydiveError.invalidConfiguration("Path traversal is not allowed in note path: \(path)")
            }
        }
        let cleaned = components.filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
        guard !cleaned.isEmpty else {
            throw SkydiveError.invalidConfiguration("Invalid note path")
        }
        return cleaned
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

    /// Additive, idempotent migrations for databases created by older builds.
    private static func migrateSchema(db: OpaquePointer?) throws {
        let migrations = [
            "ALTER TABLE tasks ADD COLUMN priority INTEGER NOT NULL DEFAULT 0;"
        ]
        for sql in migrations {
            var errMsg: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
                let msg = errMsg.map { String(cString: $0) } ?? "Migration error"
                sqlite3_free(errMsg)
                // Column already present (fresh or previously migrated database) — safe to ignore.
                if msg.lowercased().contains("duplicate column") { continue }
                throw SkydiveError.storageError("Schema migration failed: \(msg)")
            }
        }
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_history_task ON history_entries(task_id, id);", nil, nil, nil)
    }

    private static let taskColumns = "id, title, request, state, created_at, updated_at, completion_summary, priority"

    private func readTaskRow(_ stmt: OpaquePointer?, defaultState: TaskLifecycleState) -> SessionTaskRecord {
        SessionTaskRecord(
            id: Int(sqlite3_column_int64(stmt, 0)),
            title: colText(stmt, 1),
            request: colText(stmt, 2),
            state: TaskLifecycleState(rawValue: colText(stmt, 3)) ?? defaultState,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
            completionSummary: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : colText(stmt, 6),
            priority: Int(sqlite3_column_int64(stmt, 7))
        )
    }

    // MARK: - Tasks

    public func createTask(title: String, request: String, state: TaskLifecycleState = .active, priority: Int = 0) throws -> SessionTaskRecord {
        let now = Date()
        let sql = "INSERT INTO tasks (title, request, state, created_at, updated_at, priority) VALUES (?, ?, ?, ?, ?, ?);"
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
        sqlite3_bind_int64(stmt, 6, Int64(priority))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step createTask")
        }
        let rowID = Int(sqlite3_last_insert_rowid(db))
        return SessionTaskRecord(id: rowID, title: title, request: request, state: state, createdAt: now, updatedAt: now, priority: priority)
    }

    public func updateTask(id: Int, title: String? = nil, state: TaskLifecycleState? = nil, completionSummary: String? = nil, priority: Int? = nil) throws {
        var sets: [String] = ["updated_at = ?"]
        if title != nil { sets.append("title = ?") }
        if state != nil { sets.append("state = ?") }
        if completionSummary != nil { sets.append("completion_summary = ?") }
        if priority != nil { sets.append("priority = ?") }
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
        if let priority { sqlite3_bind_int64(stmt, idx, Int64(priority)); idx += 1 }
        sqlite3_bind_int64(stmt, idx, Int64(id))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError("step updateTask")
        }
    }

    public func listTasks(limit: Int = 50) -> [SessionTaskRecord] {
        let sql = "SELECT \(Self.taskColumns) FROM tasks ORDER BY updated_at DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var out: [SessionTaskRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(readTaskRow(stmt, defaultState: .done))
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

    /// Returns the next `.queued` task: highest priority first, then FIFO by creation time.
    public func nextQueuedTask() -> SessionTaskRecord? {
        let sql = "SELECT \(Self.taskColumns) FROM tasks WHERE state = 'queued' ORDER BY priority DESC, created_at ASC, id ASC LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readTaskRow(stmt, defaultState: .queued)
    }

    /// Deletes a task together with its per-task notes and history entries (shared `task_id = 0` notes are untouched).
    public func deleteTask(id: Int) throws {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            throw lastError("begin deleteTask")
        }
        let statements = [
            "DELETE FROM note_files WHERE task_id = ?;",
            "DELETE FROM history_entries WHERE task_id = ?;",
            "DELETE FROM tasks WHERE id = ?;"
        ]
        do {
            for sql in statements {
                // Never cascade into the shared memory namespace.
                if id == 0 && sql.contains("note_files") { continue }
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
            guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
                throw lastError("commit deleteTask")
            }
        } catch {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw error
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

    /// Notes scoped to a single task (`task_id = taskID`), ordered by path.
    public func listNotes(taskID: Int) -> [NoteFileRecord] {
        let sql = "SELECT task_id, path, content, updated_at FROM note_files WHERE task_id = ? ORDER BY path ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(taskID))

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

    /// Returns the most recent `limit` history entries for a task in chronological (oldest-first) order,
    /// suitable for replaying context when a paused/queued task is resumed.
    public func listHistory(taskID: Int, limit: Int = 30) -> [HistoryEntryRecord] {
        let sql = """
        SELECT id, task_id, role, channel, text, created_at FROM (
            SELECT id, task_id, role, channel, text, created_at FROM history_entries
            WHERE task_id = ? ORDER BY id DESC LIMIT ?
        ) ORDER BY id ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(taskID))
        sqlite3_bind_int64(stmt, 2, Int64(max(0, limit)))

        var out: [HistoryEntryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(HistoryEntryRecord(
                id: Int(sqlite3_column_int64(stmt, 0)),
                taskID: sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 1)),
                role: colText(stmt, 2),
                channel: colText(stmt, 3),
                text: colText(stmt, 4),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
            ))
        }
        return out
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
