import Foundation

public struct ModelPreset: Identifiable, Equatable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case localOffline = "local_offline"
        case freeCloud = "free_cloud"
        case byokCloud = "byok_cloud"
        case realtimeVoice = "realtime_voice"
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let category: Category
    public let provider: EngineProviderKind
    public let baseURL: String
    public let model: String
    public let voiceName: String
    public let recommendedMaxCaptureDimension: Int
    public let recommendedJPEGQuality: Double

    public init(
        id: String,
        title: String,
        subtitle: String,
        category: Category,
        provider: EngineProviderKind,
        baseURL: String,
        model: String,
        voiceName: String = "alloy",
        recommendedMaxCaptureDimension: Int,
        recommendedJPEGQuality: Double
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
        self.voiceName = voiceName
        self.recommendedMaxCaptureDimension = recommendedMaxCaptureDimension
        self.recommendedJPEGQuality = recommendedJPEGQuality
    }

    public func makeProfile() -> EngineProfile {
        EngineProfile(
            name: title,
            provider: provider,
            baseURL: baseURL,
            model: model,
            voiceName: voiceName
        )
    }

    public static let all: [ModelPreset] = [
        ModelPreset(
            id: "ollama-vision",
            title: "Ollama Vision",
            subtitle: "Local Ollama OpenAI-compatible endpoint",
            category: .localOffline,
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1",
            model: "qwen2.5vl:7b",
            recommendedMaxCaptureDimension: 1024,
            recommendedJPEGQuality: 0.62
        ),
        ModelPreset(
            id: "lm-studio-vision",
            title: "LM Studio Vision",
            subtitle: "Local LM Studio server",
            category: .localOffline,
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:1234/v1",
            model: "qwen2.5-vl-7b-instruct",
            recommendedMaxCaptureDimension: 1024,
            recommendedJPEGQuality: 0.62
        ),
        ModelPreset(
            id: "local-mlx-vllm",
            title: "Local MLX / vLLM Server",
            subtitle: "Local OpenAI-compatible inference server",
            category: .localOffline,
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:8000/v1",
            model: "qwen4-35b-a3b",
            recommendedMaxCaptureDimension: 1024,
            recommendedJPEGQuality: 0.62
        ),
        ModelPreset(
            id: "openrouter-free-vision",
            title: "OpenRouter :free Vision",
            subtitle: "OpenRouter free vision tier",
            category: .freeCloud,
            provider: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            model: "google/gemma-4-31b-it:free",
            recommendedMaxCaptureDimension: 1280,
            recommendedJPEGQuality: 0.68
        ),
        ModelPreset(
            id: "anthropic-claude",
            title: "Anthropic Claude",
            subtitle: "Anthropic Messages API",
            category: .byokCloud,
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514",
            recommendedMaxCaptureDimension: 1280,
            recommendedJPEGQuality: 0.68
        ),
        ModelPreset(
            id: "openai-realtime-ga",
            title: "OpenAI Realtime GA",
            subtitle: "OpenAI Realtime voice and vision",
            category: .realtimeVoice,
            provider: .openAIRealtime,
            baseURL: "wss://api.openai.com/v1/realtime",
            model: "gpt-realtime",
            voiceName: "verse",
            recommendedMaxCaptureDimension: 1280,
            recommendedJPEGQuality: 0.68
        ),
        ModelPreset(
            id: "google-gemini-live",
            title: "Google Gemini Live",
            subtitle: "Gemini Live native audio and vision",
            category: .realtimeVoice,
            provider: .geminiLive,
            baseURL: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent",
            model: "gemini-2.5-flash-native-audio-preview",
            voiceName: "Aoede",
            recommendedMaxCaptureDimension: 1280,
            recommendedJPEGQuality: 0.68
        )
    ]
}

public enum ModelPresetCatalog {
    public static var all: [ModelPreset] { ModelPreset.all }
}
