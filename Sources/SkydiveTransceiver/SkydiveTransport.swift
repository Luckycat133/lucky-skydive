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
    private let profile: EngineProfile
    private let apiKey: String
    private let session: URLSession
    private var openAIMessages: [[String: Any]] = []
    private var anthropicMessages: [[String: Any]] = []
    private var pendingAnthropicToolResults: [(callID: String, name: String, result: String)] = []
    private var pendingEmulatedToolResults: [(callID: String, name: String, result: String)] = []
    private var resolvedOpenAIModel: String?
    private var usesPromptToolEmulation: Bool = false
    private var usesTextOnlyFallback: Bool = false
    private var omitWireReasoningEffort: Bool = false
    private var promptCacheKey: String = UUID().uuidString
    private var omitAnthropicThinkingConfig: Bool = false
    private var lastAnthropicSystemPrompt: String?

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

    // MARK: - OpenAI-Compatible Chat Completions Vision + Tools

    private func sendOpenAICompatibleTurn(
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
        let startTs = SessionTimestamp()
        let viewportSize = input.frame.primaryViewportSize
        var activeModel = modelOverride ?? resolvedOpenAIModel ?? profile.model
        let isFastLineMode = (harnessMode == .fastLineStream)

        let wireReasoningSupported = !omitWireReasoningEffort
            && Self.supportsOpenAIReasoningEffort(model: activeModel, baseURL: profile.baseURL)
        var effectiveSystemPrompt = systemPrompt
        let effectiveEffort = effortOverride ?? profile.effectiveReasoningEffort
        if let emulatedReasoning = ModelCapabilityEmulator.reasoningEffortGuidance(
            for: effectiveEffort,
            wireSupported: wireReasoningSupported
        ) {
            effectiveSystemPrompt += "\n\n" + emulatedReasoning
        }
        if usesPromptToolEmulation && !isFastLineMode {
            effectiveSystemPrompt += "\n\n" + ModelCapabilityEmulator.promptToolEmulationInstructions()
        }
        if usesTextOnlyFallback {
            effectiveSystemPrompt += "\n\n" + ModelCapabilityEmulator.textOnlyAccessibilityGuidance()
        }

        if openAIMessages.isEmpty {
            openAIMessages.append(["role": "system", "content": effectiveSystemPrompt])
        } else {
            openAIMessages[0] = ["role": "system", "content": effectiveSystemPrompt]
        }

        // Attach prior tool results (using native `role: "tool"` normally, or compact user-turn text
        // in prompt-tool emulation / Fast Line-Command Streaming modes)
        let deferredEmulatedSnapshot = pendingEmulatedToolResults
        var effectiveInput = input
        if usesPromptToolEmulation || isFastLineMode {
            Self.sanitizeOpenAIHistoryForPromptToolEmulation(&openAIMessages)
            let mergedEmulated = deferredEmulatedSnapshot + input.toolFeedback
            if !mergedEmulated.isEmpty {
                let fbText: String
                if isFastLineMode {
                    let lines = mergedEmulated.map { "- \($0.name): \($0.result)" }
                    fbText = "Step results:\n" + lines.joined(separator: "\n")
                } else {
                    fbText = ModelCapabilityEmulator.formatToolFeedbackAsUserText(mergedEmulated)
                }
                let combinedPrompt = [fbText, input.userPrompt].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                effectiveInput = ConversationStepInput(
                    userPrompt: combinedPrompt,
                    frame: input.frame,
                    accessibilityText: input.accessibilityText,
                    toolFeedback: [],
                    attachments: input.attachments,
                    dynamicContext: input.dynamicContext
                )
            }
            pendingEmulatedToolResults.removeAll()
        } else {
            let existingToolCallIDs = Set(openAIMessages.compactMap { msg -> String? in
                guard (msg["role"] as? String) == "tool" else { return nil }
                return msg["tool_call_id"] as? String
            })
            for fb in input.toolFeedback where !existingToolCallIDs.contains(fb.callID) {
                openAIMessages.append([
                    "role": "tool",
                    "tool_call_id": fb.callID,
                    "content": fb.result
                ])
            }
            ConversationHistoryManager.repairDanglingOpenAIToolCalls(in: &openAIMessages, incomingFeedback: input.toolFeedback)
        }

        // Strip older base64 screenshots before appending the fresh live frame so each turn
        // carries a single current desktop screenshot (cuts Turn 2+ input tokens by ~50–65%).
        pruneOldOpenAIImages()
        ConversationHistoryManager.trimOpenAIHistory(&openAIMessages, maxNonSystemMessages: 80)

        let postTrimRollback = openAIMessages.count
        let activeCoordSpace = ModelCapabilityEmulator.preferredCoordinateSpace(forModel: activeModel)
        let contentBlocks = Self.buildOpenAIUserContentBlocks(
            for: effectiveInput,
            coordinateSpace: activeCoordSpace,
            omitImage: omitImage
        )
        openAIMessages.append(["role": "user", "content": contentBlocks])
        if usesTextOnlyFallback {
            ModelCapabilityEmulator.stripOpenAIImagesForTextOnlyModel(&openAIMessages)
            let imageAttachments = effectiveInput.attachments.filter(\.isImage)
            let imageMarkers = ModelCapabilityEmulator.formatAttachmentsForTextOnlyModel(imageAttachments)
            if !imageMarkers.isEmpty {
                let lastIdx = openAIMessages.count - 1
                let existing = (openAIMessages[lastIdx]["content"] as? String) ?? ""
                openAIMessages[lastIdx]["content"] = existing.isEmpty
                    ? imageMarkers
                    : existing + "\n\n" + imageMarkers
            }
        }

        // Guaranteed rollback on ANY error or cancellation (initial request, 429 sleep, retry, fallback, or JSON parse).
        var committed = false
        defer {
            if !committed {
                if openAIMessages.count > postTrimRollback {
                    openAIMessages.removeSubrange(postTrimRollback..<openAIMessages.count)
                }
                pendingEmulatedToolResults = deferredEmulatedSnapshot
            }
        }

        let omitToolSchemas = usesPromptToolEmulation || isFastLineMode
        let primaryRequest = try Self.buildOpenAIChatRequest(
            profile: profile,
            apiKey: apiKey,
            messages: openAIMessages,
            modelOverride: activeModel,
            omitReasoningEffort: omitWireReasoningEffort,
            omitTools: omitToolSchemas,
            effortOverride: effortOverride,
            promptCacheKey: promptCacheKey,
            includeAnnotationTools: includeAnnotationTools
        )

        var (data, http) = try await performOpenAIRequest(primaryRequest, onTextDelta: onTextDelta, onLine: onLine)

        // Single bounded backoff retry on transient upstream rate limits / temporary outages (429/502/503),
        // skipped immediately when the account's daily/billing quota is exhausted.
        let accountQuotaExhausted = ModelCapabilityEmulator.isAccountWideQuotaExhausted(
            statusCode: http.statusCode,
            responseBody: data
        )
        if !accountQuotaExhausted && [429, 502, 503].contains(http.statusCode) {
            let delayMs = Self.retryDelayMilliseconds(from: http, defaultMs: 1200)
            try await Task.sleep(for: .milliseconds(delayMs))
            let (retryData, retryHTTP) = try await performOpenAIRequest(primaryRequest, onTextDelta: onTextDelta, onLine: onLine)
            data = retryData
            http = retryHTTP
        }

        if !(200...299).contains(http.statusCode),
           Self.shouldRetryWithoutReasoningEffort(statusCode: http.statusCode, responseBody: data) {
            omitWireReasoningEffort = true
            let noEffortRequest = try Self.buildOpenAIChatRequest(
                profile: profile,
                apiKey: apiKey,
                messages: openAIMessages,
                modelOverride: activeModel,
                omitReasoningEffort: true,
                omitTools: omitToolSchemas
            )
            let (retryData, retryHTTP) = try await performOpenAIRequest(noEffortRequest, onTextDelta: onTextDelta, onLine: onLine)
            data = retryData
            http = retryHTTP
        }

        // Software-emulated tool-calling fallback for models/endpoints that reject native `tools` (400/404/422).
        if !(200...299).contains(http.statusCode),
           !omitToolSchemas,
           ModelCapabilityEmulator.shouldFallbackToPromptTools(statusCode: http.statusCode, responseBody: data) {
            let emulatedSys = effectiveSystemPrompt + "\n\n" + ModelCapabilityEmulator.promptToolEmulationInstructions()
            var emulatedMessages = openAIMessages
            emulatedMessages[0] = ["role": "system", "content": emulatedSys]
            Self.sanitizeOpenAIHistoryForPromptToolEmulation(&emulatedMessages)
            let noToolsRequest = try Self.buildOpenAIChatRequest(
                profile: profile,
                apiKey: apiKey,
                messages: emulatedMessages,
                modelOverride: activeModel,
                omitReasoningEffort: omitWireReasoningEffort,
                omitTools: true
            )
            let (retryData, retryResponse) = try await session.data(for: noToolsRequest)
            if let retryHTTP = retryResponse as? HTTPURLResponse, (200...299).contains(retryHTTP.statusCode) {
                usesPromptToolEmulation = true
                openAIMessages = emulatedMessages
                data = retryData
                http = retryHTTP
            }
        }

        // Accessibility-only fallback for text-only LLM endpoints that reject `image_url` (400/404/422).
        if !(200...299).contains(http.statusCode),
           !usesTextOnlyFallback,
           ModelCapabilityEmulator.shouldFallbackToTextOnlyVision(statusCode: http.statusCode, responseBody: data) {
            let textOnlySys = effectiveSystemPrompt + "\n\n" + ModelCapabilityEmulator.textOnlyAccessibilityGuidance()
            var textOnlyMessages = openAIMessages
            textOnlyMessages[0] = ["role": "system", "content": textOnlySys]
            ModelCapabilityEmulator.stripOpenAIImagesForTextOnlyModel(&textOnlyMessages)
            let textOnlyRequest = try Self.buildOpenAIChatRequest(
                profile: profile,
                apiKey: apiKey,
                messages: textOnlyMessages,
                modelOverride: activeModel,
                omitReasoningEffort: omitWireReasoningEffort,
                omitTools: usesPromptToolEmulation
            )
            let (retryData, retryResponse) = try await session.data(for: textOnlyRequest)
            if let retryHTTP = retryResponse as? HTTPURLResponse, (200...299).contains(retryHTTP.statusCode) {
                usesTextOnlyFallback = true
                openAIMessages = textOnlyMessages
                data = retryData
                http = retryHTTP
            }
        }

        // OpenRouter :free-only automatic failover when an upstream free provider returns 429/502/503/404.
        // Strictly restricted to `:free` vision candidates so paid models are NEVER invoked unexpectedly,
        // and skipped immediately on account-wide daily quota exhaustion to avoid wasted 429 spam.
        let stillAccountQuotaExhausted = ModelCapabilityEmulator.isAccountWideQuotaExhausted(
            statusCode: http.statusCode,
            responseBody: data
        )
        if !(200...299).contains(http.statusCode),
           !stillAccountQuotaExhausted,
           [404, 429, 502, 503].contains(http.statusCode) {
            let freeCandidates = Self.openRouterFreeVisionFallbacks(
                baseURL: profile.baseURL,
                attemptedModel: activeModel
            )
            for candidate in freeCandidates.prefix(2) {
                let candidateReq = try Self.buildOpenAIChatRequest(
                    profile: profile,
                    apiKey: apiKey,
                    messages: openAIMessages,
                    modelOverride: candidate,
                    omitReasoningEffort: omitWireReasoningEffort,
                    omitTools: usesPromptToolEmulation
                )
                let (candData, candResp) = try await session.data(for: candidateReq)
                if let candHTTP = candResp as? HTTPURLResponse {
                    data = candData
                    http = candHTTP
                    activeModel = candidate
                    if (200...299).contains(candHTTP.statusCode) {
                        resolvedOpenAIModel = candidate
                        break
                    }
                }
            }
        }

        if !(200...299).contains(http.statusCode),
           let fallbackModel = Self.localVisionFallbackModel(
               statusCode: http.statusCode,
               responseBody: data,
               baseURL: profile.baseURL,
               attemptedModel: activeModel
           ) {
            let fallbackRequest = try Self.buildOpenAIChatRequest(
                profile: profile,
                apiKey: apiKey,
                messages: openAIMessages,
                modelOverride: fallbackModel
            )
            let (retryData, retryResponse) = try await session.data(for: fallbackRequest)
            if let retryHTTP = retryResponse as? HTTPURLResponse, (200...299).contains(retryHTTP.statusCode) {
                data = retryData
                http = retryHTTP
                activeModel = fallbackModel
                resolvedOpenAIModel = fallbackModel
            } else {
                // Keep original error if fallback didn't succeed, unless fallback gave a clearer one
                if let retryHTTP = retryResponse as? HTTPURLResponse {
                    data = retryData
                    http = retryHTTP
                    activeModel = fallbackModel
                }
            }
        }

        guard (200...299).contains(http.statusCode) else {
            let friendly = Self.extractProviderErrorMessage(from: data, statusCode: http.statusCode, model: activeModel)
            throw SkydiveError.providerError(friendly)
        }

        let elapsed = startTs.elapsedMilliseconds(to: SessionTimestamp())
        let parsed = try Self.parseOpenAIChatCompletionResponse(
            data: data,
            pictureSize: viewportSize,
            latencyMs: elapsed,
            effectiveModel: activeModel,
            coordinateSpace: ModelCapabilityEmulator.preferredCoordinateSpace(forModel: activeModel)
        )
        openAIMessages.append(parsed.rawMessage)
        committed = true
        return parsed.response
    }

    public static func isLocalLoopbackEndpoint(_ baseURL: String) -> Bool {
        guard let host = URLComponents(string: baseURL)?.host?.lowercased() else {
            return baseURL.contains("127.0.0.1") || baseURL.contains("localhost")
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "0.0.0.0" || host.hasSuffix(".local")
    }

    /// Strict `:free`-only multimodal vision fallback chain for OpenRouter when an upstream
    /// free provider is transiently rate-limited (`429`) or unavailable (`502`/`503`).
    /// Never returns a paid model.
    public static let openRouterFreeVisionPool: [String] = [
        "nvidia/nemotron-3.5-super-vl:free",
        "google/gemma-4-31b-it:free",
        "google/gemma-4-26b-a4b-it:free",
        "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free",
        "openrouter/free"
    ]

    public static func openRouterFreeVisionFallbacks(baseURL: String, attemptedModel: String) -> [String] {
        guard baseURL.lowercased().contains("openrouter.ai") else { return [] }
        let trimmed = attemptedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(":free") || trimmed == "openrouter/free" else { return [] }
        return openRouterFreeVisionPool.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
    }

    /// Fallback handler when a local loopback OpenAI-compatible gateway returns a model
    /// capability-unavailable error for multimodal `image_url` requests.
    public static func localVisionFallbackModel(
        statusCode: Int,
        responseBody: Data,
        baseURL: String,
        attemptedModel: String
    ) -> String? {
        guard isLocalLoopbackEndpoint(baseURL) else { return nil }
        guard [400, 404, 422, 502, 503].contains(statusCode) else { return nil }
        guard attemptedModel != "gemini-4-auto" else { return nil }
        let bodyLower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        let isCapabilityMismatch = bodyLower.contains("capability is unavailable")
            || bodyLower.contains("model or capability")
            || bodyLower.contains("unavailable")
            || bodyLower.contains("image")
            || bodyLower.contains("vision")
            || bodyLower.contains("multimodal")
            || bodyLower.contains("unsupported")
        return isCapabilityMismatch ? "gemini-4-auto" : nil
    }

    public static func shouldRetryWithoutReasoningEffort(statusCode: Int, responseBody: Data) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let lower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        return lower.contains("reasoning_effort")
            || lower.contains("reasoning effort")
            || (lower.contains("extra_forbidden") && lower.contains("reasoning"))
            || (lower.contains("unrecognized") && lower.contains("reasoning"))
            || (lower.contains("unknown") && lower.contains("reasoning"))
    }

    public static func supportsOpenAIReasoningEffort(model: String, baseURL: String) -> Bool {
        let lowerModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerModel.isEmpty else { return false }
        let slug = lowerModel.split(separator: "/").last.map(String.init) ?? lowerModel

        // Explicitly exclude non-reasoning models (e.g., Claude 3.5 Sonnet, GPT-4o, GPT-4.1)
        if slug.hasPrefix("claude-3.5") || slug.hasPrefix("claude-3-5")
            || slug.hasPrefix("claude-3-opus") || slug.hasPrefix("claude-3-sonnet") || slug.hasPrefix("claude-3-haiku")
            || slug.hasPrefix("gpt-4o") || slug.hasPrefix("gpt-4.1") || slug.hasPrefix("gpt-4-turbo") {
            return false
        }

        let supportedPrefixes = [
            "o1", "o3", "o4", "gpt-5",
            "gemini-", "deepseek-r", "qwq", "qwen3", "qwen4",
            "claude-3.7", "claude-3-7", "claude-sonnet-4", "claude-opus-4", "claude-haiku-4",
            "claude-sonnet-5", "claude-opus-5", "claude-haiku-5", "claude-fable", "claude-mythos",
            "claude-4", "claude-5"
        ]
        if supportedPrefixes.contains(where: { slug.hasPrefix($0) }) || slug == "deepseek-reasoner" {
            return true
        }
        return slug.contains("gpt-5") || slug.contains("reasoner")
    }

    /// Anthropic thinking wire-protocol family for a given Claude model ID.
    public enum AnthropicThinkingMode: Equatable, Sendable {
        /// Claude 3 / 3.5 models with no wire thinking parameter.
        case unsupported
        /// Claude 3.7 / 4.0 / 4.1 / 4.5 models using manual `thinking: {type: "enabled", budget_tokens: N}`.
        case legacyBudget
        /// Claude 4.6 / 4.7+ / 5.x / Fable / Mythos models using Adaptive Thinking
        /// (`thinking: {type: "adaptive"}` + `output_config: {effort: ...}`).
        case adaptive
    }

    private static func normalizedAnthropicSlug(_ model: String) -> String {
        let lowerModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowerModel.split(separator: "/").last.map(String.init) ?? lowerModel
    }

    public static func anthropicThinkingMode(for model: String) -> AnthropicThinkingMode {
        let slug = normalizedAnthropicSlug(model)
        if slug.hasPrefix("claude-3.5") || slug.hasPrefix("claude-3-5")
            || slug.hasPrefix("claude-3-opus") || slug.hasPrefix("claude-3-sonnet") || slug.hasPrefix("claude-3-haiku")
            || slug.hasPrefix("claude-2") || slug.hasPrefix("claude-instant") {
            return .unsupported
        }

        let legacyBudgetExact: Set<String> = [
            "claude-sonnet-4", "claude-opus-4", "claude-4-sonnet", "claude-4-opus"
        ]
        let legacyBudgetPrefixes = [
            "claude-3.7", "claude-3-7",
            "claude-sonnet-4-2025", "claude-opus-4-2025",
            "claude-sonnet-4-0", "claude-opus-4-0",
            "claude-opus-4-1", "claude-opus-4.1",
            "claude-sonnet-4-5", "claude-sonnet-4.5",
            "claude-opus-4-5", "claude-opus-4.5",
            "claude-haiku-4-5", "claude-haiku-4.5"
        ]
        if legacyBudgetExact.contains(slug) || legacyBudgetPrefixes.contains(where: { slug.hasPrefix($0) }) {
            return .legacyBudget
        }
        return .adaptive
    }

    /// Whether the Anthropic model supports `output_config.effort = "xhigh"` (Claude 4.7+ / 5.x; false on 4.6).
    public static func supportsAnthropicXHighEffort(model: String) -> Bool {
        guard anthropicThinkingMode(for: model) == .adaptive else { return false }
        let slug = normalizedAnthropicSlug(model)
        if slug.hasPrefix("claude-sonnet-4-6") || slug.hasPrefix("claude-sonnet-4.6")
            || slug.hasPrefix("claude-opus-4-6") || slug.hasPrefix("claude-opus-4.6") {
            return false
        }
        return true
    }

    /// Whether adaptive thinking runs by default even when `thinking` is omitted (Claude 5.x / 5.5 / Fable / Mythos),
    /// where `thinking: {type: "disabled"}` is rejected or restricted and `max_tokens` must always budget for thinking.
    public static func anthropicAdaptiveThinkingEnabledByDefault(model: String) -> Bool {
        guard anthropicThinkingMode(for: model) == .adaptive else { return false }
        let slug = normalizedAnthropicSlug(model)
        if slug.hasPrefix("claude-sonnet-4-6") || slug.hasPrefix("claude-sonnet-4.6")
            || slug.hasPrefix("claude-opus-4-6") || slug.hasPrefix("claude-opus-4.6")
            || slug.hasPrefix("claude-opus-4-7") || slug.hasPrefix("claude-opus-4.7")
            || slug.hasPrefix("claude-opus-4-8") || slug.hasPrefix("claude-opus-4.8") {
            return false
        }
        return true
    }

    /// Whether the model enforces preserved-thinking prefix binding (Claude 5.x / 5.5 / Fable / Mythos),
    /// where changing `system`, `tools`, or any earlier message (e.g. screenshot pruning or history trimming)
    /// invalidates the cryptographic `signature` of subsequent `thinking` / `redacted_thinking` blocks.
    public static func usesAnthropicPrefixBoundThinking(model: String) -> Bool {
        anthropicAdaptiveThinkingEnabledByDefault(model: model)
    }

    public static func supportsAnthropicExtendedThinking(model: String) -> Bool {
        anthropicThinkingMode(for: model) != .unsupported
    }

    public static func isAnthropicThinkingSignatureError(statusCode: Int, responseBody: Data) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let lower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        return lower.contains("bound to a different conversation")
            || lower.contains("prefix_mismatch_behavior")
            || (lower.contains("invalid") && lower.contains("signature") && (lower.contains("thinking") || lower.contains("redacted_thinking")))
            || (lower.contains("signature") && lower.contains("thinking block"))
            || (lower.contains("invalid") && lower.contains("data") && lower.contains("redacted_thinking"))
            || (lower.contains("thinking") && lower.contains("cannot be modified"))
    }

    public static func isAnthropicUnsupportedThinkingConfigError(statusCode: Int, responseBody: Data) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        guard !isAnthropicThinkingSignatureError(statusCode: statusCode, responseBody: responseBody) else { return false }
        let lower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        return lower.contains("thinking")
            || lower.contains("output_config")
            || (lower.contains("effort") && (
                lower.contains("not supported")
                || lower.contains("invalid")
                || lower.contains("extra inputs")
                || lower.contains("unrecognized")
                || lower.contains("unknown")
            ))
    }

    public static func reasoningEffortPayload(
        for profile: EngineProfile,
        modelOverride: String? = nil,
        effortOverride: ReasoningEffort? = nil
    ) -> [String: Any] {
        let model = modelOverride ?? profile.model
        guard supportsOpenAIReasoningEffort(model: model, baseURL: profile.baseURL) else {
            return [:]
        }
        let resolvedEffort: ReasoningEffort
        if let effortOverride {
            let supported = EngineProfile.defaultSupportedEffortLevels(for: model)
            resolvedEffort = effortOverride.clamped(to: supported)
        } else if let modelOverride, modelOverride != profile.model {
            let overrideSupported = EngineProfile.defaultSupportedEffortLevels(for: modelOverride)
            resolvedEffort = profile.reasoningEffort.clamped(to: overrideSupported)
        } else {
            resolvedEffort = profile.effectiveReasoningEffort
        }
        if resolvedEffort == .none {
            let slug = model.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .split(separator: "/")
                .last
                .map(String.init) ?? model.lowercased()
            // Hybrid-thinking models (Qwen3/Qwen4/QwQ, GPT-5.1+) enable thinking by default when
            // `reasoning_effort` is omitted, so `.none` / Instant must explicitly send `"none"`.
            let explicitNonePrefixes = ["qwen3", "qwen4", "qwq", "gpt-5.1", "gpt-5.2", "gpt-5.3", "gpt-5.4"]
            if explicitNonePrefixes.contains(where: { slug.hasPrefix($0) }) {
                return ["reasoning_effort": "none"]
            }
            return [:]
        }
        guard let effortValue = resolvedEffort.openAIReasoningEffortValue else {
            return [:]
        }
        return ["reasoning_effort": effortValue]
    }

    public static func anthropicThinkingPayload(
        for effort: ReasoningEffort,
        maxTokens: Int = 1200
    ) -> [String: Any] {
        guard let budget = effort.anthropicThinkingBudgetTokens else {
            return ["max_tokens": maxTokens]
        }
        let effectiveMaxTokens = max(maxTokens, budget + 1200)
        return [
            "max_tokens": effectiveMaxTokens,
            "thinking": [
                "type": "enabled",
                "budget_tokens": budget
            ]
        ]
    }

    public static func anthropicThinkingPayload(
        for profile: EngineProfile,
        maxTokens: Int = 1200,
        effortOverride: ReasoningEffort? = nil
    ) -> [String: Any] {
        let mode = anthropicThinkingMode(for: profile.model)
        switch mode {
        case .unsupported:
            return ["max_tokens": maxTokens]
        case .legacyBudget:
            return anthropicThinkingPayload(for: effortOverride ?? profile.effectiveReasoningEffort, maxTokens: maxTokens)
        case .adaptive:
            let effort = effortOverride ?? profile.effectiveReasoningEffort
            let supportsXHigh = supportsAnthropicXHighEffort(model: profile.model)
            let effortValue = effort.anthropicAdaptiveEffortValue(supportsXHigh: supportsXHigh)
            if effort == .none {
                if anthropicAdaptiveThinkingEnabledByDefault(model: profile.model) {
                    // Claude 5.5 / Opus 5.5 / Fable reject `thinking: {type: "disabled"}` with HTTP 400;
                    // use adaptive thinking at the lowest effort (`low`) with a safe token ceiling.
                    return [
                        "max_tokens": max(maxTokens, effort.anthropicAdaptiveMaxTokens),
                        "thinking": ["type": "adaptive"],
                        "output_config": ["effort": "low"]
                    ]
                }
                // Claude 4.6 / 4.7 / 4.8 run with thinking off when `thinking` is omitted.
                return [
                    "max_tokens": maxTokens,
                    "output_config": ["effort": "low"]
                ]
            }
            return [
                "max_tokens": max(maxTokens, effort.anthropicAdaptiveMaxTokens),
                "thinking": ["type": "adaptive"],
                "output_config": ["effort": effortValue]
            ]
        }
    }

    public static func formatAttachedFileBlock(for attachment: ComposerAttachment) -> String {
        let escapedName = attachment.displayName
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        if let preview = attachment.textPreview {
            var body = preview
            if attachment.byteCount > preview.utf8.count {
                body += "\n[Truncated at 16 KB of \(attachment.formattedByteCount)]"
            }
            return "<attached_file name=\"\(escapedName)\">\n\(body)\n</attached_file>"
        }
        let pathSuffix = attachment.fileURL.map { ", path: \($0.path)" } ?? ""
        return "<attached_file name=\"\(escapedName)\">[Binary file: \(attachment.mimeType), \(attachment.formattedByteCount)\(pathSuffix)]</attached_file>"
    }

    /// Projects the desktop cursor coordinate into picture pixel coordinates matching `Display: WxH`.
    public static func pictureCursorPoint(for frame: CapturedFrame) -> CGPoint {
        let viewportSize = frame.primaryViewportSize
        let bounds = frame.displayBounds
        guard bounds.width > 0, bounds.height > 0, viewportSize.width > 0, viewportSize.height > 0 else {
            return frame.cursorLocation
        }
        let normX = (frame.cursorLocation.x - bounds.minX) / bounds.width
        let normY = (frame.cursorLocation.y - bounds.minY) / bounds.height
        let clampedX = min(max(normX, 0), 1) * viewportSize.width
        let clampedY = min(max(normY, 0), 1) * viewportSize.height
        return CGPoint(x: clampedX.rounded(), y: clampedY.rounded())
    }

    public static func buildOpenAIUserContentBlocks(
        for input: ConversationStepInput,
        coordinateSpace: ModelCapabilityEmulator.ModelCoordinateSpace = .pixels,
        omitImage: Bool = false
    ) -> [[String: Any]] {
        let viewportSize = input.frame.primaryViewportSize
        let cursorPic = pictureCursorPoint(for: input.frame)
        var contentBlocks: [[String: Any]] = []
        var textHeader = ""
        if let prompt = input.userPrompt, !prompt.isEmpty {
            textHeader += "User request: \(prompt)\n\n"
        }
        let imageAttachmentNames = input.attachments
            .filter { $0.kind == .image && $0.imageJPEGData != nil }
            .map(\.displayName)
        if !imageAttachmentNames.isEmpty {
            textHeader += "Attached images (following the live screenshot): \(imageAttachmentNames.joined(separator: ", "))\n\n"
        }
        if coordinateSpace == .norm1000 {
            let cx = viewportSize.width > 0 ? Int((cursorPic.x / viewportSize.width * 1000.0).rounded()) : 500
            let cy = viewportSize.height > 0 ? Int((cursorPic.y / viewportSize.height * 1000.0).rounded()) : 500
            textHeader += """
            Display: 0..1000 normalized grid | Cursor: (\(cx), \(cy))
            Accessibility context (use element_id #N or pass target_text when clicking):
            \(input.accessibilityText)
            """
        } else {
            textHeader += """
            Display: \(Int(viewportSize.width))x\(Int(viewportSize.height)) | Cursor: (\(Int(cursorPic.x)), \(Int(cursorPic.y)))
            Accessibility context (all center=(x,y) coordinates are already in picture pixels 0..\(Int(viewportSize.width)), 0..\(Int(viewportSize.height))):
            \(input.accessibilityText)
            """
        }
        if !input.dynamicContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textHeader += "\n\n\(input.dynamicContext)"
        }
        let imageDetail = max(viewportSize.width, viewportSize.height) > 1280 ? "high" : "auto"
        contentBlocks.append(["type": "text", "text": textHeader])
        if !omitImage {
            contentBlocks.append([
                "type": "image_url",
                "image_url": [
                    "url": "data:image/jpeg;base64,\(input.frame.base64JPEG)",
                    "detail": imageDetail
                ]
            ])
        }
        for attachment in input.attachments {
            if attachment.kind == .image, let base64 = attachment.base64JPEG, !base64.isEmpty {
                contentBlocks.append([
                    "type": "image_url",
                    "image_url": [
                        "url": "data:image/jpeg;base64,\(base64)",
                        "detail": "high"
                    ]
                ])
            } else {
                contentBlocks.append([
                    "type": "text",
                    "text": formatAttachedFileBlock(for: attachment)
                ])
            }
        }
        return contentBlocks
    }

    public static func buildAnthropicUserContentBlocks(
        for input: ConversationStepInput,
        omitImage: Bool = false
    ) -> [[String: Any]] {
        var userBlocks: [[String: Any]] = []
        for fb in input.toolFeedback {
            userBlocks.append([
                "type": "tool_result",
                "tool_use_id": fb.callID,
                "content": fb.result
            ])
        }

        var textHeader = ""
        if let prompt = input.userPrompt, !prompt.isEmpty {
            textHeader += "User request: \(prompt)\n\n"
        }
        let imageAttachmentNames = input.attachments
            .filter { $0.kind == .image && $0.imageJPEGData != nil }
            .map(\.displayName)
        if !imageAttachmentNames.isEmpty {
            textHeader += "Attached images (following the live screenshot): \(imageAttachmentNames.joined(separator: ", "))\n\n"
        }
        let viewportSize = input.frame.primaryViewportSize
        let cursorPic = pictureCursorPoint(for: input.frame)
        textHeader += "Display: \(Int(viewportSize.width))x\(Int(viewportSize.height)) | Cursor: (\(Int(cursorPic.x)), \(Int(cursorPic.y)))\n\(input.accessibilityText)"
        if !input.dynamicContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textHeader += "\n\n\(input.dynamicContext)"
        }
        userBlocks.append(["type": "text", "text": textHeader])
        if !omitImage {
            userBlocks.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/jpeg",
                    "data": input.frame.base64JPEG
                ]
            ])
        }
        for attachment in input.attachments {
            if attachment.kind == .image, let base64 = attachment.base64JPEG, !base64.isEmpty {
                userBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": base64
                    ]
                ])
            } else {
                userBlocks.append([
                    "type": "text",
                    "text": formatAttachedFileBlock(for: attachment)
                ])
            }
        }
        return userBlocks
    }

    /// Unwraps OpenRouter (`error.metadata.raw` / `provider_name`), OpenAI, and Anthropic JSON
    /// error envelopes into a concise single-line user-facing message.
    public static func extractProviderErrorMessage(from data: Data, statusCode: Int, model: String) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any] {
            let meta = err["metadata"] as? [String: Any]
            let providerName = (meta?["provider_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var detail = (err["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let raw = meta?["raw"] as? String, !raw.isEmpty {
                if let rawData = raw.data(using: .utf8),
                   let rawJSON = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
                   let nestedErr = rawJSON["error"] as? [String: Any],
                   let nestedMsg = nestedErr["message"] as? String, !nestedMsg.isEmpty {
                    detail = nestedMsg
                } else {
                    detail = raw
                }
            }
            if !detail.isEmpty {
                let prefix = providerName.map { "HTTP \(statusCode) (\($0) · \(model))" } ?? "HTTP \(statusCode) (\(model))"
                var suffix = ""
                if let resetHint = ModelCapabilityEmulator.formatQuotaResetHint(from: data) {
                    suffix = " (\(resetHint) — switch to a local model or another provider)"
                } else if ModelCapabilityEmulator.isAccountWideQuotaExhausted(statusCode: statusCode, responseBody: data) {
                    suffix = " (switch to a local model or another provider)"
                }
                return "\(prefix): \(String(detail.prefix(240)))\(suffix)"
            }
        }
        let fallback = (String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "HTTP \(statusCode) (\(model)): \(String(fallback.prefix(240)))"
    }

    public static func buildAnthropicMessagesRequest(
        profile: EngineProfile,
        apiKey: String,
        systemPrompt: String,
        messages: [[String: Any]],
        omitThinking: Bool = false,
        effortOverride: ReasoningEffort? = nil,
        includeAnnotationTools: Bool = false
    ) throws -> URLRequest {
        let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointString = base.hasSuffix("/messages") ? base : "\(base)/messages"
        guard let url = URL(string: endpointString) else {
            throw SkydiveError.invalidConfiguration("Invalid Anthropic URL: \(endpointString)")
        }

        var tools = SkydiveToolSchemas.anthropicTools(includeAnnotationTools: includeAnnotationTools)
        if !tools.isEmpty {
            var lastTool = tools[tools.count - 1]
            lastTool["cache_control"] = ["type": "ephemeral"]
            tools[tools.count - 1] = lastTool
        }

        // Attach a rolling ephemeral cache breakpoint to the previous user turn so multi-turn
        // Anthropic conversations hit 85–95% prompt cache across system + tools + prior history.
        var cachedMessages = messages
        let userIndices = cachedMessages.indices.filter { (cachedMessages[$0]["role"] as? String) == "user" }
        if userIndices.count >= 2 {
            let prevUserIdx = userIndices[userIndices.count - 2]
            if var blocks = cachedMessages[prevUserIdx]["content"] as? [[String: Any]], !blocks.isEmpty {
                var lastBlock = blocks[blocks.count - 1]
                lastBlock["cache_control"] = ["type": "ephemeral"]
                blocks[blocks.count - 1] = lastBlock
                cachedMessages[prevUserIdx]["content"] = blocks
            }
        }

        let systemBlocks: [[String: Any]] = [[
            "type": "text",
            "text": systemPrompt,
            "cache_control": ["type": "ephemeral"]
        ]]

        var body: [String: Any] = [
            "model": profile.model,
            "system": systemBlocks,
            "tools": tools,
            "messages": cachedMessages
        ]
        if omitThinking {
            if anthropicAdaptiveThinkingEnabledByDefault(model: profile.model) {
                let effort = effortOverride ?? profile.effectiveReasoningEffort
                body["max_tokens"] = max(4096, effort.anthropicAdaptiveMaxTokens)
            } else {
                body["max_tokens"] = 4096
            }
        } else {
            for (key, value) in anthropicThinkingPayload(for: profile, maxTokens: 4096, effortOverride: effortOverride) {
                body[key] = value
            }
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    public static func buildOpenAIChatRequest(
        profile: EngineProfile,
        apiKey: String,
        messages: [[String: Any]],
        modelOverride: String? = nil,
        omitReasoningEffort: Bool = false,
        omitTools: Bool = false,
        effortOverride: ReasoningEffort? = nil,
        promptCacheKey: String? = nil,
        includeAnnotationTools: Bool = false
    ) throws -> URLRequest {
        let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let endpointString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointString) else {
            throw SkydiveError.invalidConfiguration("Invalid endpoint URL: \(endpointString)")
        }

        let model = modelOverride ?? profile.model
        var body: [String: Any] = [
            "model": model,
            "messages": messages
        ]
        if let promptCacheKey, !promptCacheKey.isEmpty,
           base.lowercased().contains("api.openai.com") {
            body["prompt_cache_key"] = promptCacheKey
        }
        if !omitTools {
            body["tools"] = SkydiveToolSchemas.openAITools(forRealtime: false, includeAnnotationTools: includeAnnotationTools)
            body["tool_choice"] = "auto"
        }
        if !omitReasoningEffort {
            for (key, value) in reasoningEffortPayload(for: profile, modelOverride: model, effortOverride: effortOverride) {
                body[key] = value
            }
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        if base.lowercased().contains("openrouter.ai") {
            request.setValue("https://skydive.local", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("Skydive", forHTTPHeaderField: "X-Title")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Parses numeric `Retry-After` seconds from an HTTP response and clamps into `[1_000, 8_000]` ms.
    public static func retryDelayMilliseconds(from response: HTTPURLResponse, defaultMs: Int = 1200) -> Int {
        let clampedDefault = max(0, defaultMs)
        guard let rawHeader = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHeader.isEmpty,
              let seconds = Double(rawHeader),
              seconds.isFinite,
              seconds > 0 else {
            return clampedDefault
        }
        let ms = Int((seconds * 1000.0).rounded())
        return min(8_000, max(1_000, ms))
    }

    /// Executes an OpenAI-compatible Chat Completions request with SSE streaming (`stream: true`)
    /// when `onTextDelta` is supplied, streaming visible assistant text live while preserving full
    /// compatibility with non-streaming JSON servers and error/retry pipelines.
    private func performOpenAIRequest(
        _ request: URLRequest,
        onTextDelta: (@Sendable (String) -> Void)?,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let wantsStreaming = (onTextDelta != nil || onLine != nil)
        guard wantsStreaming,
              let originalBody = request.httpBody,
              var jsonObj = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any] else {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw SkydiveError.wire("Non-HTTP response from \(request.url?.absoluteString ?? profile.baseURL)")
            }
            return (data, http)
        }

        jsonObj["stream"] = true
        var streamReq = request
        streamReq.httpBody = try JSONSerialization.data(withJSONObject: jsonObj, options: [.sortedKeys])
        streamReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: streamReq)
        guard let http = response as? HTTPURLResponse else {
            throw SkydiveError.wire("Non-HTTP response from \(streamReq.url?.absoluteString ?? profile.baseURL)")
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let shouldReadRawBody = !(200...299).contains(http.statusCode) || contentType.contains("application/json")
        if shouldReadRawBody {
            var collected = Data()
            for try await byte in bytes {
                collected.append(byte)
            }
            return (collected, http)
        }

        var accumulator = OpenAISSEStreamAccumulator()
        var lineSplitter = StreamingLineSplitter()
        var fallbackRaw = ""
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            if !accumulator.sawSSEEvent {
                fallbackRaw += line + "\n"
            }
            if let visibleDelta = accumulator.ingest(line: line), !visibleDelta.isEmpty {
                onTextDelta?(visibleDelta)
                if let onLine {
                    for completedLine in lineSplitter.append(visibleDelta) {
                        onLine(completedLine)
                    }
                }
            }
        }
        if let onLine {
            for trailing in lineSplitter.finish() {
                onLine(trailing)
            }
        }
        if accumulator.sawSSEEvent {
            return (try accumulator.synthesizeChatCompletionJSONData(), http)
        }
        return (Data(fallbackRaw.utf8), http)
    }

    public static func parseOpenAIChatCompletionResponse(
        data: Data,
        pictureSize: CGSize,
        latencyMs: Double = 0,
        effectiveModel: String = "",
        coordinateSpace: ModelCapabilityEmulator.ModelCoordinateSpace = .pixels
    ) throws -> (response: ModelTurnResponse, rawMessage: [String: Any]) {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              var message = first["message"] as? [String: Any] else {
            throw SkydiveError.wire("Malformed chat completion JSON response.")
        }

        if message["role"] == nil {
            message["role"] = "assistant"
        }

        let rawAssistantText = extractMessageText(from: message["content"])
        let (assistantText, extractedThink) = splitInlineThinkBlocks(from: rawAssistantText)
        let explicitReasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String)
        let reasoningText: String? = {
            let parts = [explicitReasoning, extractedThink]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }()

        var proposedCalls: [ProposedToolCall] = []
        var unparsedCalls: [UnparsedToolCall] = []
        if let rawCalls = message["tool_calls"] as? [[String: Any]] {
            for call in rawCalls {
                let callID = (call["id"] as? String) ?? UUID().uuidString
                guard let fn = call["function"] as? [String: Any],
                      let name = fn["name"] as? String else {
                    unparsedCalls.append(UnparsedToolCall(id: callID, name: "unknown", error: "Missing function object or name"))
                    continue
                }
                let (argDict, rawArgStr) = decodeToolArguments(fn["arguments"])
                if let rawAction = parseToolCallCompatible(name: name, arguments: argDict, pictureSize: pictureSize) {
                    let action: DesktopAction = (coordinateSpace == .norm1000)
                        ? ModelCapabilityEmulator.convertFromNorm1000(action: rawAction, pictureSize: pictureSize)
                        : ModelCapabilityEmulator.adaptNormalizedCoordinates(action: rawAction, pictureSize: pictureSize)
                    proposedCalls.append(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: rawArgStr))
                } else {
                    unparsedCalls.append(UnparsedToolCall(
                        id: callID,
                        name: name,
                        error: "Could not parse tool '\(name)' with arguments: \(rawArgStr.prefix(200))"
                    ))
                }
            }
        }

        let inlineActions: [DesktopAction] = (proposedCalls.isEmpty && unparsedCalls.isEmpty)
            ? extractInlineActions(from: assistantText, pictureSize: pictureSize).map {
                (coordinateSpace == .norm1000)
                    ? ModelCapabilityEmulator.convertFromNorm1000(action: $0, pictureSize: pictureSize)
                    : ModelCapabilityEmulator.adaptNormalizedCoordinates(action: $0, pictureSize: pictureSize)
            }
            : []
        let usage = json["usage"] as? [String: Any]
        let inTok = (usage?["prompt_tokens"] as? Int) ?? 0
        let outTok = (usage?["completion_tokens"] as? Int) ?? 0
        let promptDetails = usage?["prompt_tokens_details"] as? [String: Any]
        let cachedTok = (promptDetails?["cached_tokens"] as? Int)
            ?? (usage?["cached_tokens"] as? Int)
            ?? 0
        let responseModel = (json["model"] as? String) ?? effectiveModel

        let turn = ModelTurnResponse(
            assistantText: assistantText,
            reasoningText: reasoningText,
            toolCalls: proposedCalls,
            inlineActions: inlineActions,
            unparsedToolCalls: unparsedCalls,
            effectiveModel: responseModel,
            inputTokens: inTok,
            outputTokens: outTok,
            cachedTokens: cachedTok,
            latencyMs: latencyMs
        )
        return (turn, message)
    }

    /// Strips older base64 image blocks from earlier user turns so multi-turn computer-use
    /// sessions keep only the latest live frame (retaining full text & tool-call history).
    public static func pruneHistoricalImages(
        in messages: inout [[String: Any]],
        imageBlockType: String,
        maxRetainedImageTurns: Int = 0
    ) {
        ConversationHistoryManager.pruneHistoricalImages(
            in: &messages,
            imageBlockType: imageBlockType,
            maxRetainedImageTurns: maxRetainedImageTurns
        )
    }

    /// Freefall-style 8->4 chunked rolling pool: Turns 1..8 are 100% append-only (0 prefix mutations
    /// -> maximum KV-cache & Prompt-Cache hit rate). On Turn 9, evicts the oldest batch down to 4 images
    /// in one shot so Turns 10..13 again preserve an immutable prefix for long 30-50 turn tasks.
    private func pruneOldOpenAIImages() {
        ConversationHistoryManager.pruneHistoricalImages(
            in: &openAIMessages,
            imageBlockType: "image_url",
            maxRetainedImageTurns: 8,
            evictDownTo: 4
        )
    }

    @discardableResult
    private func pruneOldAnthropicImages() -> Int? {
        ConversationHistoryManager.pruneHistoricalImages(
            in: &anthropicMessages,
            imageBlockType: "image",
            maxRetainedImageTurns: 8,
            evictDownTo: 4
        )
    }

    // MARK: - Anthropic Messages API Vision + Tools

    private func sendAnthropicTurn(
        systemPrompt: String,
        input: ConversationStepInput,
        effortOverride: ReasoningEffort? = nil,
        omitImage: Bool = false,
        includeAnnotationTools: Bool = false
    ) async throws -> ModelTurnResponse {
        let startTs = SessionTimestamp()
        let viewportSize = input.frame.primaryViewportSize

        let anthropicWireThinking = !omitAnthropicThinkingConfig
            && Self.supportsAnthropicExtendedThinking(model: profile.model)
        var effectiveSystemPrompt = systemPrompt
        let effectiveEffort = effortOverride ?? profile.effectiveReasoningEffort
        if let emulatedReasoning = ModelCapabilityEmulator.reasoningEffortGuidance(
            for: effectiveEffort,
            wireSupported: anthropicWireThinking
        ) {
            effectiveSystemPrompt += "\n\n" + emulatedReasoning
        }

        let earliestPrunedIndex = pruneOldAnthropicImages()
        let didTrimFront = ConversationHistoryManager.trimAnthropicHistory(&anthropicMessages, maxMessages: 80)
        let systemChanged = (lastAnthropicSystemPrompt != nil && lastAnthropicSystemPrompt != effectiveSystemPrompt)

        // On Claude 5.x models with preserved-thinking prefix binding (`claude-sonnet-5-5`,
        // `claude-haiku-5-5`, `claude-opus-5-5`, `claude-fable-*`), changing `system` (dynamic
        // `<turn_metadata>` / running apps) or mutating an earlier user turn (screenshot pruning /
        // history trimming) invalidates the cryptographic `signature` of every subsequent
        // `thinking` / `redacted_thinking` block. Proactively strip only the invalidated thinking
        // blocks while preserving all `text` and `tool_use` blocks intact.
        if Self.usesAnthropicPrefixBoundThinking(model: profile.model), !anthropicMessages.isEmpty {
            let invalidatedFrom: Int? = {
                if didTrimFront || systemChanged {
                    return 0
                }
                if let prunedIdx = earliestPrunedIndex {
                    return prunedIdx + 1
                }
                return nil
            }()
            if let fromIndex = invalidatedFrom {
                ConversationHistoryManager.stripAnthropicThinkingBlocks(in: &anthropicMessages, fromIndex: fromIndex)
            }
        }

        let deferredSnapshot = pendingAnthropicToolResults
        let mergedFeedback = ConversationHistoryManager.resolvedAnthropicToolFeedback(
            in: anthropicMessages,
            deferredFeedback: deferredSnapshot,
            incomingFeedback: input.toolFeedback
        )
        let effectiveInput = ConversationStepInput(
            userPrompt: input.userPrompt,
            frame: input.frame,
            accessibilityText: input.accessibilityText,
            toolFeedback: mergedFeedback,
            attachments: input.attachments
        )

        let userBlocks = Self.buildAnthropicUserContentBlocks(for: effectiveInput, omitImage: omitImage)
        let anthropicRollback = anthropicMessages.count
        anthropicMessages.append(["role": "user", "content": userBlocks])

        // Guaranteed rollback on ANY error or cancellation (preserves deferred tool results too).
        var committed = false
        defer {
            if !committed {
                if anthropicMessages.count > anthropicRollback {
                    anthropicMessages.removeSubrange(anthropicRollback..<anthropicMessages.count)
                }
                pendingAnthropicToolResults = deferredSnapshot
            }
        }
        pendingAnthropicToolResults.removeAll()

        let request = try Self.buildAnthropicMessagesRequest(
            profile: profile,
            apiKey: apiKey,
            systemPrompt: effectiveSystemPrompt,
            messages: anthropicMessages,
            omitThinking: omitAnthropicThinkingConfig,
            effortOverride: effortOverride,
            includeAnnotationTools: includeAnnotationTools
        )
        var (data, response) = try await session.data(for: request)
        var http = response as? HTTPURLResponse

        if let status = http?.statusCode, [429, 502, 503].contains(status) {
            let delayMs = http.map { Self.retryDelayMilliseconds(from: $0, defaultMs: 1200) } ?? 1200
            try await Task.sleep(for: .milliseconds(delayMs))
            let (retryData, retryResponse) = try await session.data(for: request)
            data = retryData
            http = retryResponse as? HTTPURLResponse
        }

        // Recovery 1: Invalid thinking-block `signature` / prefix-binding mismatch (400/422) —
        // permanently strip stale `thinking` / `redacted_thinking` blocks from history and retry.
        // On legacy budget models (`type: "enabled"`), also omit top-level `thinking` on this turn
        // because legacy extended thinking forbids tool-result replay without a preceding thinking block.
        if let status = http?.statusCode,
           Self.isAnthropicThinkingSignatureError(statusCode: status, responseBody: data) {
            let stripped = ConversationHistoryManager.stripAnthropicThinkingBlocks(in: &anthropicMessages, fromIndex: 0)
            if stripped > 0 {
                let retryOmitThinking = omitAnthropicThinkingConfig
                    || Self.anthropicThinkingMode(for: profile.model) == .legacyBudget
                let cleanedReq = try Self.buildAnthropicMessagesRequest(
                    profile: profile,
                    apiKey: apiKey,
                    systemPrompt: effectiveSystemPrompt,
                    messages: anthropicMessages,
                    omitThinking: retryOmitThinking
                )
                let (retryData, retryResponse) = try await session.data(for: cleanedReq)
                data = retryData
                http = retryResponse as? HTTPURLResponse
            }
        }

        // Recovery 2: Endpoint/model rejects `thinking` or `output_config.effort` parameters (400/422) —
        // retry without thinking config and remember the fallback on success so subsequent turns stay fast.
        if let status = http?.statusCode,
           !omitAnthropicThinkingConfig,
           Self.isAnthropicUnsupportedThinkingConfigError(statusCode: status, responseBody: data) {
            let noThinkReq = try Self.buildAnthropicMessagesRequest(
                profile: profile,
                apiKey: apiKey,
                systemPrompt: effectiveSystemPrompt,
                messages: anthropicMessages,
                omitThinking: true,
                effortOverride: effortOverride
            )
            let (retryData, retryResponse) = try await session.data(for: noThinkReq)
            data = retryData
            http = retryResponse as? HTTPURLResponse
            if let retryStatus = http?.statusCode, (200...299).contains(retryStatus) {
                omitAnthropicThinkingConfig = true
            } else if let retryStatus = http?.statusCode,
                      Self.isAnthropicThinkingSignatureError(statusCode: retryStatus, responseBody: data) {
                let stripped = ConversationHistoryManager.stripAnthropicThinkingBlocks(in: &anthropicMessages, fromIndex: 0)
                if stripped > 0 {
                    let finalReq = try Self.buildAnthropicMessagesRequest(
                        profile: profile,
                        apiKey: apiKey,
                        systemPrompt: effectiveSystemPrompt,
                        messages: anthropicMessages,
                        omitThinking: true,
                        effortOverride: effortOverride
                    )
                    let (finalData, finalResponse) = try await session.data(for: finalReq)
                    data = finalData
                    http = finalResponse as? HTTPURLResponse
                    if let finalStatus = http?.statusCode, (200...299).contains(finalStatus) {
                        omitAnthropicThinkingConfig = true
                    }
                }
            }
        }

        guard let http, (200...299).contains(http.statusCode) else {
            let status = http?.statusCode ?? 0
            let friendly = Self.extractProviderErrorMessage(from: data, statusCode: status, model: profile.model)
            throw SkydiveError.providerError(friendly)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            throw SkydiveError.wire("Malformed Anthropic response.")
        }

        let sanitizedContent = ConversationHistoryManager.sanitizeStoredAnthropicAssistantBlocks(content)
        anthropicMessages.append(["role": "assistant", "content": sanitizedContent])
        lastAnthropicSystemPrompt = effectiveSystemPrompt
        committed = true

        var textParts: [String] = []
        var thinkingParts: [String] = []
        var proposedCalls: [ProposedToolCall] = []
        var unparsedCalls: [UnparsedToolCall] = []

        for block in content {
            let bType = block["type"] as? String
            if bType == "text", let t = block["text"] as? String {
                textParts.append(t)
            } else if bType == "thinking", let t = block["thinking"] as? String {
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    thinkingParts.append(trimmed)
                }
            } else if bType == "tool_use",
                      let callID = block["id"] as? String,
                      let name = block["name"] as? String,
                      let inputDict = block["input"] as? [String: Any] {
                let rawData = try? JSONSerialization.data(withJSONObject: inputDict)
                let rawStr = rawData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                if let rawAction = Self.parseToolCallCompatible(name: name, arguments: inputDict, pictureSize: viewportSize) {
                    let action = ModelCapabilityEmulator.adaptNormalizedCoordinates(action: rawAction, pictureSize: viewportSize)
                    proposedCalls.append(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: rawStr))
                } else {
                    unparsedCalls.append(UnparsedToolCall(id: callID, name: name, error: "Could not parse tool '\(name)'"))
                }
            }
        }

        let fullText = textParts.joined(separator: "\n")
        let inlineActions: [DesktopAction] = (proposedCalls.isEmpty && unparsedCalls.isEmpty)
            ? Self.extractInlineActions(from: fullText, pictureSize: viewportSize).map {
                ModelCapabilityEmulator.adaptNormalizedCoordinates(action: $0, pictureSize: viewportSize)
            }
            : []
        let usage = json["usage"] as? [String: Any]
        let inTok = (usage?["input_tokens"] as? Int) ?? 0
        let outTok = (usage?["output_tokens"] as? Int) ?? 0
        let cachedTok = (usage?["cache_read_input_tokens"] as? Int) ?? 0

        return ModelTurnResponse(
            assistantText: fullText,
            reasoningText: thinkingParts.isEmpty ? nil : thinkingParts.joined(separator: "\n"),
            toolCalls: proposedCalls,
            inlineActions: inlineActions,
            unparsedToolCalls: unparsedCalls,
            effectiveModel: profile.model,
            inputTokens: inTok,
            outputTokens: outTok,
            cachedTokens: cachedTok,
            latencyMs: startTs.elapsedMilliseconds(to: SessionTimestamp())
        )
    }

    // MARK: - Tool & Inline DSL Parsing Helpers

    public static func parseToolCallCompatible(
        name: String,
        arguments: [String: Any],
        pictureSize: CGSize
    ) -> DesktopAction? {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normalizedName == "list_windows" {
            return .listWindows
        }

        if normalizedName == "select_window" {
            if let wid = (arguments["window_id"] as? Int) ?? (arguments["window_id"] as? NSNumber)?.intValue, wid > 0 {
                return .selectWindow(windowID: UInt32(wid))
            }
            return nil
        }

        if normalizedName == "capture_scope" {
            let scope = ((arguments["scope"] as? String) ?? "window").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return .captureScope(desktop: scope == "desktop" || scope == "full" || scope == "screen")
        }

        if normalizedName == "list_menus" {
            return .listMenus
        }

        if normalizedName == "set_value" {
            if let eid = (arguments["element_id"] as? Int) ?? (arguments["element_id"] as? NSNumber)?.intValue,
               let val = arguments["value"] as? String {
                return .setValue(elementID: eid, value: val)
            }
            return nil
        }

        if normalizedName == "set_window_frame" {
            if let x = num(arguments["x"]), let y = num(arguments["y"]),
               let w = num(arguments["width"]), let h = num(arguments["height"]) {
                return .setWindowFrame(x: x, y: y, width: w, height: h)
            }
            return nil
        }

        if normalizedName == "click_mouse", (arguments["from_zoom"] as? Bool) == true,
           let x = num(arguments["x"]), let y = num(arguments["y"]) {
            let btnRaw = (arguments["button"] as? String)?.lowercased() ?? "left"
            let btn: MouseButtonKind = btnRaw == "right" ? .right : (btnRaw == "middle" ? .middle : .left)
            let cntRaw = (arguments["click_type"] as? String)?.lowercased() ?? "single"
            let cnt: ClickCountKind = cntRaw == "double" ? .double : (cntRaw == "triple" ? .triple : .single)
            return .clickZoom(button: btn, count: cnt, point: CGPoint(x: x, y: y))
        }

        if normalizedName == "type_into" {
            let targetText = (arguments["target_text"] as? String) ?? (arguments["label"] as? String) ?? ""
            let text = (arguments["text"] as? String) ?? ""
            let submit = (arguments["submit"] as? Bool) ?? false
            var pt: CGPoint? = nil
            if let x = num(arguments["x"]), let y = num(arguments["y"]) {
                pt = CGPoint(x: x, y: y)
            }
            return .typeInto(targetText: targetText, nearPoint: pt, text: text, submit: submit)
        }

        if normalizedName == "invoke_menu" || normalizedName == "menu" {
            let path: [String]
            if let arr = arguments["path"] as? [String] {
                path = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else if let str = arguments["path"] as? String {
                path = str.split(separator: ">").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else {
                path = []
            }
            guard !path.isEmpty else { return nil }
            return .invokeMenu(path: path)
        }

        if normalizedName == "task_complete" || normalizedName == "complete_task" {
            let summary = (arguments["summary"] as? String)
                ?? (arguments["message"] as? String)
                ?? (arguments["result"] as? String)
            return .stop(summary: summary)
        }

        if normalizedName == "draw_on_screen" || normalizedName == "annotate_screen" || normalizedName == "draw" {
            let rawKind = ((arguments["kind"] as? String) ?? (arguments["shape"] as? String) ?? (arguments["type"] as? String) ?? "box")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            if rawKind == "freehand" || rawKind == "pen" {
                var inkArgs = arguments
                inkArgs["tool"] = "pen"
                if let action = DesktopCommandParser.parseToolCall(name: "ink_stroke", arguments: inkArgs, pictureSize: pictureSize) {
                    return action
                }
            }

            if rawKind == "arrow" {
                if let x1 = num(arguments["x1"] ?? arguments["x"] ?? arguments["from_x"]),
                   let y1 = num(arguments["y1"] ?? arguments["y"] ?? arguments["from_y"]),
                   let x2 = num(arguments["x2"] ?? arguments["to_x"]),
                   let y2 = num(arguments["y2"] ?? arguments["to_y"]) {
                    let dx = x2 - x1
                    let dy = y2 - y1
                    let len = hypot(dx, dy)
                    var pts = [CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2)]
                    if len > 8 {
                        let ux = dx / len
                        let uy = dy / len
                        let headLen = min(18.0, max(10.0, len * 0.24))
                        let wing = headLen * 0.52
                        let pLeft = CGPoint(x: x2 - ux * headLen - uy * wing, y: y2 - uy * headLen + ux * wing)
                        let pRight = CGPoint(x: x2 - ux * headLen + uy * wing, y: y2 - uy * headLen - ux * wing)
                        pts.append(contentsOf: [pLeft, CGPoint(x: x2, y: y2), pRight])
                    }
                    return .draw(DesktopDrawing(
                        id: (arguments["id"] as? String) ?? UUID().uuidString,
                        kind: .polyline,
                        points: pts,
                        color: arguments["color"] as? String,
                        fillColor: arguments["fill"] as? String,
                        strokeColor: arguments["stroke"] as? String,
                        width: num(arguments["width"]) ?? 3.5,
                        text: arguments["text"] as? String,
                        pictureSize: pictureSize
                    ))
                }
            }

            // Normalize draw_on_screen shape/x/y/width/height into annotate_screen schema
            var adapted = arguments
            adapted["kind"] = rawKind
            if adapted["x1"] == nil, let x = num(adapted["x"]) {
                adapted["x1"] = x
            }
            if adapted["y1"] == nil, let y = num(adapted["y"]) {
                adapted["y1"] = y
            }
            if rawKind == "circle" {
                if adapted["radius"] == nil, let w = num(adapted["width"]) {
                    adapted["radius"] = max(8.0, w * 0.5)
                }
            } else if adapted["x2"] == nil || adapted["y2"] == nil,
                      let x1 = num(adapted["x1"]),
                      let y1 = num(adapted["y1"]),
                      let w = num(adapted["width"]),
                      let h = num(adapted["height"]) {
                adapted["x2"] = x1 + w
                adapted["y2"] = y1 + h
            }
            return DesktopCommandParser.parseToolCall(name: "annotate_screen", arguments: adapted, pictureSize: pictureSize)
        }

        return DesktopCommandParser.parseToolCall(name: normalizedName, arguments: arguments, pictureSize: pictureSize)
    }

    /// Extracts inline desktop actions from `message.content` when native `tool_calls` were not emitted:
    /// 1. ` ```skydive ... ``` ` fenced DSL blocks (supporting both Skydive line syntax & function calls)
    /// 2. Generic/unlabeled fenced blocks (` ``` ... ``` `, ` ```dsl ... ``` `) containing valid commands
    /// 3. ` ```json ... ``` ` fenced blocks containing `{"name":..., "arguments":...}` or tool arrays
    /// 4. Unambiguous function-call lines (`draw_on_screen(...)`, `click(...)`, `task_complete(...)`)
    ///    or coordinate-bearing DSL lines in mixed prose (without false-matching English sentences).
    /// Separates inline `<think>...</think>` blocks emitted by Qwen/DeepSeek local models
    /// so reasoning appears in Session Inspector rather than polluting the visible reply.
    public static func splitInlineThinkBlocks(from raw: String) -> (visible: String, thinking: String?) {
        guard raw.contains("<think>") else { return (raw, nil) }
        var remaining = raw
        var thinkParts: [String] = []
        while let open = remaining.range(of: "<think>") {
            if let close = remaining.range(of: "</think>", range: open.upperBound..<remaining.endIndex) {
                let inner = String(remaining[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty { thinkParts.append(inner) }
                remaining.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                let inner = String(remaining[open.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty { thinkParts.append(inner) }
                remaining.removeSubrange(open.lowerBound..<remaining.endIndex)
            }
        }
        let cleaned = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned, thinkParts.isEmpty ? nil : thinkParts.joined(separator: "\n"))
    }

    public static func extractInlineActions(from text: String, pictureSize: CGSize) -> [DesktopAction] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var positionedBlocks: [(location: String.Index, actions: [DesktopAction])] = []
        var excludedRanges: [Range<String.Index>] = []

        // 1. Scan all tagged blocks (`<tool_call>`, `<function_call>`, `[TOOL_CALL]`) using linear
        // case-insensitive `String.range(of:)` and record their exact ranges in `excludedRanges`.
        let taggedBlocks = ModelCapabilityEmulator.scanTaggedBlocks(in: trimmed)
        let taggedRanges = taggedBlocks.map(\.fullRange)
        excludedRanges.append(contentsOf: taggedRanges)

        for block in taggedBlocks {
            let taggedSlice = String(trimmed[block.fullRange])
            let payloads = ModelCapabilityEmulator.extractEmulatedToolCallPayloads(from: taggedSlice)
            var blockActions: [DesktopAction] = []
            if !payloads.isEmpty {
                for payload in payloads {
                    if let action = parseToolCallCompatible(name: payload.name, arguments: payload.arguments, pictureSize: pictureSize) {
                        blockActions.append(action)
                    }
                }
            } else if !block.innerPayload.isEmpty {
                blockActions.append(contentsOf: parseJSONToolCallsBlock(block.innerPayload, pictureSize: pictureSize))
            }
            if !blockActions.isEmpty {
                positionedBlocks.append((block.fullRange.lowerBound, blockActions))
            }
        }

        // 2. Scan fenced code blocks, skipping any fence that overlaps or falls inside a tagged block.
        var searchStart = trimmed.startIndex
        while let openRange = trimmed.range(of: "```", range: searchStart..<trimmed.endIndex) {
            if let containingTag = taggedRanges.first(where: { $0.contains(openRange.lowerBound) }) {
                searchStart = containingTag.upperBound
                continue
            }
            guard let closeRange = trimmed.range(of: "```", range: openRange.upperBound..<trimmed.endIndex) else {
                break
            }
            let fenceRange = openRange.lowerBound..<closeRange.upperBound
            searchStart = closeRange.upperBound
            excludedRanges.append(fenceRange)

            if taggedRanges.contains(where: { $0.overlaps(fenceRange) }) {
                continue
            }

            let inner = String(trimmed[openRange.upperBound..<closeRange.lowerBound])
            let firstNewline = inner.firstIndex(of: "\n")
            let langTag = firstNewline.map { String(inner[..<$0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
            let body = firstNewline.map { String(inner[inner.index(after: $0)...]) } ?? inner

            var fenceActions: [DesktopAction] = []
            if langTag == "json" {
                fenceActions.append(contentsOf: parseJSONToolCallsBlock(body, pictureSize: pictureSize))
            } else if langTag == "skydive" || langTag == "dsl" || langTag.isEmpty || langTag == "text" || langTag == "plaintext" {
                for rawLine in body.components(separatedBy: .newlines) {
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { continue }
                    if let fnAction = parseFunctionStyleCall(line, pictureSize: pictureSize) {
                        fenceActions.append(fnAction)
                    } else if let lineAction = DesktopCommandParser.parseSingleLine(line, pictureSize: pictureSize) {
                        fenceActions.append(lineAction)
                    }
                }
            }
            if !fenceActions.isEmpty {
                positionedBlocks.append((fenceRange.lowerBound, fenceActions))
            }
        }

        positionedBlocks.sort { $0.location < $1.location }
        var actions = positionedBlocks.flatMap(\.actions)

        // 3. Sort and merge `excludedRanges` before building `outsideText` so cursor never rewinds.
        excludedRanges.sort { $0.lowerBound < $1.lowerBound }
        var mergedExcluded: [Range<String.Index>] = []
        for range in excludedRanges {
            if let last = mergedExcluded.last, range.lowerBound <= last.upperBound {
                mergedExcluded[mergedExcluded.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                mergedExcluded.append(range)
            }
        }

        var outsideText = ""
        var cursor = trimmed.startIndex
        for range in mergedExcluded {
            if cursor < range.lowerBound {
                outsideText.append(contentsOf: trimmed[cursor..<range.lowerBound])
                outsideText.append("\n")
            }
            if cursor < range.upperBound {
                cursor = range.upperBound
            }
        }
        if cursor < trimmed.endIndex {
            outsideText.append(contentsOf: trimmed[cursor..<trimmed.endIndex])
        }

        for rawLine in outsideText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let fnAction = parseFunctionStyleCall(line, pictureSize: pictureSize) {
                actions.append(fnAction)
            } else if isUnambiguousStandaloneDSLLine(line),
                      let lineAction = DesktopCommandParser.parseSingleLine(line, pictureSize: pictureSize) {
                actions.append(lineAction)
            }
        }

        return actions
    }

    private static func isUnambiguousStandaloneDSLLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.hasPrefix("move") || lower.hasPrefix("scroll") || lower.hasPrefix("drag ") {
            return line.contains(",")
        }
        if lower.hasPrefix("click ") || lower.hasPrefix("doubleclick ") || lower.hasPrefix("tripleclick ") || lower.hasPrefix("rightclick ") {
            return line.contains(",")
        }
        if lower.hasPrefix("circle ") || lower.hasPrefix("box ") || lower.hasPrefix("rect ") || lower.hasPrefix("fill ") || lower.hasPrefix("platter ") || lower.hasPrefix("polyline ") {
            return line.contains(",")
        }
        if lower.hasPrefix("label ") {
            return line.contains(",") && line.contains(":")
        }
        if lower.hasPrefix("hotkey ") || lower.hasPrefix("symbolic_hotkey ") || lower.hasPrefix("clearannotations") || lower.hasPrefix("clear_annotations") {
            return true
        }
        return false
    }

    private static func parseJSONToolCallsBlock(_ raw: String, pictureSize: CGSize) -> [DesktopAction] {
        let cleaned = extractBalancedJSON(from: raw)
        guard let data = cleaned.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let items: [[String: Any]]
        if let dict = parsed as? [String: Any] {
            if let list = dict["tool_calls"] as? [[String: Any]] {
                items = list
            } else {
                items = [dict]
            }
        } else if let arr = parsed as? [[String: Any]] {
            items = arr
        } else {
            return []
        }

        var out: [DesktopAction] = []
        for item in items {
            if let fn = item["function"] as? [String: Any], let name = fn["name"] as? String {
                let (args, _) = decodeToolArguments(fn["arguments"])
                if let action = parseToolCallCompatible(name: name, arguments: args, pictureSize: pictureSize) {
                    out.append(action)
                }
            } else if let name = (item["name"] as? String) ?? (item["tool"] as? String) {
                let rawArgs = item["arguments"] ?? item["args"] ?? item["input"] ?? item
                let (args, _) = decodeToolArguments(rawArgs)
                if let action = parseToolCallCompatible(name: name, arguments: args, pictureSize: pictureSize) {
                    out.append(action)
                }
            }
        }
        return out
    }

    private static func parseFunctionStyleCall(_ line: String, pictureSize: CGSize) -> DesktopAction? {
        // Match `tool_name(key=value, ...)` either alone on a line or embedded after prose
        let pattern = #"([A-Za-z_][A-Za-z0-9_]*)\(([^()\n]*)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let nameRange = Range(match.range(at: 1), in: line),
              let argsRange = Range(match.range(at: 2), in: line) else {
            return nil
        }

        let name = String(line[nameRange])
        let supportedNames: Set<String> = [
            "draw_on_screen", "annotate_screen", "draw",
            "click", "click_mouse", "move", "move_mouse",
            "drag", "drag_mouse", "scroll", "scroll_screen",
            "type_text", "text", "press_key", "press", "hotkey",
            "wait", "sleep", "clear_annotations", "switch_display",
            "memory_note", "task_complete", "complete_task", "finish_task", "stop"
        ]
        guard supportedNames.contains(name.lowercased()) else { return nil }

        let argsRaw = String(line[argsRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        var dict: [String: Any] = [:]

        if argsRaw.hasPrefix("{") && argsRaw.hasSuffix("}"),
           let data = argsRaw.data(using: .utf8),
           let jsonDict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            dict = jsonDict
        } else if !argsRaw.isEmpty {
            let parts = splitKeyValueArguments(argsRaw)
            var positional: [String] = []
            for part in parts {
                if let eq = part.firstIndex(of: "=") {
                    let k = String(part[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let vRaw = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    dict[k] = parseScalarLiteral(vRaw)
                } else {
                    positional.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            if !positional.isEmpty {
                let lowerName = name.lowercased()
                if (lowerName == "click" || lowerName == "click_mouse" || lowerName == "move" || lowerName == "move_mouse"),
                   positional.count >= 2 {
                    dict["x"] = parseScalarLiteral(positional[0])
                    dict["y"] = parseScalarLiteral(positional[1])
                } else if (lowerName == "task_complete" || lowerName == "complete_task" || lowerName == "finish_task" || lowerName == "stop"),
                          let first = positional.first {
                    dict["summary"] = parseScalarLiteral(first)
                } else if (lowerName == "type_text" || lowerName == "text"), let first = positional.first {
                    dict["text"] = parseScalarLiteral(first)
                }
            }
        }

        return parseToolCallCompatible(name: name, arguments: dict, pictureSize: pictureSize)
    }

    private static func splitKeyValueArguments(_ raw: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quoteChar: Character?
        var escaped = false
        var bracketDepth = 0

        for ch in raw {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && quoteChar != nil {
                current.append(ch)
                escaped = true
                continue
            }
            if let q = quoteChar {
                current.append(ch)
                if ch == q { quoteChar = nil }
                continue
            }
            if ch == "\"" || ch == "'" {
                quoteChar = ch
                current.append(ch)
            } else if ch == "[" || ch == "{" {
                bracketDepth += 1
                current.append(ch)
            } else if ch == "]" || ch == "}" {
                bracketDepth = max(0, bracketDepth - 1)
                current.append(ch)
            } else if ch == "," && bracketDepth == 0 {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(current)
        }
        return parts
    }

    private static func parseScalarLiteral(_ raw: String) -> Any {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")),
           trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        if trimmed.lowercased() == "true" { return true }
        if trimmed.lowercased() == "false" { return false }
        if let i = Int(trimmed) { return i }
        if let d = Double(trimmed) { return d }
        if (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) || (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            return obj
        }
        return trimmed
    }

    private static func decodeToolArguments(_ raw: Any?) -> ([String: Any], String) {
        if let dict = raw as? [String: Any] {
            let data = try? JSONSerialization.data(withJSONObject: dict)
            let str = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return (dict, str)
        }
        if let str = raw as? String {
            let cleaned = extractBalancedJSON(from: str)
            if let data = cleaned.data(using: .utf8),
               let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                return (dict, cleaned)
            }
            return ([:], str)
        }
        return ([:], "{}")
    }

    private static func extractMessageText(from content: Any?) -> String {
        if let s = content as? String {
            return s
        }
        if let blocks = content as? [[String: Any]] {
            return blocks.compactMap { block in
                if let text = block["text"] as? String { return text }
                return nil
            }.joined(separator: "\n")
        }
        return ""
    }

    private static func extractBalancedJSON(from text: String) -> String {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = candidate.range(of: "```"),
           let close = candidate.range(of: "```", range: open.upperBound..<candidate.endIndex) {
            let inner = String(candidate[open.upperBound..<close.lowerBound])
            if let nl = inner.firstIndex(of: "\n") {
                let firstLine = String(inner[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if firstLine.isEmpty || firstLine == "json" {
                    candidate = String(inner[inner.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        guard let start = candidate.firstIndex(where: { $0 == "{" || $0 == "[" }) else {
            return candidate
        }
        let openChar = candidate[start]
        let closeChar: Character = openChar == "{" ? "}" : "]"
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < candidate.endIndex {
            let ch = candidate[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == openChar {
                    depth += 1
                } else if ch == closeChar {
                    depth -= 1
                    if depth == 0 {
                        return String(candidate[start...idx])
                    }
                }
            }
            idx = candidate.index(after: idx)
        }
        return candidate
    }

    private static func num(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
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
