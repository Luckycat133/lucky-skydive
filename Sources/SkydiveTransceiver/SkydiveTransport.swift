import AccessibilitySupport
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport

public struct ProposedToolCall: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let action: DesktopAction
    public let rawArgumentsJSON: String

    public init(id: String, name: String, action: DesktopAction, rawArgumentsJSON: String) {
        self.id = id
        self.name = name
        self.action = action
        self.rawArgumentsJSON = rawArgumentsJSON
    }
}

public struct UnparsedToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let error: String

    public init(id: String, name: String, error: String) {
        self.id = id
        self.name = name
        self.error = error
    }
}

public struct ModelTurnResponse: Sendable {
    public let assistantText: String
    public let reasoningText: String?
    public let toolCalls: [ProposedToolCall]
    public let inlineActions: [DesktopAction]
    public let unparsedToolCalls: [UnparsedToolCall]
    public let effectiveModel: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedTokens: Int
    public let latencyMs: Double

    public init(
        assistantText: String,
        reasoningText: String? = nil,
        toolCalls: [ProposedToolCall] = [],
        inlineActions: [DesktopAction] = [],
        unparsedToolCalls: [UnparsedToolCall] = [],
        effectiveModel: String = "",
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cachedTokens: Int = 0,
        latencyMs: Double = 0
    ) {
        self.assistantText = assistantText
        self.reasoningText = reasoningText
        self.toolCalls = toolCalls
        self.inlineActions = inlineActions
        self.unparsedToolCalls = unparsedToolCalls
        self.effectiveModel = effectiveModel
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        self.latencyMs = latencyMs
    }
}

public struct ConversationStepInput: Sendable {
    public let userPrompt: String?
    public let frame: CapturedFrame
    public let accessibilityText: String
    public let toolFeedback: [(callID: String, name: String, result: String)]
    public var attachments: [ComposerAttachment]
    public let dynamicContext: String

    public init(
        userPrompt: String?,
        frame: CapturedFrame,
        accessibilityText: String,
        toolFeedback: [(callID: String, name: String, result: String)] = [],
        attachments: [ComposerAttachment] = [],
        dynamicContext: String = ""
    ) {
        self.userPrompt = userPrompt
        self.frame = frame
        self.accessibilityText = accessibilityText
        self.toolFeedback = toolFeedback
        self.attachments = attachments
        self.dynamicContext = dynamicContext
    }
}

/// Source-compatible alias for `ConversationStepInput`.
public typealias VisionTurnInput = ConversationStepInput

