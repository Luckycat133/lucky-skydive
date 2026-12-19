import Foundation
import SkydiveSupport

/// Clean-room recreation of Skydive's `AppEventQueues.Action` (`steering`) & `queueReminder`
/// coalescing mailbox. Thread-safe across concurrent voice ASR, text composer, and vision-turn
/// loops so mid-inference steering interjections are never lost on slower local or BYOK models.
public final class SteeringMailbox: @unchecked Sendable {
    public enum Source: String, Sendable, Equatable {
        case text
        case voice
    }

    public struct Entry: Sendable, Equatable {
        public let text: String
        public let source: Source
        public let attachments: [ComposerAttachment]
        public let receivedAt: Date

        public init(
            text: String,
            source: Source,
            attachments: [ComposerAttachment] = [],
            receivedAt: Date = Date()
        ) {
            self.text = text
            self.source = source
            self.attachments = attachments
            self.receivedAt = receivedAt
        }
    }

    public struct DrainedBatch: Sendable, Equatable {
        public let promptBlock: String
        public let attachments: [ComposerAttachment]
        public let count: Int
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    public init() {}

    public var pendingCount: Int {
        lock.withLock { entries.count }
    }

    public var isEmpty: Bool {
        lock.withLock { entries.isEmpty }
    }

    /// Enqueues a mid-run user steering message, skipping empty strings and deduplicating
    /// identical back-to-back utterances (e.g. duplicate ASR partial/final commits).
    @discardableResult
    public func enqueue(
        _ rawText: String,
        source: Source,
        attachments: [ComposerAttachment] = [],
        now: Date = Date()
    ) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return false }

        return lock.withLock {
            if let last = entries.last,
               last.source == source,
               !trimmed.isEmpty,
               last.text.caseInsensitiveCompare(trimmed) == .orderedSame,
               attachments.isEmpty {
                return false
            }
            entries.append(Entry(text: trimmed, source: source, attachments: attachments, receivedAt: now))
            return true
        }
    }

    /// Returns a compact `queueReminder` status line while steering entries are waiting for the
    /// current slow local/cloud inference turn to finish.
    public func queueReminderText() -> String? {
        lock.withLock {
            guard !entries.isEmpty else { return nil }
            if entries.count == 1, let only = entries.first {
                return "Queued steering update — applying next: \(String(only.text.prefix(48)))"
            }
            return "\(entries.count) steering updates queued — applying on next turn"
        }
    }

    /// Drains all queued steering entries atomically into a single formatted `[User steering]`
    /// checkpoint block and flattened attachment array.
    public func drainCoalesced() -> DrainedBatch? {
        let snapshot: [Entry] = lock.withLock {
            guard !entries.isEmpty else { return [] }
            let drained = entries
            entries.removeAll()
            return drained
        }
        guard !snapshot.isEmpty else { return nil }

        var lines: [String] = []
        var allAttachments: [ComposerAttachment] = []
        for entry in snapshot {
            if !entry.text.isEmpty {
                let tag = entry.source == .voice ? "[User steering · voice]" : "[User steering · text]"
                lines.append("\(tag) \(entry.text)")
            }
            if !entry.attachments.isEmpty {
                allAttachments.append(contentsOf: entry.attachments)
            }
        }
        let header = "Live user follow-up while running (adapt your next action immediately):"
        let block = lines.isEmpty ? header : "\(header)\n" + lines.joined(separator: "\n")
        return DrainedBatch(promptBlock: block, attachments: allAttachments, count: snapshot.count)
    }

    public func clear() {
        lock.withLock { entries.removeAll() }
    }
}

/// Recovery metadata for official Skydive `ComposerIssue.Action` (`retry` / `switchModelAndRetry`).
public struct ComposerIssueRecovery: Equatable, Sendable {
    public let failedPrompt: String
    public let fallbackProfileID: UUID?
    public let fallbackProfileName: String?

    public init(failedPrompt: String, fallbackProfileID: UUID?, fallbackProfileName: String?) {
        self.failedPrompt = failedPrompt
        self.fallbackProfileID = fallbackProfileID
        self.fallbackProfileName = fallbackProfileName
    }

    /// Selects the best alternate profile when a turn fails: prefers a local loopback endpoint
    /// (MLX/Ollama/LM Studio) when a cloud endpoint hits quota/429 limits, never returning `currentID`.
    public static func selectFallbackProfile(
        currentID: UUID,
        profiles: [EngineProfile],
        preferLocalOnQuotaError: Bool
    ) -> EngineProfile? {
        let candidates = profiles.filter { $0.id != currentID }
        guard !candidates.isEmpty else { return nil }
        if preferLocalOnQuotaError {
            if let local = candidates.first(where: { VisionTurnClient.isLocalLoopbackEndpoint($0.baseURL) }) {
                return local
            }
            if let nonOpenRouter = candidates.first(where: { !$0.baseURL.lowercased().contains("openrouter.ai") }) {
                return nonOpenRouter
            }
        }
        return candidates.first
    }
}
