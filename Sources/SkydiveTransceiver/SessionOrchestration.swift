import Foundation
import SkydiveSupport

// Pure, testable, thread-safe orchestration primitives extracted from `DesktopSession`
// so `SkydiveCoreTests` can verify VFS scoping, resume context replay, priority
// classification, single-flight guardian approvals, and voice tool queue transitions.

// MARK: - 1. TaskVFSScopeResolver

public struct VFSScopeTarget: Equatable, Hashable, Sendable {
    public let taskID: Int
    public let relativePath: String

    public var isShared: Bool { taskID == 0 }

    public var scopedDisplayPath: String {
        if taskID == 0 { return relativePath }
        let prefix = "task\(taskID)/"
        return relativePath.hasPrefix(prefix) ? relativePath : prefix + relativePath
    }

    public init(taskID: Int, relativePath: String) {
        self.taskID = taskID
        self.relativePath = relativePath
    }
}

/// Resolves VFS note paths into `(taskID, relativePath)` pairs:
/// - `task<N>/<path>` always targets task `N` explicitly (regardless of `activeTaskID`).
/// - Shared root files (`memory.md`, `preferences.md`) always target scope `0`.
/// - Any other unprefixed path targets `activeTaskID ?? 0`.
public enum TaskVFSScopeResolver {
    public static let sharedFilenames: Set<String> = ["memory.md", "preferences.md"]

    public static func resolve(path rawPath: String, activeTaskID: Int?) -> VFSScopeTarget {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("/") {
            path.removeFirst()
        }

        if path.lowercased().hasPrefix("task"),
           let slash = path.firstIndex(of: "/") {
            let numStart = path.index(path.startIndex, offsetBy: 4)
            let numStr = path[numStart..<slash]
            if let explicitTaskID = Int(numStr), explicitTaskID >= 0 {
                let rel = String(path[path.index(after: slash)...])
                if !rel.isEmpty {
                    return VFSScopeTarget(taskID: explicitTaskID, relativePath: rel)
                }
            }
        }

        if sharedFilenames.contains(path.lowercased()) {
            return VFSScopeTarget(taskID: 0, relativePath: path.lowercased())
        }

        return VFSScopeTarget(taskID: activeTaskID ?? 0, relativePath: path)
    }
}

// MARK: - 2. TaskResumeContextBuilder

/// Builds a compact, bounded resume preamble from a paused/queued task's prior history
/// entries, task-scoped note files, and last completion/pause summary.
public enum TaskResumeContextBuilder {
    public static let defaultMaxCharacters: Int = 4_000
    public static let defaultMaxHistoryEntries: Int = 12

    public static func build(
        for task: SessionTaskRecord,
        history: [HistoryEntryRecord],
        notes: [NoteFileRecord],
        maxCharacters: Int = defaultMaxCharacters,
        maxHistoryEntries: Int = defaultMaxHistoryEntries
    ) -> String? {
        build(
            taskID: task.id,
            completionSummary: task.completionSummary,
            history: history,
            notes: notes,
            maxCharacters: maxCharacters,
            maxHistoryEntries: maxHistoryEntries
        )
    }

    public static func build(
        taskID: Int,
        completionSummary: String?,
        history: [HistoryEntryRecord],
        notes: [NoteFileRecord],
        maxCharacters: Int = defaultMaxCharacters,
        maxHistoryEntries: Int = defaultMaxHistoryEntries
    ) -> String? {
        let cap = max(0, maxCharacters)
        guard cap > 0 else { return nil }

        func clip(_ text: String, _ limit: Int) -> String {
            let flat = text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
        }

        var lines: [String] = []
        if let summary = completionSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            lines.append("Last status: \(clip(summary, 240))")
        }

        let sortedHistory = history.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
        let historyLimit = max(0, maxHistoryEntries)
        let recentHistory = historyLimit == 0
            ? []
            : Array(sortedHistory.suffix(historyLimit))

        if !recentHistory.isEmpty {
            lines.append("Prior conversation (oldest first):")
            for entry in recentHistory {
                lines.append("- [\(entry.role)] \(clip(entry.text, 280))")
            }
        }

        let sortedNotes = notes.sorted { $0.path < $1.path }
        if !sortedNotes.isEmpty {
            lines.append("Task notes (task\(taskID)/):")
            for note in sortedNotes {
                lines.append("### \(note.path)\n\(String(note.content.prefix(600)))")
            }
        }

        guard !lines.isEmpty else { return nil }

        var preamble = "RESUMING paused task #\(taskID). Context from the previous run:\n"
            + lines.joined(separator: "\n")

        if preamble.count > cap {
            let suffix = "\n…(truncated)"
            if cap >= suffix.count {
                preamble = String(preamble.prefix(cap - suffix.count)) + suffix
            } else {
                preamble = String(preamble.prefix(cap))
            }
        }
        return preamble
    }
}

// MARK: - 3. TaskPriorityClassifier

