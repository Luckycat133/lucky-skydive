import Foundation
import Security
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
        case .anthropic: return "claude-sonnet-4-20250514"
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
                name: "OpenAI Compatible (GPT-4o)",
                provider: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                model: "gpt-4o",
                reasoningEffort: .none,
                supportedEffortLevels: [.none]
            ),
            EngineProfile(
                name: "Anthropic Compatible (Claude Sonnet 4)",
                provider: .anthropic,
                baseURL: "https://api.anthropic.com/v1",
                model: "claude-sonnet-4-20250514",
                reasoningEffort: .medium,
                supportedEffortLevels: [.none, .low, .medium, .high]
            ),
            EngineProfile(
                name: "OpenRouter (Claude 3.5 Sonnet)",
                provider: .openAICompatible,
                baseURL: "https://openrouter.ai/api/v1",
                model: "anthropic/claude-3.5-sonnet",
                reasoningEffort: .none,
                supportedEffortLevels: [.none]
            ),
            EngineProfile(
                name: "OpenRouter Free Vision (Nemotron VL)",
                provider: .openAICompatible,
                baseURL: "https://openrouter.ai/api/v1",
                model: "nvidia/nemotron-3.5-super-vl:free"
            ),
            EngineProfile(
                name: "Local OpenAI-Compatible (Splash / Ollama / LM Studio)",
                provider: .openAICompatible,
                baseURL: "http://127.0.0.1:11434/v1",
                model: "qwen2.5vl:7b"
            ),
            EngineProfile(
                name: "OpenAI Realtime Voice",
                provider: .openAIRealtime,
                baseURL: "wss://api.openai.com/v1/realtime",
                model: "gpt-4o-realtime-preview",
                voiceName: "verse"
            ),
            EngineProfile(
                name: "Gemini Live Voice & Vision",
                provider: .geminiLive,
                baseURL: EngineProviderKind.geminiLive.defaultBaseURL,
                model: "models/gemini-2.0-flash-exp",
                voiceName: "Aoede"
            )
        ]
    }
}

/// Secure macOS Keychain storage for provider API keys.
public enum KeychainCredentialStore {
    private static let service = "com.skydive.clone.api-keys"

    public static func saveAPIKey(_ key: String, for profileID: UUID) throws {
        let account = profileID.uuidString
        let encoded = Data(key.utf8)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        guard !key.isEmpty else { return }

        var addQuery = query
        addQuery[kSecValueData as String] = encoded
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SkydiveError.apple("Could not save API key to Keychain", status)
        }
    }

    public static func loadAPIKey(for profileID: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func deleteAPIKey(for profileID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }
}
