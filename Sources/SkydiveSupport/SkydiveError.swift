import Foundation

public enum SkydiveError: LocalizedError, Sendable {
    case wire(String)
    case apple(String, OSStatus? = nil)
    case permissionDenied(String)
    case invalidCommand(String)
    case invalidConfiguration(String)
    case providerError(String)
    case displayUnavailable(String)
    case cancelled
    case storageError(String)

    public var errorDescription: String? {
        switch self {
        case .wire(let message):
            return "Protocol error: \(message)"
        case .apple(let message, let status):
            if let status {
                return "\(message) (OSStatus \(status))"
            }
            return message
        case .permissionDenied(let message):
            return "Permission required: \(message)"
        case .invalidCommand(let message):
            return "Invalid Skydive command: \(message)"
        case .invalidConfiguration(let message):
            return "Configuration error: \(message)"
        case .providerError(let message):
            return "Model provider error: \(message)"
        case .displayUnavailable(let message):
            return message
        case .cancelled:
            return "Operation was cancelled."
        case .storageError(let message):
            return "Storage error: \(message)"
        }
    }
}

public enum ReasoningEffort: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case low
    case medium
    case high
    case extraHigh = "xhigh"
    case max
    case pro

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Instant"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .extraHigh: return "Extra High"
        case .max: return "Max"
        case .pro: return "Pro"
        }
    }

    public var shortLabel: String {
        switch self {
        case .none: return "Instant"
        case .low: return "Low"
        case .medium: return "Med"
        case .high: return "High"
        case .extraHigh: return "X-High"
        case .max: return "Max"
        case .pro: return "Pro"
        }
    }

    /// Normalized 0...1 gauge deflection matching `composer-gauge-*` levels.
    public var gaugeProgress: Double {
        switch self {
        case .none: return 0.08
        case .low: return 0.24
        case .medium: return 0.44
        case .high: return 0.64
        case .extraHigh: return 0.78
        case .max: return 0.90
        case .pro: return 1.00
        }
    }

    /// Standard OpenAI / `crouter` `reasoning_effort` wire value (nil for `.none` / Instant).
    public var openAIReasoningEffortValue: String? {
        switch self {
        case .none: return nil
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .extraHigh: return "xhigh"
        case .max, .pro: return "max"
        }
    }

    /// Canonical `crouter` effort tier order (`TIER_ORDER = ['low', 'medium', 'high', 'xhigh', 'max']`).
    public static let crouterCanonicalOrder: [ReasoningEffort] = [.low, .medium, .high, .extraHigh, .max]

    /// Parses wire strings emitted by OpenAI / `crouter` `/v1/models` catalogs and variant suffixes.
    public static func fromWireValue(_ raw: String) -> ReasoningEffort? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none", "off", "instant":
            return ReasoningEffort.none
        case "low":
            return .low
        case "medium":
            return .medium
        case "high":
            return .high
        case "xhigh", "extra_high", "extra-high":
            return .extraHigh
        case "max":
            return .max
        case "pro":
            return .pro
        default:
            return nil
        }
    }

    /// Clamps this effort to the closest supported level by `gaugeProgress`,
    /// preferring the highest supported level when the requested level exceeds max or ties.
    public func clamped(to supported: [ReasoningEffort]) -> ReasoningEffort {
        guard !supported.isEmpty else { return self }
        if supported.contains(self) { return self }
        if let highest = supported.max(by: { $0.gaugeProgress < $1.gaugeProgress }),
           gaugeProgress >= highest.gaugeProgress {
            return highest
        }
        return supported.min { lhs, rhs in
            let dL = abs(lhs.gaugeProgress - gaugeProgress)
            let dR = abs(rhs.gaugeProgress - gaugeProgress)
            if dL == dR {
                return lhs.gaugeProgress > rhs.gaugeProgress
            }
            return dL < dR
        } ?? self
    }

    /// Anthropic legacy extended thinking token budget (nil when disabled; Claude 3.7 / 4.0 / 4.1 / 4.5).
    public var anthropicThinkingBudgetTokens: Int? {
        switch self {
        case .none: return nil
        case .low: return 1024
        case .medium: return 2048
        case .high: return 4096
        case .extraHigh: return 8192
        case .max: return 12288
        case .pro: return 16384
        }
    }

    /// Anthropic Adaptive Thinking `output_config.effort` wire value (Claude 4.6 / 4.7+ / 5.x).
    /// Claude 4.6 supports `low`/`medium`/`high`/`max`; Claude 4.7+ and 5.x also support `xhigh`.
    public func anthropicAdaptiveEffortValue(supportsXHigh: Bool) -> String {
        switch self {
        case .none, .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .extraHigh: return supportsXHigh ? "xhigh" : "high"
        case .max, .pro: return "max"
        }
    }

    /// Recommended `max_tokens` floor for Anthropic Adaptive Thinking models where thinking tokens
    /// count toward `max_tokens` (prevents truncation before tool calls or responses).
    public var anthropicAdaptiveMaxTokens: Int {
        switch self {
        case .none, .low: return 4096
        case .medium: return 8192
        case .high: return 16384
        case .extraHigh: return 24576
        case .max, .pro: return 32768
        }
    }
}

public enum CursorSpeed: String, Codable, CaseIterable, Sendable, Identifiable {
    case deliberate
    case balanced
    case fast

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .deliberate: return "Deliberate"
        case .balanced: return "Balanced"
        case .fast: return "Fast"
        }
    }

    /// Reference speed in desktop points per second calibrated at 600 desktop points.
    public var pointsPerSecond: Double {
        switch self {
        case .deliberate: return 650.0
        case .balanced: return 1450.0
        case .fast: return .infinity
        }
    }
}

public enum CursorTreatment: String, Codable, CaseIterable, Sendable, Identifiable {
    case skydive
    case cua
    case clickEffects
    case black
    case system

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .skydive: return "Skydive Blossom"
        case .cua: return "Agent Pointer"
        case .clickEffects: return "Click Ripples"
        case .black: return "High-Contrast Black"
        case .system: return "System Default"
        }
    }
}

public enum SkydiveConstants {
    public static let bundleIdentifier = "com.skydive.clone"
    public static let helperMachServiceName = "com.skydive.clone.agent"
    public static let appSupportDirectoryName = "Skydive"
    public static let recordingsFolderName = "Skydive Recordings"
    public static let maxInputUTF8Bytes = 8192
    public static let maxContextUTF8Bytes = 32768
    public static let doubleEscapeWindowSeconds: TimeInterval = 0.42

    public static var applicationSupportURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent(appSupportDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var defaultRecordingsURL: URL {
        let base = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies")
        let dir = base.appendingPathComponent(recordingsFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