public enum TaskInputSource: String, Codable, Hashable, Sendable {
    case text
    case voice
    case runNext
}

/// Assigns queue priority for incoming user tasks:
/// - `20`: explicit user "Run Next" promotion
/// - `10`: voice-initiated requests or requests containing urgent cues
/// - `0`: normal background text requests
public enum TaskPriorityClassifier {
    public static let normalPriority: Int = 0
    public static let urgentOrVoicePriority: Int = 10
    public static let runNextPromotionPriority: Int = 20

    private static let asciiUrgentPattern = #"\b(?:urgent|immediately|right\s+now|asap|now)\b"#
    private static let cjkUrgentKeywords: [String] = ["马上", "立刻", "立即", "紧急", "火速"]

    public static func classify(
        request: String,
        source: TaskInputSource = .text,
        promoteRunNext: Bool = false
    ) -> Int {
        if promoteRunNext || source == .runNext {
            return runNextPromotionPriority
        }
        if source == .voice || containsUrgentCue(request) {
            return urgentOrVoicePriority
        }
        return normalPriority
    }

    public static func containsUrgentCue(_ request: String) -> Bool {
        if cjkUrgentKeywords.contains(where: { request.contains($0) }) {
            return true
        }
        return request.range(
            of: asciiUrgentPattern,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }
}

// MARK: - 4. GuardianApprovalGate

/// Single-flight approval gate enforcing that at most ONE approval request can be pending
/// at any instant. Any concurrent second request fails closed (`false`) immediately without
/// ever leaking or overwriting the active continuation.
public final class GuardianApprovalGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingToken: UUID?
    private var pendingContinuation: CheckedContinuation<Bool, Never>?
    private var pendingAssessment: GuardianAssessment?

    public init() {}

    deinit {
        cancelAll()
    }

    public var hasPendingApproval: Bool {
        lock.withLock { pendingContinuation != nil }
    }

    public var currentAssessment: GuardianAssessment? {
        lock.withLock { pendingAssessment }
    }

    /// Awaits user approval for `assessment`.
    /// Returns `false` immediately (fail-closed) if another approval is already pending or the task is cancelled.
    public func requestApproval(
        for assessment: GuardianAssessment,
        onPresented: (@Sendable (GuardianAssessment) -> Void)? = nil
    ) async -> Bool {
        if Task.isCancelled { return false }

        let requestToken = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var denyImmediately = false
                lock.lock()
                if pendingContinuation != nil || Task.isCancelled {
                    denyImmediately = true
                } else {
                    pendingToken = requestToken
                    pendingContinuation = continuation
                    pendingAssessment = assessment
                }
                lock.unlock()

                if denyImmediately {
                    continuation.resume(returning: false)
                } else {
                    onPresented?(assessment)
                }
            }
        } onCancel: {
            self.cancelIfMatching(token: requestToken)
        }
    }

    /// Resolves the currently pending approval request.
    /// - Returns: `true` if a pending request was resolved, `false` if none was pending.
    @discardableResult
    public func resolve(approved: Bool) -> Bool {
        let cont: CheckedContinuation<Bool, Never>? = lock.withLock {
            let current = pendingContinuation
            pendingToken = nil
            pendingContinuation = nil
            pendingAssessment = nil
            return current
        }
        cont?.resume(returning: approved)
        return cont != nil
    }

    /// Fails closed on any pending approval request (e.g. on session stop or user interruption).
    public func cancelAll() {
        _ = resolve(approved: false)
    }

    private func cancelIfMatching(token: UUID) {
        let cont: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard pendingToken == token else { return nil }
            let current = pendingContinuation
            pendingToken = nil
            pendingContinuation = nil
            pendingAssessment = nil
            return current
        }
        cont?.resume(returning: false)
    }
}

// MARK: - 5. VoiceToolQueueState

/// Pure FIFO state machine for realtime voice tool execution.
/// Tracks pending tool calls, active execution (`isAgentActing`), user-takeover suppression
/// (`interruptedUntilNextTurn`), and batch completion (`shouldTriggerResponse`).
public struct VoiceToolQueueState: Sendable {
    public enum EnqueueDecision: Equatable, Sendable {
        case enqueued(shouldStartWorker: Bool)
        case suppressed
    }

    public private(set) var pendingCalls: [ProposedToolCall] = []
    public private(set) var isExecuting: Bool = false
    public private(set) var interruptedUntilNextTurn: Bool = false
    public private(set) var completedOutputsInBatch: Int = 0

    public var isAgentActing: Bool { isExecuting }
    public var pendingCount: Int { pendingCalls.count }

    /// `true` once a non-empty batch has drained cleanly without interruption.
    public var shouldTriggerResponse: Bool {
        !interruptedUntilNextTurn && pendingCalls.isEmpty && !isExecuting && completedOutputsInBatch > 0
    }

    public init() {}

