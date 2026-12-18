import AppKit
import Foundation
import SkydiveSupport
import SkydiveTransceiver
import UniformTypeIdentifiers

// MARK: - Latency math

/// Small statistics helpers shared by the Inspector and the diagnostics exporter.
public enum LatencyMath {
    /// Linear-interpolated percentile (`p` in 0...100). Returns 0 for an empty input.
    public static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        if sorted.count == 1 { return sorted[0] }
        let clamped = min(100, max(0, p))
        let rank = clamped / 100 * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = Int(rank.rounded(.up))
        if lower == upper { return sorted[lower] }
        let weight = rank - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * weight
    }

    public static func median(_ values: [Double]) -> Double {
        percentile(values, 50)
    }

    public static func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Formats milliseconds as `640 ms` / `2.4 s`.
    public static func format(_ ms: Double) -> String {
        if ms >= 1000 {
            return String(format: "%.1f s", ms / 1000)
        }
        return String(format: "%.0f ms", ms)
    }
}

public struct LatencyStageStats: Codable, Hashable, Sendable {
    public let count: Int
    public let averageMs: Double
    public let p50Ms: Double
    public let p95Ms: Double
    public let minMs: Double
    public let maxMs: Double

    public init(values: [Double]) {
        count = values.count
        averageMs = LatencyMath.average(values)
        p50Ms = LatencyMath.percentile(values, 50)
        p95Ms = LatencyMath.percentile(values, 95)
        minMs = values.min() ?? 0
        maxMs = values.max() ?? 0
    }
}

/// Aggregated AVAS command timing statistics (Capture→Ready, Ready→Start, Execution, Total).
public struct AVASLatencyStats: Codable, Hashable, Sendable {
    public let sampleCount: Int
    public let captureToReady: LatencyStageStats
    public let readyToStart: LatencyStageStats
    public let execution: LatencyStageStats
    public let total: LatencyStageStats

    public init(samples: [CommandTimingSample]) {
        sampleCount = samples.count
        captureToReady = LatencyStageStats(values: samples.map(\.captureToReadyMs))
        readyToStart = LatencyStageStats(values: samples.map(\.readyToStartMs))
        execution = LatencyStageStats(values: samples.map(\.executionMs))
        total = LatencyStageStats(values: samples.map(\.totalMs))
    }
}

// MARK: - Slow connection detection

/// Tracks recent turn / command round-trip latencies and network failures, flagging
/// degraded or slow connectivity with a human-readable cause.
public struct SlowConnectionDetector: Hashable, Sendable {
    public enum Status: String, Codable, Hashable, Sendable {
        case unknown
        case healthy
        case degraded
        case slow

        public var label: String {
            switch self {
            case .unknown: return "Measuring"
            case .healthy: return "Healthy"
            case .degraded: return "Degraded"
            case .slow: return "Slow"
            }
        }

        fileprivate var severity: Int {
            switch self {
            case .unknown: return 0
            case .healthy: return 1
            case .degraded: return 2
            case .slow: return 3
            }
        }
    }

    public enum SampleKind: String, Codable, Hashable, Sendable {
        /// Model response latency for a command (AVAS Capture→Ready).
        case modelRoundTrip
        /// Wall-clock time from a user prompt to the first assistant reply.
        case turnLatency
        /// Transport-level round-trip time (e.g. WebSocket ping).
        case networkRTT

        var displayName: String {
            switch self {
            case .modelRoundTrip: return "Model round-trip"
            case .turnLatency: return "Turn latency"
            case .networkRTT: return "Network RTT"
            }
        }
    }

    public struct Sample: Codable, Hashable, Sendable {
        public let kind: SampleKind
        public let latencyMs: Double
        public let observedAt: Date
    }

