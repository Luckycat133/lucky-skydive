import Foundation
import Observation
import SkydiveSupport
import SkydiveTransceiver

public enum SessionLogChannel: String, Codable, CaseIterable, Sendable {
    case user
    case assistant
    case thinking
    case command
    case safety
    case system
    case error
}

public struct SessionLogEntry: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let channel: SessionLogChannel
    public let title: String
    public let detail: String
    public let timing: CommandTimingSample?
    /// Optional captured-frame JPEG shown as an inline Inspector thumbnail.
    /// Old thumbnails are dropped by `WebSocketLogModel` to bound memory.
    public internal(set) var thumbnailJPEG: Data?
    /// Optional verbatim wire payload (e.g. WebSocket JSON frame) shown in Raw mode.
    public let rawPayload: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        channel: SessionLogChannel,
        title: String,
        detail: String = "",
        timing: CommandTimingSample? = nil,
        thumbnailJPEG: Data? = nil,
        rawPayload: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.channel = channel
        self.title = title
        self.detail = detail
        self.timing = timing
        self.thumbnailJPEG = thumbnailJPEG
        self.rawPayload = rawPayload
    }

    private static let rawTimestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        return formatter
    }()

    private static let sensitivePatterns: [NSRegularExpression] = [
        #"Bearer\s+[A-Za-z0-9._~+/=-]+"#,
        #"(api[_-]?key|x-api-key|authorization|token|password|secret)\s*[:=]\s*['\"]?[^\s,'\"&;]+['\"]?"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public static func scrubSensitiveText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var scrubbed = SecretRedactor.redact(text)
        for regex in sensitivePatterns {
            let range = NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed)
            scrubbed = regex.stringByReplacingMatches(in: scrubbed, range: range, withTemplate: "[REDACTED]")
        }
        return scrubbed
    }

    /// Compact single-line JSON rendering used by the Inspector's Raw mode when no
    /// wire payload was captured. Thumbnail bytes are summarised, never inlined.
    public var rawRepresentation: String {
        if let rawPayload, !rawPayload.isEmpty { return Self.scrubSensitiveText(rawPayload) }
        var object: [String: Any] = [
            "id": id.uuidString,
            "timestamp": Self.rawTimestampFormatter.string(from: timestamp),
            "channel": channel.rawValue,
            "title": Self.scrubSensitiveText(title)
        ]
        if !detail.isEmpty { object["detail"] = Self.scrubSensitiveText(detail) }
        if let timing {
            object["timing"] = [
                "id": timing.id,
                "command": timing.commandSummary,
                "captureToReadyMs": timing.captureToReadyMs,
                "readyToStartMs": timing.readyToStartMs,
                "executionMs": timing.executionMs,
                "totalMs": timing.totalMs
            ]
        }
        if let thumbnailJPEG { object["thumbnailBytes"] = thumbnailJPEG.count }
        guard
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
            let text = String(data: data, encoding: .utf8)
        else { return title }
        return text
    }
}

/// Inspector-facing alias matching `Skydive.WebSocketLogEntry`.
public typealias WebSocketLogEntry = SessionLogEntry

/// One user → assistant exchange as it entered the model context window.
public struct ContextWindowTurnRecord: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public var turnIndex: Int
    public var timestamp: Date
    public var completedAt: Date?
    public var userPrompt: String
    public var assistantReply: String
    public var thumbnailJPEG: Data?
    public var inputTokens: Int
    public var outputTokens: Int
    public var toolSummaries: [String]
    /// `true` when the record was synthesised from the log stream rather than
    /// reported explicitly through `recordContextTurn(...)`.
    public var isDerivedFromLog: Bool

    public init(
        id: UUID = UUID(),
        turnIndex: Int,
        timestamp: Date = Date(),
        completedAt: Date? = nil,
        userPrompt: String,
        assistantReply: String = "",
        thumbnailJPEG: Data? = nil,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        toolSummaries: [String] = [],
        isDerivedFromLog: Bool = false
    ) {
        self.id = id
        self.turnIndex = turnIndex
        self.timestamp = timestamp
        self.completedAt = completedAt
        self.userPrompt = userPrompt
        self.assistantReply = assistantReply
        self.thumbnailJPEG = thumbnailJPEG
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.toolSummaries = toolSummaries
        self.isDerivedFromLog = isDerivedFromLog
    }

    public var latencyMs: Double? {
        completedAt.map { max(0, $0.timeIntervalSince(timestamp) * 1000) }
    }

    public var totalTokens: Int { inputTokens + outputTokens }
}