/// Turn-based multimodal vision + tool calling client supporting:
/// - OpenAI-Compatible endpoints (OpenAI, OpenRouter, Ollama, LM Studio, MLX)
/// - Anthropic Messages API (Claude)
public actor VisionTurnClient {
    let profile: EngineProfile
    let apiKey: String
    let session: URLSession
    var openAIMessages: [[String: Any]] = []
    var anthropicMessages: [[String: Any]] = []
    var pendingAnthropicToolResults: [(callID: String, name: String, result: String)] = []
    var pendingEmulatedToolResults: [(callID: String, name: String, result: String)] = []
    var resolvedOpenAIModel: String?
    var usesPromptToolEmulation: Bool = false
    var usesTextOnlyFallback: Bool = false
    var omitWireReasoningEffort: Bool = false
    var promptCacheKey: String = UUID().uuidString
    var omitAnthropicThinkingConfig: Bool = false
    var lastAnthropicSystemPrompt: String?

    public init(
        profile: EngineProfile,
        apiKey: String,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.profile = profile
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = sessionConfiguration ?? URLSessionConfiguration.default
        if sessionConfiguration == nil {
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 600
        }
        self.session = URLSession(configuration: config)
    }

    public func resetHistory() {
        openAIMessages.removeAll()
        anthropicMessages.removeAll()
        pendingAnthropicToolResults.removeAll()
        pendingEmulatedToolResults.removeAll()
        resolvedOpenAIModel = nil
        usesPromptToolEmulation = false
        usesTextOnlyFallback = false
        omitWireReasoningEffort = false
        promptCacheKey = UUID().uuidString
        omitAnthropicThinkingConfig = false
        lastAnthropicSystemPrompt = nil
    }

    /// Returns true when this client already targets the same endpoint, provider, model, and key,
    /// allowing `DesktopSession` to preserve multi-turn conversation context across follow-up prompts.
    nonisolated public func matches(profile other: EngineProfile, apiKey otherKey: String) -> Bool {
        profile.id == other.id &&
        profile.provider == other.provider &&
        profile.baseURL == other.baseURL &&
        profile.model == other.model &&
        apiKey == otherKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func currentHistoryCount() -> Int {
        profile.provider == .anthropic ? anthropicMessages.count : openAIMessages.count
    }

    /// Records final tool outputs when a task finishes early (e.g. `finish_task`) or is interrupted.
    /// - OpenAI: appends `role: "tool"` messages immediately so the next user message follows validly.
    /// - Anthropic: queues `tool_result` entries to merge into the next `role: "user"` turn,
    ///   guaranteeing strict `user`/`assistant` role alternation (no consecutive `user` messages).
    public func recordPendingToolResults(_ feedback: [(callID: String, name: String, result: String)]) {
        guard !feedback.isEmpty else { return }
        switch profile.provider {
        case .anthropic:
            pendingAnthropicToolResults.append(contentsOf: feedback)
        case .openAICompatible, .openAIRealtime, .geminiLive:
            if usesPromptToolEmulation {
                pendingEmulatedToolResults.append(contentsOf: feedback)
            } else {
                for fb in feedback {
                    openAIMessages.append([
                        "role": "tool",
                        "tool_call_id": fb.callID,
                        "content": fb.result
                    ])
                }
            }
        }
    }

    /// Rewrites any historical `role: "tool"` / `tool_calls` entries in `openAIMessages` into plain
    /// text user/assistant messages when falling back to prompt-emulated tool mode, so strict
    /// non-tool endpoints never reject prior turns with HTTP 400.
    public static func sanitizeOpenAIHistoryForPromptToolEmulation(_ messages: inout [[String: Any]]) {
        var sanitized: [[String: Any]] = []
        sanitized.reserveCapacity(messages.count)
        for var msg in messages {
            let role = (msg["role"] as? String) ?? ""
            if role == "tool" {
                let text = (msg["content"] as? String) ?? ""
                if !text.isEmpty {
                    sanitized.append(["role": "user", "content": "Previous action result: \(text)"])
                }
                continue
            }
            if role == "assistant", msg["tool_calls"] != nil {
                msg.removeValue(forKey: "tool_calls")
                if msg["content"] == nil || msg["content"] is NSNull {
                    msg["content"] = "[Executed previous tool actions]"
                }
            }
            sanitized.append(msg)
        }
        messages = sanitized
    }

    public static func repairDanglingOpenAIToolCalls(
        in messages: inout [[String: Any]],
        incomingFeedback: [(callID: String, name: String, result: String)]
    ) {
        ConversationHistoryManager.repairDanglingOpenAIToolCalls(in: &messages, incomingFeedback: incomingFeedback)
    }

    public static func missingAnthropicToolUseIDs(
        in messages: [[String: Any]],
        incomingFeedback: [(callID: String, name: String, result: String)]
    ) -> [String] {
        ConversationHistoryManager.missingAnthropicToolUseIDs(in: messages, incomingFeedback: incomingFeedback)
    }

    public static func trimOpenAIHistory(_ messages: inout [[String: Any]], maxNonSystemMessages: Int = 26) {
        ConversationHistoryManager.trimOpenAIHistory(&messages, maxNonSystemMessages: maxNonSystemMessages)
    }

    public static func trimAnthropicHistory(_ messages: inout [[String: Any]], maxMessages: Int = 26) {
        ConversationHistoryManager.trimAnthropicHistory(&messages, maxMessages: maxMessages)
    }

    public enum VoiceCompanionAction: String, Equatable, Sendable {
        case chat     // Answer immediately without disturbing background work
        case steer    // Queue adjustment smoothly for the next step
        case preempt  // Cancel current obsolete step and redirect immediately
        case stop     // Stop active task while keeping voice active
    }

    public struct VoiceCompanionDecision: Equatable, Sendable {
        public let action: VoiceCompanionAction
        public let spokenReply: String

        public init(action: VoiceCompanionAction, spokenReply: String) {
            self.action = action
            self.spokenReply = spokenReply
        }
    }

    /// Parses the 1-line `[CHAT]` / `[STEER]` / `[PREEMPT]` / `[STOP]` prefix from the lightweight
    /// dual-track voice companion model into a structured routing decision + plain-text spoken reply.
    public static func parseVoiceCompanionReply(_ raw: String) -> VoiceCompanionDecision {
        let trimmed = ModelCapabilityEmulator.sanitizeDisplayReply(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        let mappings: [(String, VoiceCompanionAction)] = [
            ("[STOP]", .stop),
            ("[PREEMPT]", .preempt),
            ("[STEER]", .steer),
            ("[CHAT]", .chat)
        ]
        for (prefix, action) in mappings {
            if upper.hasPrefix(prefix) {
                let rest = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return VoiceCompanionDecision(action: action, spokenReply: rest)
            }
        }
        return VoiceCompanionDecision(action: .chat, spokenReply: trimmed)
    }

    /// Ultra-fast, image-free, tool-free conversational companion turn (~180 tokens, 6s timeout)
    /// enabling true dual-track "talk while working": answers status questions / chit-chat aloud in ~1s
    /// without blocking or interrupting the background vision/CUA execution loop.
    public static func sendLightweightVoiceCompanionTurn(
        profile: EngineProfile,
        apiKey: String,
        userUtterance: String,
        goal: String,
        activeApp: String,
        recentSteps: [String],
        currentHeadline: String,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) async throws -> VoiceCompanionDecision {
        let sys = """
        You are Skydive's live voice companion speaking with the user WHILE Skydive's background worker is executing a desktop task.
        Classify the user's utterance and reply in ONE line starting with an exact tag:
        - `[CHAT] <reply>`: User is asking progress, chatting, or confirming — answer naturally in 1 short plain-text sentence matching the user's language (no Markdown, no coordinates). Background task continues uninterrupted.
        - `[STEER] <reply>`: User adds an extra step or mild adjustment for after the current action — give a 1-short-sentence natural acknowledgment.
        - `[PREEMPT] <reply>`: User explicitly says the current action is wrong and must switch target right now — give a 1-short-sentence acknowledgment.
        - `[STOP] <reply>`: User wants to stop/cancel the task — give a 1-short-sentence confirmation.
        """
        let stepsSummary = recentSteps.isEmpty ? "(starting)" : recentSteps.suffix(4).joined(separator: " -> ")
        let userMsg = """
        Current goal: \(goal.isEmpty ? "(none)" : goal)
        Target app: \(activeApp.isEmpty ? "(unknown)" : activeApp)
        Current status: \(currentHeadline)
        Recent actions: \(stepsSummary)
        User just said: "\(userUtterance)"
        """

        let cfg = sessionConfiguration ?? URLSessionConfiguration.default
        if sessionConfiguration == nil {
            cfg.timeoutIntervalForRequest = 8
            cfg.timeoutIntervalForResource = 10
        }
        let urlSession = URLSession(configuration: cfg)

        if profile.provider == .anthropic {
            let req = try buildAnthropicMessagesRequest(
                profile: profile,
                apiKey: apiKey,
                systemPrompt: sys,
                messages: [["role": "user", "content": [["type": "text", "text": userMsg]]]],
                omitThinking: true
            )
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = json["content"] as? [[String: Any]] else {
                throw SkydiveError.wire("Voice companion request failed")
            }
            let text = content.compactMap { ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }.joined(separator: " ")
            return parseVoiceCompanionReply(text)
        } else {
            let msgs: [[String: Any]] = [
                ["role": "system", "content": sys],
                ["role": "user", "content": userMsg]
            ]
            let req = try buildOpenAIChatRequest(
                profile: profile,
                apiKey: apiKey,
                messages: msgs,
                omitReasoningEffort: true,
                omitTools: true
            )
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let content = msg["content"] as? String else {
                throw SkydiveError.wire("Voice companion request failed")
            }
            return parseVoiceCompanionReply(content)
        }
    }

    public func sendTurn(
        systemPrompt: String,
        input: ConversationStepInput,
        onTextDelta: (@Sendable (String) -> Void)? = nil,
        harnessMode: ExecutionHarnessMode = .standardTools,
        onLine: (@Sendable (String) -> Void)? = nil,
        effortOverride: ReasoningEffort? = nil,
        modelOverride: String? = nil,
        omitImage: Bool = false,
        includeAnnotationTools: Bool = false
    ) async throws -> ModelTurnResponse {
        let mountAnnotations = includeAnnotationTools
            || SkydiveToolSchemas.promptNeedsAnnotationTools(input.userPrompt)
        switch profile.provider {
        case .anthropic:
            return try await sendAnthropicTurn(
                systemPrompt: systemPrompt,
                input: input,
                effortOverride: effortOverride,
                omitImage: omitImage,
                includeAnnotationTools: mountAnnotations
            )
        case .openAICompatible, .openAIRealtime, .geminiLive:
            return try await sendOpenAICompatibleTurn(
                systemPrompt: systemPrompt,
                input: input,
                onTextDelta: onTextDelta,
                harnessMode: harnessMode,
                onLine: onLine,
                effortOverride: effortOverride,
                modelOverride: modelOverride,
                omitImage: omitImage,
                includeAnnotationTools: mountAnnotations
            )
        }
    }

}

/// Monotonic generation guard ensuring an older asynchronous session teardown
/// cannot stop newly started capture or recording streams after a rapid restart.
public struct SessionTeardownGuard: Sendable, Equatable {
    public private(set) var currentGeneration: UInt64

    public init(initialGeneration: UInt64 = 0) {
        self.currentGeneration = initialGeneration
    }

    @discardableResult
    public mutating func advance() -> UInt64 {
        currentGeneration &+= 1
        return currentGeneration
    }

    public func shouldExecuteTeardown(forCapturedGeneration capturedGeneration: UInt64) -> Bool {
        capturedGeneration == currentGeneration
    }
}