    public struct Thresholds: Codable, Hashable, Sendable {
        public var modelDegradedMs: Double = 2_500
        public var modelSlowMs: Double = 5_000
        public var turnDegradedMs: Double = 8_000
        public var turnSlowMs: Double = 15_000
        public var rttDegradedMs: Double = 250
        public var rttSlowMs: Double = 600
        /// A latest sample this many times above the prior median counts as a spike.
        public var spikeFactor: Double = 3
        public var failureSlowCount: Int = 2
        public var failureWindowSeconds: TimeInterval = 120

        public init() {}

        func limits(for kind: SampleKind) -> (degraded: Double, slow: Double) {
            switch kind {
            case .modelRoundTrip: return (modelDegradedMs, modelSlowMs)
            case .turnLatency: return (turnDegradedMs, turnSlowMs)
            case .networkRTT: return (rttDegradedMs, rttSlowMs)
            }
        }
    }

    public struct Evaluation: Codable, Hashable, Sendable {
        public var status: Status
        public var reason: String?
        public var medianModelRoundTripMs: Double?
        public var medianTurnLatencyMs: Double?
        public var medianNetworkRTTMs: Double?
        public var recentNetworkFailures: Int
        public var sampleCount: Int

        public static let unknown = Evaluation(
            status: .unknown,
            reason: nil,
            medianModelRoundTripMs: nil,
            medianTurnLatencyMs: nil,
            medianNetworkRTTMs: nil,
            recentNetworkFailures: 0,
            sampleCount: 0
        )
    }

    /// Number of most-recent samples per kind considered for evaluation.
    public var windowSize: Int = 12
    public var thresholds = Thresholds()
    public private(set) var samples: [Sample] = []
    public private(set) var failures: [Date] = []
    public private(set) var lastFailureDescription: String?
    public private(set) var evaluation: Evaluation = .unknown

    public init(windowSize: Int = 12, thresholds: Thresholds = Thresholds()) {
        self.windowSize = max(2, windowSize)
        self.thresholds = thresholds
    }

    public var isSlow: Bool {
        evaluation.status == .slow || evaluation.status == .degraded
    }

    public mutating func record(_ kind: SampleKind, latencyMs: Double, at date: Date = Date()) {
        guard latencyMs.isFinite, latencyMs >= 0 else { return }
        samples.append(Sample(kind: kind, latencyMs: latencyMs, observedAt: date))
        // Keep a bounded history across all kinds.
        let cap = windowSize * 3 * 2
        if samples.count > cap {
            samples.removeFirst(samples.count - cap)
        }
        reevaluate(now: date)
    }

    public mutating func record(timing: CommandTimingSample) {
        record(.modelRoundTrip, latencyMs: timing.captureToReadyMs, at: timing.observedAt)
    }

    public mutating func recordFailure(_ description: String, at date: Date = Date()) {
        failures.append(date)
        lastFailureDescription = description
        if failures.count > 50 {
            failures.removeFirst(failures.count - 50)
        }
        reevaluate(now: date)
    }

    public mutating func reset() {
        samples.removeAll()
        failures.removeAll()
        lastFailureDescription = nil
        evaluation = .unknown
    }

    /// Heuristic for whether an error message describes a transport/connectivity problem.
    public static func isNetworkFailure(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let markers = [
            "timed out", "timeout", "network", "connection", "offline", "socket",
            "unreachable", "dns", "host", "nsurlerrordomain", "502", "503", "504",
            "429", "rate limit", "cannot connect", "could not connect", "reset by peer"
        ]
        return markers.contains { lowered.contains($0) }
    }

    private func recent(_ kind: SampleKind) -> [Double] {
        Array(samples.filter { $0.kind == kind }.suffix(windowSize).map(\.latencyMs))
    }

