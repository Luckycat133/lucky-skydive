import AppKit
import Foundation
import SkydiveSupport
import SkydiveTransceiver
import UniformTypeIdentifiers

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
                title: scrubDiagnosticsText(entry.title),
                detail: scrubDiagnosticsText(entry.detail),
                rawPayload: entry.rawPayload.map(scrubDiagnosticsText),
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
                userPrompt: scrubDiagnosticsText(turn.userPrompt),
                assistantReply: scrubDiagnosticsText(turn.assistantReply),
                inputTokens: turn.inputTokens,
                outputTokens: turn.outputTokens,
                toolSummaries: turn.toolSummaries.map(scrubDiagnosticsText),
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
        applyRestrictedPermissions(to: url)
    }

    private static let fileNameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    public static func suggestedFileName(for report: SessionDiagnosticsReport, format: Format = .jsonl) -> String {
        let short = String(report.sessionID.prefix(8)).uppercased()
        return "Skydive-Diagnostics-\(short)-\(fileNameDateFormatter.string(from: report.generatedAt)).\(format.fileExtension)"
    }

    private static func scrubDiagnosticsText(_ text: String) -> String {
        SessionLogEntry.scrubSensitiveText(text)
    }

    private static func applyRestrictedPermissions(to url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: url.path)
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
                applyRestrictedPermissions(to: url)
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