    @discardableResult
    public mutating func enqueue(_ call: ProposedToolCall) -> EnqueueDecision {
        if interruptedUntilNextTurn {
            return .suppressed
        }
        let shouldStartWorker = !isExecuting && pendingCalls.isEmpty
        pendingCalls.append(call)
        return .enqueued(shouldStartWorker: shouldStartWorker)
    }

    public mutating func dequeueNext() -> ProposedToolCall? {
        guard !interruptedUntilNextTurn, !isExecuting, !pendingCalls.isEmpty else {
            return nil
        }
        isExecuting = true
        return pendingCalls.removeFirst()
    }

    public mutating func completeCurrent(didSendOutput: Bool) {
        isExecuting = false
        if didSendOutput && !interruptedUntilNextTurn {
            completedOutputsInBatch += 1
        }
    }

    /// Consumes the batch completion signal so a single response is requested per drained batch.
    @discardableResult
    public mutating func consumeResponseTrigger() -> Bool {
        guard shouldTriggerResponse else { return false }
        completedOutputsInBatch = 0
        return true
    }

    /// User interrupted / took control: drains pending calls in FIFO order, clears execution
    /// and batch counters, and suppresses further tool calls until `beginNextUserTurn()`.
    @discardableResult
    public mutating func interrupt() -> [ProposedToolCall] {
        interruptedUntilNextTurn = true
        isExecuting = false
        completedOutputsInBatch = 0
        let drained = pendingCalls
        pendingCalls.removeAll()
        return drained
    }

    /// Re-arms the queue when the user starts a new speech/text turn.
    public mutating func beginNextUserTurn() {
        interruptedUntilNextTurn = false
    }

    public mutating func reset() {
        pendingCalls.removeAll()
        isExecuting = false
        interruptedUntilNextTurn = false
        completedOutputsInBatch = 0
    }
}

// MARK: - 6. ActionStallDetector

/// Lightweight post-action visual/AX change detector inspired by OSWorld & Anthropic Computer Use.
/// Tracks consecutive mutating actions against screen + Accessibility fingerprints and emits a
/// corrective hint whenever an action leaves the UI visibly unchanged, preventing blind retry loops.
public struct ActionStallDetector: Sendable {
    public struct StateFingerprint: Equatable, Sendable {
        public let appBundleOrName: String
        public let windowTitle: String
        public let focusedElement: String
        public let jpegSampleHash: Int

        public init(
            appBundleOrName: String,
            windowTitle: String,
            focusedElement: String,
            jpegData: Data
        ) {
            self.appBundleOrName = appBundleOrName
            self.windowTitle = windowTitle
            self.focusedElement = focusedElement
            self.jpegSampleHash = Self.sampleHash(jpegData)
        }

        private static func sampleHash(_ data: Data) -> Int {
            var hasher = Hasher()
            hasher.combine(data.count / 128) // coarse bucket tolerates minor JPEG jitter
            let count = data.count
            if count > 0 {
                let stride = max(1, count / 64)
                var idx = 0
                while idx < count {
                    hasher.combine(data[idx])
                    idx += stride
                }
            }
            return hasher.finalize()
        }
    }

    private var previousFingerprint: StateFingerprint?
    private var previousMutatingSummary: String?
    private var consecutiveUnchangedCount: Int = 0

    public init() {}

    public mutating func reset() {
        previousFingerprint = nil
        previousMutatingSummary = nil
        consecutiveUnchangedCount = 0
    }

    /// Records the pre-action visual/AX state and the executed mutating action summary.
    public mutating func recordAction(summary: String, preState: StateFingerprint) {
        previousMutatingSummary = summary
        previousFingerprint = preState
    }

    /// Compares the newly captured step state against the pre-action state and returns a corrective
    /// observation string if the UI did not visibly change (or repeats unchanged).
    public mutating func evaluateNewObservation(_ current: StateFingerprint) -> String? {
        guard let prev = previousFingerprint, let lastAction = previousMutatingSummary else {
            return nil
        }
        defer {
            previousFingerprint = nil
            previousMutatingSummary = nil
        }

        let axUnchanged = prev.appBundleOrName == current.appBundleOrName
            && prev.windowTitle == current.windowTitle
            && prev.focusedElement == current.focusedElement
        let frameUnchanged = prev.jpegSampleHash == current.jpegSampleHash

        if axUnchanged && frameUnchanged {
            consecutiveUnchangedCount += 1
            if consecutiveUnchangedCount >= 2 {
                return "Stall warning: The screen and focused control did not change for \(consecutiveUnchangedCount) consecutive steps (last: \(lastAction)). Stop repeating this approach — use a different element_id, keyboard shortcut, scroll, or `focus_app`."
            }
            return "Observation: The UI did not visibly change after `\(lastAction)`. Do not blindly repeat the same coordinates — verify the target `element_id`, try a keyboard shortcut, or inspect the area."
        } else {
            consecutiveUnchangedCount = 0
            return nil
        }
    }
}