    private mutating func reevaluate(now: Date) {
        let recentFailures = failures.filter { now.timeIntervalSince($0) <= thresholds.failureWindowSeconds }.count
        var result = Evaluation(
            status: samples.isEmpty && recentFailures == 0 ? .unknown : .healthy,
            reason: nil,
            medianModelRoundTripMs: nil,
            medianTurnLatencyMs: nil,
            medianNetworkRTTMs: nil,
            recentNetworkFailures: recentFailures,
            sampleCount: samples.count
        )

        func escalate(_ status: Status, _ reason: String) {
            if status.severity > result.status.severity {
                result.status = status
                result.reason = reason
            }
        }

        for kind in [SampleKind.modelRoundTrip, .turnLatency, .networkRTT] {
            let values = recent(kind)
            guard !values.isEmpty else { continue }
            let median = LatencyMath.median(values)
            switch kind {
            case .modelRoundTrip: result.medianModelRoundTripMs = median
            case .turnLatency: result.medianTurnLatencyMs = median
            case .networkRTT: result.medianNetworkRTTMs = median
            }

            let limits = thresholds.limits(for: kind)
            if values.count >= 2 {
                let countText = "last \(values.count) \(kind == .turnLatency ? "turns" : "samples")"
                if median >= limits.slow {
                    escalate(.slow, "\(kind.displayName) median \(LatencyMath.format(median)) over \(countText) exceeds \(LatencyMath.format(limits.slow)) — the provider or network is responding slowly.")
                } else if median >= limits.degraded {
                    escalate(.degraded, "\(kind.displayName) median \(LatencyMath.format(median)) over \(countText) is above \(LatencyMath.format(limits.degraded)) — responses are slower than usual.")
                }
            }

            // Sudden spike on the latest sample relative to the earlier baseline.
            if values.count >= 4, let latest = values.last {
                let baseline = LatencyMath.median(Array(values.dropLast()))
                if baseline > 0, latest >= baseline * thresholds.spikeFactor, latest >= limits.degraded {
                    escalate(.degraded, "Latest \(kind.displayName.lowercased()) spiked to \(LatencyMath.format(latest)) (\(String(format: "%.1f", latest / baseline))× the \(LatencyMath.format(baseline)) baseline) — possible transient congestion.")
                }
            }
        }

        if recentFailures >= thresholds.failureSlowCount {
            let last = lastFailureDescription.map { " Last: \($0)" } ?? ""
            escalate(.slow, "\(recentFailures) network errors in the last \(Int(thresholds.failureWindowSeconds)) s — the connection is unstable.\(last)")
        } else if recentFailures == 1 {
            let last = lastFailureDescription.map { ": \($0)" } ?? ""
            escalate(.degraded, "Recent network error\(last)")
        }

        evaluation = result
    }
}

// MARK: - Secret redaction

/// Scrubs common API key / token shapes from free-form text before it leaves the app.
public enum SecretRedactor {
    public static let placeholder = "[REDACTED]"