@MainActor
@Observable
public final class WebSocketLogModel {
    public static let maxEntries = 1000
    public static let maxContextTurns = 200
    public static let maxRetainedThumbnails = 120
    public static let maxToolSummariesPerTurn = 60
    /// User→assistant gaps longer than this are not treated as turn latency samples.
    private static let maxTurnLatencySampleSeconds: TimeInterval = 600

    // Session identity
    public private(set) var sessionID: String
    public private(set) var sessionStartedAt: Date

    public var shortSessionID: String {
        String(sessionID.prefix(8)).uppercased()
    }

    // Logged data
    public private(set) var entries: [SessionLogEntry] = []
    public private(set) var contextTurns: [ContextWindowTurnRecord] = []

    // Filters
    public var showReasoning: Bool = true
    public var showCommands: Bool = true
    public var showSafety: Bool = true
    public var showTimings: Bool = true
    public var rawMode: Bool = false

    /// Synthesises Context Window turns from `.user` / `.assistant` / `.command` log entries.
    public var autoDeriveContextTurns: Bool = true

    // Connection health (defaults to relaxed `.visionTurn` thresholds for HTTP vision/reasoning models;
    // switched to `.realtimeVoice` automatically during native WebSocket Realtime sessions).
    public private(set) var connectionDetector = SlowConnectionDetector(thresholds: .visionTurn)
    public private(set) var isConnectionSlow: Bool = false
    public private(set) var slowConnectionReason: String?

    public var connectionEvaluation: SlowConnectionDetector.Evaluation {
        connectionDetector.evaluation
    }

    public var connectionStatus: SlowConnectionDetector.Status {
        connectionDetector.evaluation.status
    }

    @ObservationIgnored private var pendingTurnStartedAt: Date?

    public init(sessionID: String = UUID().uuidString, sessionStartedAt: Date = Date()) {
        self.sessionID = sessionID
        self.sessionStartedAt = sessionStartedAt
    }

    // MARK: Filtering

    public var filteredEntries: [SessionLogEntry] {
        entries.filter(passesChannelFilter)
    }

