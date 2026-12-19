import Foundation
import SkydiveSupport

public enum EngineProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case openAIRealtime = "openai_realtime"
    case openAICompatible = "openai_compatible"
    case geminiLive = "gemini_live"
    case anthropic = "anthropic"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAIRealtime: return "OpenAI Realtime (Voice + Vision)"
        case .openAICompatible: return "OpenAI-Compatible (OpenAI / OpenRouter / Local)"
        case .geminiLive: return "Google Gemini Live (Voice + Vision)"
        case .anthropic: return "Anthropic Claude (Vision + Tools)"
        }
    }

    public var supportsNativeVoiceStream: Bool {
        switch self {
        case .openAIRealtime, .geminiLive: return true
        case .openAICompatible, .anthropic: return false
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAIRealtime: return "wss://api.openai.com/v1/realtime"
        case .openAICompatible: return "https://api.openai.com/v1"
        case .geminiLive: return "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        case .anthropic: return "https://api.anthropic.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAIRealtime: return "gpt-4o-realtime-preview"
        case .openAICompatible: return "gpt-4o"
        case .geminiLive: return "models/gemini-2.0-flash-exp"
        case .anthropic: return "claude-sonnet-5-5"
        }
    }

    public var audioSampleRate: Double {
        switch self {
        case .openAIRealtime: return 24_000
        case .geminiLive: return 16_000
        case .openAICompatible, .anthropic: return 24_000
        }
    }
}

public struct EngineProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var provider: EngineProviderKind
    public var baseURL: String
    public var model: String
    public var voiceName: String
    public var reasoningEffort: ReasoningEffort
    public var supportedEffortLevels: [ReasoningEffort]?
    public var customInstructions: String
    public var maxStepsPerTurn: Int

    public init(
        id: UUID = UUID(),
        name: String,
        provider: EngineProviderKind,
        baseURL: String? = nil,
        model: String? = nil,
        voiceName: String = "alloy",
        reasoningEffort: ReasoningEffort = .medium,
        supportedEffortLevels: [ReasoningEffort]? = nil,
        customInstructions: String = "",
        maxStepsPerTurn: Int = 25
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.baseURL = baseURL ?? provider.defaultBaseURL
        self.model = model ?? provider.defaultModel
        self.voiceName = voiceName
        self.reasoningEffort = reasoningEffort
        self.supportedEffortLevels = supportedEffortLevels
        self.customInstructions = customInstructions
        self.maxStepsPerTurn = maxStepsPerTurn
    }

    public static func defaultSupportedEffortLevels(for model: String) -> [ReasoningEffort] {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let slug = lower.split(separator: "/").last.map(String.init) ?? lower
        switch slug {
        case "gemini-4-auto":
            return [.low]
        case "gemini-4-helium", "gemini-4-neon", "gemini-4-carbon":
            return [.low, .medium, .high]
        default:
            if slug.hasPrefix("claude-3.5") || slug.hasPrefix("claude-3-5")
                || slug.hasPrefix("claude-3-opus") || slug.hasPrefix("claude-3-sonnet") || slug.hasPrefix("claude-3-haiku")
                || slug.hasPrefix("gpt-4o") || slug.hasPrefix("gpt-4.1") || slug.hasPrefix("gpt-4-turbo") {
                return [.none]
            }
            if slug.hasPrefix("claude-sonnet-4-6") || slug.hasPrefix("claude-sonnet-4.6")
                || slug.hasPrefix("claude-opus-4-6") || slug.hasPrefix("claude-opus-4.6") {
                return [.none, .low, .medium, .high, .max]
            }
            return [ReasoningEffort.none] + ReasoningEffort.crouterCanonicalOrder
        }
    }

    public var availableEffortLevels: [ReasoningEffort] {
        if let supportedEffortLevels, !supportedEffortLevels.isEmpty {
            return supportedEffortLevels
        }
        return Self.defaultSupportedEffortLevels(for: model)
    }

    public var effectiveReasoningEffort: ReasoningEffort {
        reasoningEffort.clamped(to: availableEffortLevels)
    }

    public static func defaultProfiles() -> [EngineProfile] {
        [
            EngineProfile(
                name: "openai/gpt-4o",
                provider: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                model: "gpt-4o",
                reasoningEffort: .none,
                supportedEffortLevels: [.none]
            ),
            EngineProfile(
                name: "anthropic/claude-sonnet-5-5",
                provider: .anthropic,
                baseURL: "https://api.anthropic.com/v1",
                model: "claude-sonnet-5-5",
                reasoningEffort: .medium,
                supportedEffortLevels: [.none, .low, .medium, .high, .extraHigh, .max]
            ),
            EngineProfile(
                name: "openrouter/nvidia/nemotron-3.5-super-vl:free",
                provider: .openAICompatible,
                baseURL: "https://openrouter.ai/api/v1",
                model: "nvidia/nemotron-3.5-super-vl:free",
                reasoningEffort: .none
            ),
            EngineProfile(
                name: "openrouter/google/gemma-4-31b-it:free",
                provider: .openAICompatible,
                baseURL: "https://openrouter.ai/api/v1",
                model: "google/gemma-4-31b-it:free",
                reasoningEffort: .none
            ),
            EngineProfile(
                name: "local/qwen2.5vl:7b",
                provider: .openAICompatible,
                baseURL: "http://127.0.0.1:11434/v1",
                model: "qwen2.5vl:7b"
            ),
            EngineProfile(
                name: "openai-realtime/gpt-4o-realtime-preview",
                provider: .openAIRealtime,
                baseURL: "wss://api.openai.com/v1/realtime",
                model: "gpt-4o-realtime-preview",
                voiceName: "verse"
            ),
            EngineProfile(
                name: "gemini-live/gemini-2.0-flash-exp",
                provider: .geminiLive,
                baseURL: EngineProviderKind.geminiLive.defaultBaseURL,
                model: "models/gemini-2.0-flash-exp",
                voiceName: "Aoede"
            )
        ]
    }
}

/// Owner-only (`0600`) local credential store under `~/Library/Application Support/Skydive/credentials.json`.
/// Avoids macOS legacy login-Keychain ACL prompts and main-thread freezes across local rebuilds while
/// keeping API keys strictly readable only by the current macOS user account (`chmod 600`).
public enum KeychainCredentialStore {
    private static let lock = NSLock()
    private static var cache: [String: String]?

    public static var credentialsFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Skydive/credentials.json")
    }

    public static func saveAPIKey(_ key: String, for profileID: UUID) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try lock.withLock {
            var dict = loadAllLocked()
            if trimmed.isEmpty {
                dict.removeValue(forKey: profileID.uuidString)
            } else {
                dict[profileID.uuidString] = trimmed
            }
            try persistLocked(dict)
            cache = dict
        }
    }

    public static func loadAPIKey(for profileID: UUID, allowInteraction: Bool = true) -> String? {
        _ = allowInteraction
        return lock.withLock {
            let dict = loadAllLocked()
            guard let val = dict[profileID.uuidString], !val.isEmpty else { return nil }
            return val
        }
    }

    public static func deleteAPIKey(for profileID: UUID) {
        lock.withLock {
            var dict = loadAllLocked()
            dict.removeValue(forKey: profileID.uuidString)
            try? persistLocked(dict)
            cache = dict
        }
    }

    private static func loadAllLocked() -> [String: String] {
        if let cached = cache { return cached }
        let url = credentialsFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            cache = [:]
            return [:]
        }
        cache = decoded
        return decoded
    }

    private static func persistLocked(_ dict: [String: String]) throws {
        let url = credentialsFileURL
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(dict)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
