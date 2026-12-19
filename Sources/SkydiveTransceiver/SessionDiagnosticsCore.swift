import Foundation
import SkydiveSupport

// Pure, UI-free diagnostics primitives (latency statistics, slow-connection detection, secret
// redaction). They live in `SkydiveTransceiver` so `SkydiveCoreTests` can unit-test them directly.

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

        public init(kind: SampleKind, latencyMs: Double, observedAt: Date = Date()) {
            self.kind = kind
            self.latencyMs = latencyMs
            self.observedAt = observedAt
        }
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

        public init(
            modelDegradedMs: Double = 2_500,
            modelSlowMs: Double = 5_000,
            turnDegradedMs: Double = 8_000,
            turnSlowMs: Double = 15_000,
            rttDegradedMs: Double = 250,
            rttSlowMs: Double = 600,
            spikeFactor: Double = 3,
            failureSlowCount: Int = 2,
            failureWindowSeconds: TimeInterval = 120
        ) {
            self.modelDegradedMs = modelDegradedMs
            self.modelSlowMs = modelSlowMs
            self.turnDegradedMs = turnDegradedMs
            self.turnSlowMs = turnSlowMs
            self.rttDegradedMs = rttDegradedMs
            self.rttSlowMs = rttSlowMs
            self.spikeFactor = spikeFactor
            self.failureSlowCount = failureSlowCount
            self.failureWindowSeconds = failureWindowSeconds
        }

        /// Tight interactive thresholds for low-latency native Realtime WebSocket voice sessions.
        public static let realtimeVoice = Thresholds(
            modelDegradedMs: 3_000,
            modelSlowMs: 6_000,
            turnDegradedMs: 8_000,
            turnSlowMs: 15_000,
            rttDegradedMs: 250,
            rttSlowMs: 600,
            spikeFactor: 3.0
        )

        /// Relaxed thresholds for HTTP multimodal vision/reasoning models (Gemini, Claude, OpenRouter)
        /// where 6–15s per reasoning turn is normal and must not trigger false "Slow connection" alerts.
        public static let visionTurn = Thresholds(
            modelDegradedMs: 18_000,
            modelSlowMs: 35_000,
            turnDegradedMs: 25_000,
            turnSlowMs: 50_000,
            rttDegradedMs: 400,
            rttSlowMs: 1_000,
            spikeFactor: 4.0
        )

        /// Extended thresholds for on-device local MLX / Ollama / llama.cpp multimodal models
        /// (e.g. 27B–35B Qwen-4 running locally on Apple Silicon) where 20–40s per visual turn is expected.
        public static let localModel = Thresholds(
            modelDegradedMs: 50_000,
            modelSlowMs: 95_000,
            turnDegradedMs: 65_000,
            turnSlowMs: 120_000,
            rttDegradedMs: 1_000,
            rttSlowMs: 2_500,
            spikeFactor: 4.5
        )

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