    /// Channel-filtered entries whose title/detail/raw payload contain `query` (case-insensitive).
    public func filteredEntries(matching query: String) -> [SessionLogEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return filteredEntries }
        return entries.filter { entry in
            guard passesChannelFilter(entry) else { return false }
            return entry.title.localizedCaseInsensitiveContains(needle)
                || entry.detail.localizedCaseInsensitiveContains(needle)
                || entry.channel.rawValue.localizedCaseInsensitiveContains(needle)
                || (entry.rawPayload?.localizedCaseInsensitiveContains(needle) ?? false)
                || (entry.timing?.commandSummary.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    public func contextTurns(matching query: String) -> [ContextWindowTurnRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return contextTurns }
        return contextTurns.filter { turn in
            turn.userPrompt.localizedCaseInsensitiveContains(needle)
                || turn.assistantReply.localizedCaseInsensitiveContains(needle)
                || turn.toolSummaries.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    private func passesChannelFilter(_ entry: SessionLogEntry) -> Bool {
        switch entry.channel {
        case .thinking: return showReasoning
        case .command: return showCommands
        case .safety: return showSafety
        default: return true
        }
    }

    /// All AVAS command timing samples currently held in the log.
    public var timingSamples: [CommandTimingSample] {
        entries.compactMap(\.timing)
    }

    // MARK: Recording

    public static func scrubSensitiveText(_ text: String) -> String {
        SessionLogEntry.scrubSensitiveText(text)
    }

    public func append(
        channel: SessionLogChannel,
        title: String,
        detail: String = "",
        timing: CommandTimingSample? = nil,
        thumbnailJPEG: Data? = nil,
        rawPayload: String? = nil
    ) {
        let entry = SessionLogEntry(
            channel: channel,
            title: Self.scrubSensitiveText(title),
            detail: Self.scrubSensitiveText(detail),
            timing: timing,
            thumbnailJPEG: thumbnailJPEG,
            rawPayload: rawPayload.map(Self.scrubSensitiveText)
        )
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        if thumbnailJPEG != nil {
            pruneEntryThumbnails()
        }

        updateConnectionHealth(for: entry)
        if autoDeriveContextTurns {
            deriveContextTurn(from: entry)
        }
    }

    /// Records (or completes) a Context Window turn explicitly. When the most recent turn was
    /// auto-derived from the log for the same prompt, it is enriched in place instead of duplicated.
    @discardableResult
    public func recordContextTurn(
        userPrompt: String,
        assistantReply: String,
        thumbnailJPEG: Data? = nil,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        toolSummaries: [String] = [],
        timestamp: Date? = nil,
        completedAt: Date = Date()
    ) -> ContextWindowTurnRecord {
        if let index = contextTurns.indices.last,
           contextTurns[index].isDerivedFromLog,
           userPrompt.isEmpty || contextTurns[index].userPrompt == userPrompt {
            var turn = contextTurns[index]
            if !userPrompt.isEmpty { turn.userPrompt = userPrompt }
            if !assistantReply.isEmpty { turn.assistantReply = assistantReply }
            if let thumbnailJPEG { turn.thumbnailJPEG = thumbnailJPEG }
            turn.inputTokens = inputTokens
            turn.outputTokens = outputTokens
            for summary in toolSummaries where !turn.toolSummaries.contains(summary) {
                turn.toolSummaries.append(summary)
            }
            if let timestamp { turn.timestamp = timestamp }
            turn.completedAt = completedAt
            turn.isDerivedFromLog = false
            contextTurns[index] = turn
            return turn
        }

        let turn = ContextWindowTurnRecord(
            turnIndex: nextTurnIndex,
            timestamp: timestamp ?? completedAt,
            completedAt: completedAt,
            userPrompt: userPrompt,
            assistantReply: assistantReply,
            thumbnailJPEG: thumbnailJPEG,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            toolSummaries: toolSummaries,
            isDerivedFromLog: false
        )
        appendContextTurn(turn)
        return turn
    }

    /// Feeds an external latency observation (e.g. WebSocket ping RTT) into the detector.
    public func recordConnectionLatency(_ latencyMs: Double, kind: SlowConnectionDetector.SampleKind, at date: Date = Date()) {
        connectionDetector.record(kind, latencyMs: latencyMs, at: date)
        publishConnectionState()
    }

    /// Reports a transport failure to the detector without adding a log entry.
    public func recordConnectionFailure(_ description: String, at date: Date = Date()) {
        connectionDetector.recordFailure(description, at: date)
        publishConnectionState()
    }

    /// Configures `SlowConnectionDetector` thresholds to match the active transport & model class:
    /// tight (`3s/6s`) for low-latency native Realtime WebSocket voice, relaxed (`18s/35s`) for
    /// cloud HTTP vision/reasoning models, or extended (`50s/95s`) for on-device local MLX/Ollama models.
    /// Deliberately resets previous-transport samples so stale latency never lingers across mode switches.
    public func configureConnectionThresholds(isRealtime: Bool, isLocalOnDeviceModel: Bool = false) {
        let target: SlowConnectionDetector.Thresholds
        if isRealtime {
            target = .realtimeVoice
        } else if isLocalOnDeviceModel {
            target = .localModel
        } else {
            target = .visionTurn
        }
        if connectionDetector.thresholds != target {
            connectionDetector.thresholds = target
            connectionDetector.reset()
            publishConnectionState()
        }
    }

    /// Resets connection-health metrics when switching providers/models so stale errors
    /// or latency samples from a previous provider never linger on the new one.
    public func resetConnectionHealth() {
        pendingTurnStartedAt = nil
        connectionDetector.reset()
        publishConnectionState()
    }

    public func clear() {
        entries.removeAll()
        contextTurns.removeAll()
        pendingTurnStartedAt = nil
        connectionDetector.reset()
        publishConnectionState()
    }

    /// Clears all state and rotates to a fresh session identifier.
    public func startNewSession() {
        clear()
        sessionID = UUID().uuidString
        sessionStartedAt = Date()
    }

    // MARK: Private

    private var nextTurnIndex: Int {
        (contextTurns.last?.turnIndex ?? 0) + 1
    }

    private func appendContextTurn(_ turn: ContextWindowTurnRecord) {
        contextTurns.append(turn)
        if contextTurns.count > Self.maxContextTurns {
            contextTurns.removeFirst(contextTurns.count - Self.maxContextTurns)
        }
        let withThumbnails = contextTurns.indices.filter { contextTurns[$0].thumbnailJPEG != nil }
        if withThumbnails.count > Self.maxRetainedThumbnails {
            for index in withThumbnails.prefix(withThumbnails.count - Self.maxRetainedThumbnails) {
                contextTurns[index].thumbnailJPEG = nil
            }
        }
    }

    private func pruneEntryThumbnails() {
        let withThumbnails = entries.indices.filter { entries[$0].thumbnailJPEG != nil }
        guard withThumbnails.count > Self.maxRetainedThumbnails else { return }
        for index in withThumbnails.prefix(withThumbnails.count - Self.maxRetainedThumbnails) {
            entries[index].thumbnailJPEG = nil
        }
    }

    private func updateConnectionHealth(for entry: SessionLogEntry) {
        var changed = false
        if let timing = entry.timing {
            connectionDetector.record(timing: timing)
            changed = true
        }
        switch entry.channel {
        case .user:
            pendingTurnStartedAt = entry.timestamp
        case .assistant:
            if let started = pendingTurnStartedAt {
                let elapsed = entry.timestamp.timeIntervalSince(started)
                if elapsed >= 0, elapsed <= Self.maxTurnLatencySampleSeconds {
                    connectionDetector.record(.turnLatency, latencyMs: elapsed * 1000, at: entry.timestamp)
                    changed = true
                }
                pendingTurnStartedAt = nil
            }
        case .error:
            let text = entry.title + " " + entry.detail
            if SlowConnectionDetector.isNetworkFailure(text) {
                connectionDetector.recordFailure(entry.detail.isEmpty ? entry.title : entry.detail, at: entry.timestamp)
                changed = true
            }
        default:
            break
        }
        if changed {
            publishConnectionState()
        }
    }

    private func publishConnectionState() {
        let slow = connectionDetector.isSlow
        let reason = connectionDetector.evaluation.reason
        if isConnectionSlow != slow { isConnectionSlow = slow }
        if slowConnectionReason != reason { slowConnectionReason = reason }
    }

    private func deriveContextTurn(from entry: SessionLogEntry) {
        switch entry.channel {
        case .user:
            appendContextTurn(ContextWindowTurnRecord(
                turnIndex: nextTurnIndex,
                timestamp: entry.timestamp,
                userPrompt: entry.title,
                thumbnailJPEG: entry.thumbnailJPEG,
                isDerivedFromLog: true
            ))
        case .assistant:
            if let index = contextTurns.indices.last, contextTurns[index].completedAt == nil || contextTurns[index].isDerivedFromLog {
                var turn = contextTurns[index]
                turn.assistantReply = turn.assistantReply.isEmpty ? entry.title : turn.assistantReply + "\n" + entry.title
                if turn.completedAt == nil { turn.completedAt = entry.timestamp }
                if turn.thumbnailJPEG == nil { turn.thumbnailJPEG = entry.thumbnailJPEG }
                contextTurns[index] = turn
            } else {
                // Assistant-initiated output (e.g. realtime voice) without a preceding prompt.
                appendContextTurn(ContextWindowTurnRecord(
                    turnIndex: nextTurnIndex,
                    timestamp: entry.timestamp,
                    completedAt: entry.timestamp,
                    userPrompt: "",
                    assistantReply: entry.title,
                    thumbnailJPEG: entry.thumbnailJPEG,
                    isDerivedFromLog: true
                ))
            }
        case .command:
            guard let index = contextTurns.indices.last,
                  contextTurns[index].toolSummaries.count < Self.maxToolSummariesPerTurn
            else { return }
            var summary = entry.title
            if let timing = entry.timing {
                summary += " · \(LatencyMath.format(timing.totalMs))"
            }
            contextTurns[index].toolSummaries.append(summary)
            if contextTurns[index].thumbnailJPEG == nil, let thumb = entry.thumbnailJPEG {
                contextTurns[index].thumbnailJPEG = thumb
            }
        default:
            if let thumb = entry.thumbnailJPEG,
               let index = contextTurns.indices.last,
               contextTurns[index].thumbnailJPEG == nil {
                contextTurns[index].thumbnailJPEG = thumb
            }
        }
    }
}
