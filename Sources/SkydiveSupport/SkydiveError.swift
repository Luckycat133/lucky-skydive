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
    case max

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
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
