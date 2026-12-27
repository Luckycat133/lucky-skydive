import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport

extension VisionTurnClient {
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
}

public static func supportsAnthropicExtendedThinking(model: String) -> Bool {
    let lowerModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let slug = lowerModel.split(separator: "/").last.map(String.init) ?? lowerModel
    if slug.hasPrefix("claude-3.5") || slug.hasPrefix("claude-3-5")
        || slug.hasPrefix("claude-3-opus") || slug.hasPrefix("claude-3-sonnet") || slug.hasPrefix("claude-3-haiku") {
        return false
    }
    return true
}

public static func reasoningEffortPayload(
    for profile: EngineProfile,
    modelOverride: String? = nil
) -> [String: Any] {
    let model = modelOverride ?? profile.model
    guard supportsOpenAIReasoningEffort(model: model, baseURL: profile.baseURL) else {
        return [:]
    }
    let resolvedEffort: ReasoningEffort
    if let modelOverride, modelOverride != profile.model {
        let overrideSupported = EngineProfile.defaultSupportedEffortLevels(for: modelOverride)
        resolvedEffort = profile.reasoningEffort.clamped(to: overrideSupported)
    } else {
        resolvedEffort = profile.effectiveReasoningEffort
    }
    guard let effortValue = resolvedEffort.openAIReasoningEffortValue else {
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
        }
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
    guard supportsAnthropicExtendedThinking(model: profile.model) else {
        return ["max_tokens": maxTokens]
    }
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
                return [
                    "max_tokens": max(maxTokens, effort.anthropicAdaptiveMaxTokens),
                    "thinking": ["type": "adaptive"],
                    "output_config": ["effort": "low"]
                ]
            }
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


public static func buildAnthropicUserContentBlocks(for input: ConversationStepInput) -> [[String: Any]] {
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
    textHeader += "Display: \(Int(viewportSize.width))x\(Int(viewportSize.height))\n\(input.accessibilityText)"
    userBlocks.append(["type": "text", "text": textHeader])
    userBlocks.append([
        "type": "image",
        "source": [
            "type": "base64",
            "media_type": "image/jpeg",
            "data": input.frame.base64JPEG
        ]
    ])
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
            body.removeValue(forKey: "thinking")
            body.removeValue(forKey: "output_config")
        } else {
            for (key, value) in anthropicThinkingPayload(for: profile, maxTokens: 4096, effortOverride: effortOverride) {
                body[key] = value
            }
        }

        var headers: [String: String] = ["anthropic-version": "2023-06-01"]
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            headers["x-api-key"] = trimmedKey
        }
        return try makeJSONHTTPRequest(url: url, body: body, headers: headers)
    }

private func pruneOldAnthropicImages() {
    ConversationHistoryManager.pruneHistoricalImages(in: &anthropicMessages, imageBlockType: "image", maxRetainedImageTurns: 0)
}

// MARK: - Anthropic Messages API Vision + Tools

func sendAnthropicTurn(
    systemPrompt: String,
    input: ConversationStepInput,
    effortOverride: ReasoningEffort? = nil,
    omitImage: Bool = false,
    includeAnnotationTools: Bool = false
) async throws -> ModelTurnResponse {
    let startTs = SessionTimestamp()
    let viewportSize = input.frame.primaryViewportSize

    pruneOldAnthropicImages()
    let trimmedHistory = ConversationHistoryManager.trimAnthropicHistory(&anthropicMessages, maxMessages: 26)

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

    let userBlocks = Self.buildAnthropicUserContentBlocks(for: effectiveInput)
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

    let anthropicWireThinking = Self.supportsAnthropicExtendedThinking(model: profile.model)
    var effectiveSystemPrompt = systemPrompt
    if let emulatedReasoning = ModelCapabilityEmulator.reasoningEffortGuidance(
        for: profile.effectiveReasoningEffort,
        wireSupported: anthropicWireThinking
    ) {
        effectiveSystemPrompt += "\n\n" + emulatedReasoning
    }

    let prefixChanged = trimmedHistory
        || (lastAnthropicSystemPrompt != nil && lastAnthropicSystemPrompt != effectiveSystemPrompt)
    if prefixChanged && Self.usesAnthropicPrefixBoundThinking(model: profile.model) {
        ConversationHistoryManager.stripAnthropicThinkingBlocks(in: &anthropicMessages, fromIndex: 0)
    }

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
        try await Task.sleep(for: .milliseconds(1200))
        let (retryData, retryResponse) = try await session.data(for: request)
        data = retryData
        http = retryResponse as? HTTPURLResponse
    }

    var omitThinkingThisTurn = omitAnthropicThinkingConfig
    if let status = http?.statusCode,
       Self.isAnthropicThinkingSignatureError(statusCode: status, responseBody: data) {
        let stripped = ConversationHistoryManager.stripAnthropicThinkingBlocks(in: &anthropicMessages, fromIndex: 0)
        if stripped > 0 {
            omitThinkingThisTurn = omitThinkingThisTurn || Self.anthropicThinkingMode(for: profile.model) == .legacyBudget
            let cleanedReq = try Self.buildAnthropicMessagesRequest(
                profile: profile,
                apiKey: apiKey,
                systemPrompt: effectiveSystemPrompt,
                messages: anthropicMessages,
                omitThinking: omitThinkingThisTurn,
                effortOverride: effortOverride,
                includeAnnotationTools: includeAnnotationTools
            )
            let (retryData, retryResponse) = try await session.data(for: cleanedReq)
            data = retryData
            http = retryResponse as? HTTPURLResponse
        }
    }

    if let status = http?.statusCode,
       !omitThinkingThisTurn,
       Self.isAnthropicUnsupportedThinkingConfigError(statusCode: status, responseBody: data) {
        let noThinkReq = try Self.buildAnthropicMessagesRequest(
            profile: profile,
            apiKey: apiKey,
            systemPrompt: effectiveSystemPrompt,
            messages: anthropicMessages,
            omitThinking: true,
            effortOverride: effortOverride,
            includeAnnotationTools: includeAnnotationTools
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
                    effortOverride: effortOverride,
                    includeAnnotationTools: includeAnnotationTools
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
            if !t.isEmpty {
                thinkingParts.append(t)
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

}