    private static let rules: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            (#"(?i)\bbearer\s+[A-Za-z0-9._~+/=\-]{8,}"#, "Bearer \(placeholder)"),
            (#"(?i)((?:x-)?api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|secret|password|authorization)(["']?\s*[:=]\s*["']?)[^\s"'&,}]+"#, "$1$2\(placeholder)"),
            (#"(?i)([?&](?:key|token|api_key|apikey|access_token|sig|signature)=)[^&\s"']+"#, "$1\(placeholder)"),
            (#"\bsk-[A-Za-z0-9_\-]{12,}"#, placeholder),
            (#"\bAIza[0-9A-Za-z_\-]{20,}"#, placeholder),
            (#"\bgh[pousr]_[A-Za-z0-9]{20,}"#, placeholder),
            (#"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#, placeholder),
            (#"\bAKIA[0-9A-Z]{16}\b"#, placeholder),
            (#"data:image/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]{32,}"#, "data:image/[REDACTED_BASE64]")
        ]
        return specs.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        for (regex, template) in rules {
            let range = NSRange(output.startIndex..., in: output)
            output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: template)
        }
        return output
    }

    /// Removes URL user-info and sensitive query values while keeping scheme/host/path readable.
    public static func redactURL(_ raw: String) -> String {
        guard var components = URLComponents(string: raw) else { return redact(raw) }
        if components.user != nil { components.user = placeholder }
        if components.password != nil { components.password = nil }
        if let items = components.queryItems, !items.isEmpty {
            let sensitive = ["key", "token", "api_key", "apikey", "access_token", "secret", "sig", "signature", "auth"]
            components.queryItems = items.map { item in
                sensitive.contains(item.name.lowercased()) ? URLQueryItem(name: item.name, value: placeholder) : item
            }
        }
        return redact(components.string ?? raw)
    }
}

// MARK: - Diagnostics report

public struct RedactedProfileSummary: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let provider: String
    public let providerDisplayName: String
    public let baseURL: String
    public let endpointHost: String?
    public let isLocalEndpoint: Bool
    public let model: String
    public let voiceName: String
    public let reasoningEffort: String
    public let maxStepsPerTurn: Int
    public let customInstructionsCharacterCount: Int
    public let credentials: String

    public init(profile: EngineProfile) {
        id = profile.id.uuidString
        name = SecretRedactor.redact(profile.name)
        provider = profile.provider.rawValue
        providerDisplayName = profile.provider.displayName
        baseURL = SecretRedactor.redactURL(profile.baseURL)
        let host = URLComponents(string: profile.baseURL)?.host
        endpointHost = host
        let localHosts = ["127.0.0.1", "localhost", "::1", "0.0.0.0"]
        isLocalEndpoint = host.map { localHosts.contains($0.lowercased()) || $0.hasSuffix(".local") } ?? false
        model = profile.model
        voiceName = profile.voiceName
        reasoningEffort = profile.reasoningEffort.rawValue
        maxStepsPerTurn = profile.maxStepsPerTurn
        customInstructionsCharacterCount = profile.customInstructions.count
        credentials = "Stored in macOS Keychain — not exported"
    }
}

public struct DiagnosticsTokenUsage: Codable, Hashable, Sendable {
    public let inputTokens: Int
    public let reasoningTokens: Int
    public let outputTokens: Int
    public let totalTokens: Int
    public let turns: Int
    public let completedActions: Int
    public let sentFrames: Int
    public let audioSamples: Int
    public let networkRTTMs: Double
    public let averageFirstTokenMs: Double
    public let averageExecutionMs: Double

    public init(statistics: EngineStatisticsSnapshot) {
        inputTokens = statistics.inputTokens
        reasoningTokens = statistics.reasoningTokens
        outputTokens = statistics.outputTokens
        totalTokens = statistics.inputTokens + statistics.reasoningTokens + statistics.outputTokens
        turns = statistics.turns
        completedActions = statistics.completedActions
        sentFrames = statistics.sentFrames
        audioSamples = statistics.audioSamples
        networkRTTMs = statistics.networkRTTMs
        averageFirstTokenMs = statistics.averageFirstTokenMs
        averageExecutionMs = statistics.averageExecutionMs
    }
}

public struct DiagnosticsEvent: Codable, Hashable, Sendable {
    public let id: String
    public let timestamp: Date
    public let channel: String
    public let title: String
    public let detail: String
    public let rawPayload: String?
    public let timing: CommandTimingSample?
    /// Size of the attached captured frame; image bytes are never exported.
    public let thumbnailBytes: Int?
}

public struct DiagnosticsTurn: Codable, Hashable, Sendable {
    public let turnIndex: Int
    public let timestamp: Date
    public let completedAt: Date?
    public let latencyMs: Double?
    public let userPrompt: String
    public let assistantReply: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let toolSummaries: [String]
    public let thumbnailBytes: Int?
}

public struct SessionDiagnosticsReport: Codable, Sendable {
    public static let schemaIdentifier = "skydive.session-diagnostics"
    public static let currentSchemaVersion = 1

    public var schema: String = SessionDiagnosticsReport.schemaIdentifier
    public var schemaVersion: Int = SessionDiagnosticsReport.currentSchemaVersion
    public let generatedAt: Date
    public let sessionID: String
    public let sessionStartedAt: Date
    public let sessionDurationSeconds: Double
    public let appVersion: String
    public let osVersion: String
    public let profile: RedactedProfileSummary?
    public let tokenUsage: DiagnosticsTokenUsage
    public let avas: AVASLatencyStats
    public let connection: SlowConnectionDetector.Evaluation
    public let timings: [CommandTimingSample]
    public let contextTurns: [DiagnosticsTurn]
    public let events: [DiagnosticsEvent]
}

// MARK: - Exporter

/// Builds and writes structured JSON / JSONL Session Inspector diagnostics.
@MainActor
public enum SessionDiagnosticsExporter {
    public enum Format: String, CaseIterable, Sendable {
        case jsonl
        case json

        public var fileExtension: String { rawValue }

        public var contentType: UTType {
            switch self {
            case .json: return .json
            case .jsonl: return UTType(filenameExtension: "jsonl", conformingTo: .plainText) ?? .plainText
            }
        }

        public static func inferred(from url: URL) -> Format {
            url.pathExtension.lowercased() == "json" ? .json : .jsonl
        }
    }

    public enum ExportOutcome: Sendable {
        case saved(URL)
        case cancelled
        case failed(String)
    }

    /// Snapshot the current log model, statistics, and active profile into a redacted report.
    public static func makeReport(
        log: WebSocketLogModel,
        statistics: EngineStatisticsSnapshot,
        profile: EngineProfile?,
        generatedAt: Date = Date()
    ) -> SessionDiagnosticsReport {
        let timings = mergedTimings(log: log, statistics: statistics)
        let events = log.entries.map { entry in
            DiagnosticsEvent(
                id: entry.id.uuidString,
                timestamp: entry.timestamp,
                channel: entry.channel.rawValue,
                title: SecretRedactor.redact(entry.title),
                detail: SecretRedactor.redact(entry.detail),
                rawPayload: entry.rawPayload.map(SecretRedactor.redact),
                timing: entry.timing,
                thumbnailBytes: entry.thumbnailJPEG?.count
            )
        }
        let turns = log.contextTurns.map { turn in
            DiagnosticsTurn(
                turnIndex: turn.turnIndex,
                timestamp: turn.timestamp,
                completedAt: turn.completedAt,
                latencyMs: turn.latencyMs,
                userPrompt: SecretRedactor.redact(turn.userPrompt),
                assistantReply: SecretRedactor.redact(turn.assistantReply),
                inputTokens: turn.inputTokens,
                outputTokens: turn.outputTokens,
                toolSummaries: turn.toolSummaries.map(SecretRedactor.redact),
                thumbnailBytes: turn.thumbnailJPEG?.count
            )
        }
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "dev"
        let build = (info?["CFBundleVersion"] as? String).map { " (\($0))" } ?? ""

        return SessionDiagnosticsReport(
            generatedAt: generatedAt,
            sessionID: log.sessionID,
            sessionStartedAt: log.sessionStartedAt,
            sessionDurationSeconds: max(0, generatedAt.timeIntervalSince(log.sessionStartedAt)),
            appVersion: version + build,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            profile: profile.map(RedactedProfileSummary.init(profile:)),
            tokenUsage: DiagnosticsTokenUsage(statistics: statistics),
            avas: AVASLatencyStats(samples: timings),
            connection: log.connectionEvaluation,
            timings: timings,
            contextTurns: turns,
            events: events
        )
    }

    /// Union of timings from the engine statistics and the log, de-duplicated by sample ID.
    public static func mergedTimings(log: WebSocketLogModel, statistics: EngineStatisticsSnapshot) -> [CommandTimingSample] {
        var seen = Set<String>()
        var merged: [CommandTimingSample] = []
        for sample in statistics.recentTimings + log.entries.compactMap(\.timing) where seen.insert(sample.id).inserted {
            merged.append(sample)
        }
        return merged.sorted { $0.observedAt < $1.observedAt }
    }

    public static func encode(_ report: SessionDiagnosticsReport, format: Format) throws -> Data {
        switch format {
        case .json:
            let encoder = makeEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(report)
        case .jsonl:
            return try encodeJSONLines(report)
        }
    }

    /// Writes the report directly to `url`; format is inferred from the extension when omitted.
    public static func write(_ report: SessionDiagnosticsReport, to url: URL, format: Format? = nil) throws {
        let data = try encode(report, format: format ?? Format.inferred(from: url))
        try data.write(to: url, options: .atomic)
    }

    public static func suggestedFileName(for report: SessionDiagnosticsReport, format: Format = .jsonl) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let short = String(report.sessionID.prefix(8)).uppercased()
        return "Skydive-Diagnostics-\(short)-\(formatter.string(from: report.generatedAt)).\(format.fileExtension)"
    }

    /// Presents an `NSSavePanel` (as a sheet when a window is available) and writes the report.
    public static func presentSavePanel(
        for report: SessionDiagnosticsReport,
        attachedTo window: NSWindow? = nil,
        completion: @escaping @MainActor (ExportOutcome) -> Void = { _ in }
    ) {
        // Pre-encode both formats so the panel callback only performs file I/O.
        let jsonlData: Data
        let jsonData: Data
        do {
            jsonlData = try encode(report, format: .jsonl)
            jsonData = try encode(report, format: .json)
        } catch {
            completion(.failed(error.localizedDescription))
            return
        }

        let panel = NSSavePanel()
        panel.title = "Export Session Diagnostics"
        panel.message = "Diagnostics include prompts, replies, event logs, AVAS timings and token usage. API keys, tokens and raw image bytes are redacted."
        panel.prompt = "Export"
        panel.nameFieldStringValue = suggestedFileName(for: report, format: .jsonl)
        panel.allowedContentTypes = [Format.jsonl.contentType, Format.json.contentType]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true

        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                Task { @MainActor in completion(.cancelled) }
                return
            }
            let data = url.pathExtension.lowercased() == "json" ? jsonData : jsonlData
            let outcome: ExportOutcome
            do {
                try data.write(to: url, options: .atomic)
                outcome = .saved(url)
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            Task { @MainActor in completion(outcome) }
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    // MARK: Private

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(style.format(date))
        }
        return encoder
    }

    private struct JSONLRecord<Payload: Encodable>: Encodable {
        let type: String
        let sessionID: String
        let sequence: Int
        let data: Payload
    }

    private struct JSONLHeader: Encodable {
        let schema: String
        let schemaVersion: Int
        let generatedAt: Date
        let sessionStartedAt: Date
        let sessionDurationSeconds: Double
        let appVersion: String
        let osVersion: String
        let profile: RedactedProfileSummary?
        let eventCount: Int
        let contextTurnCount: Int
        let timingCount: Int
    }

    private static func encodeJSONLines(_ report: SessionDiagnosticsReport) throws -> Data {
        let encoder = makeEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var output = Data()
        var sequence = 0

        func line<T: Encodable>(_ type: String, _ payload: T) throws {
            let record = JSONLRecord(type: type, sessionID: report.sessionID, sequence: sequence, data: payload)
            output.append(try encoder.encode(record))
            output.append(0x0A)
            sequence += 1
        }

        try line("session", JSONLHeader(
            schema: report.schema,
            schemaVersion: report.schemaVersion,
            generatedAt: report.generatedAt,
            sessionStartedAt: report.sessionStartedAt,
            sessionDurationSeconds: report.sessionDurationSeconds,
            appVersion: report.appVersion,
            osVersion: report.osVersion,
            profile: report.profile,
            eventCount: report.events.count,
            contextTurnCount: report.contextTurns.count,
            timingCount: report.timings.count
        ))
        try line("token_usage", report.tokenUsage)
        try line("avas_stats", report.avas)
        try line("connection_health", report.connection)
        for timing in report.timings { try line("timing", timing) }
        for turn in report.contextTurns { try line("context_turn", turn) }
        for event in report.events { try line("event", event) }
        return output
    }
}
