import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport

extension VisionTurnClient {
// MARK: - OpenAI-Compatible Chat Completions Vision + Tools

func sendOpenAICompatibleTurn(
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
    var activeModel = resolvedOpenAIModel ?? profile.model

    let wireReasoningSupported = !omitWireReasoningEffort
        && Self.supportsOpenAIReasoningEffort(model: activeModel, baseURL: profile.baseURL)
    var effectiveSystemPrompt = systemPrompt
    if let emulatedReasoning = ModelCapabilityEmulator.reasoningEffortGuidance(
        for: profile.effectiveReasoningEffort,
        wireSupported: wireReasoningSupported
    ) {
        effectiveSystemPrompt += "\n\n" + emulatedReasoning
    }
    if usesPromptToolEmulation {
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

    // Attach prior tool results (using native `role: "tool"` normally, or user-turn text in prompt-tool emulation mode)
    let deferredEmulatedSnapshot = pendingEmulatedToolResults
    var effectiveInput = input
    if usesPromptToolEmulation {
        Self.sanitizeOpenAIHistoryForPromptToolEmulation(&openAIMessages)
        let mergedEmulated = deferredEmulatedSnapshot + input.toolFeedback
        if !mergedEmulated.isEmpty {
            let fbText = ModelCapabilityEmulator.formatToolFeedbackAsUserText(mergedEmulated)
            let combinedPrompt = [fbText, input.userPrompt].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            effectiveInput = ConversationStepInput(
                userPrompt: combinedPrompt,
                frame: input.frame,
                accessibilityText: input.accessibilityText,
                toolFeedback: [],
                attachments: input.attachments
            )
        }
        pendingEmulatedToolResults.removeAll()
    } else {
        for fb in input.toolFeedback {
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
    ConversationHistoryManager.trimOpenAIHistory(&openAIMessages, maxNonSystemMessages: 26)

    let postTrimRollback = openAIMessages.count
    let contentBlocks = Self.buildOpenAIUserContentBlocks(for: effectiveInput)
    openAIMessages.append(["role": "user", "content": contentBlocks])
    if usesTextOnlyFallback {
        ModelCapabilityEmulator.stripOpenAIImagesForTextOnlyModel(&openAIMessages)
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

    let primaryRequest = try Self.buildOpenAIChatRequest(
        profile: profile,
        apiKey: apiKey,
        messages: openAIMessages,
        modelOverride: activeModel,
        omitReasoningEffort: omitWireReasoningEffort,
        omitTools: usesPromptToolEmulation
    )

    var (data, response) = try await session.data(for: primaryRequest)
    guard var http = response as? HTTPURLResponse else {
        throw SkydiveError.wire("Non-HTTP response from \(primaryRequest.url?.absoluteString ?? profile.baseURL)")
    }

    // Single bounded backoff retry on transient upstream rate limits / temporary outages (429/502/503),
    // skipped immediately when the account's daily/billing quota is exhausted.
    let accountQuotaExhausted = ModelCapabilityEmulator.isAccountWideQuotaExhausted(
        statusCode: http.statusCode,
        responseBody: data
    )
    if !accountQuotaExhausted && [429, 502, 503].contains(http.statusCode) {
        try await Task.sleep(for: .milliseconds(1200))
        let (retryData, retryResponse) = try await session.data(for: primaryRequest)
        if let retryHTTP = retryResponse as? HTTPURLResponse {
            data = retryData
            http = retryHTTP
        }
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
            omitTools: usesPromptToolEmulation
        )
        let (retryData, retryResponse) = try await session.data(for: noEffortRequest)
        if let retryHTTP = retryResponse as? HTTPURLResponse {
            data = retryData
            http = retryHTTP
        }
    }

    // Software-emulated tool-calling fallback for models/endpoints that reject native `tools` (400/404/422).
    if !(200...299).contains(http.statusCode),
       !usesPromptToolEmulation,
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
        effectiveModel: activeModel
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
        "claude-sonnet-5", "claude-opus-5", "claude-4", "claude-5"
    ]
    if supportedPrefixes.contains(where: { slug.hasPrefix($0) }) || slug == "deepseek-reasoner" {
        return true
    }
    return slug.contains("gpt-5") || slug.contains("reasoner")
}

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

public static func pictureCursorPoint(for frame: CapturedFrame) -> CGPoint {
    let viewportSize = frame.primaryViewportSize
    guard frame.displayBounds.width > 0, frame.displayBounds.height > 0,
          viewportSize.width > 0, viewportSize.height > 0 else {
        return frame.cursorLocation
    }
    let relativeX = (frame.cursorLocation.x - frame.displayBounds.minX) / frame.displayBounds.width
    let relativeY = (frame.cursorLocation.y - frame.displayBounds.minY) / frame.displayBounds.height
    let clampedX = min(max(relativeX, 0), 1)
    let clampedY = min(max(relativeY, 0), 1)
    return CGPoint(
        x: (clampedX * viewportSize.width).rounded(),
        y: (clampedY * viewportSize.height).rounded()
    )
}

public static func buildOpenAIUserContentBlocks(
    for input: ConversationStepInput,
    omitImage: Bool = false
) -> [[String: Any]] {
    let viewportSize = input.frame.primaryViewportSize
    let pictureCursor = pictureCursorPoint(for: input.frame)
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
    textHeader += """
    Display: \(Int(viewportSize.width))x\(Int(viewportSize.height)) | Cursor: (\(Int(pictureCursor.x)), \(Int(pictureCursor.y)))
    Accessibility context:
    \(input.accessibilityText)
    """
    if !input.dynamicContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        textHeader += "\n\n" + input.dynamicContext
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

    private static func makeJSONHTTPRequest(
        url: URL,
        body: [String: Any],
        headers: [String: String]
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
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

public static func buildOpenAIChatRequest(
    profile: EngineProfile,
    apiKey: String,
    messages: [[String: Any]],
    modelOverride: String? = nil,
    omitReasoningEffort: Bool = false,
    omitTools: Bool = false,
    promptCacheKey: String? = nil
) throws -> URLRequest {
    let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    let endpointString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
    guard let url = URL(string: endpointString) else {
        throw SkydiveError.invalidConfiguration("Invalid endpoint URL: \(endpointString)")
    }

    let model = modelOverride ?? profile.model
    var body: [String: Any] = [
        "model": model,
        "messages": messages,
        "max_tokens": 1200
    ]
    if !omitTools {
        body["tools"] = SkydiveToolSchemas.openAITools(forRealtime: false)
        body["tool_choice"] = "auto"
    }
    if !omitReasoningEffort {
        for (key, value) in reasoningEffortPayload(for: profile, modelOverride: model) {
            body[key] = value
        }
    }
    if let key = promptCacheKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
       base.lowercased().contains("api.openai.com") {
        body["prompt_cache_key"] = key
    }

    var headers: [String: String] = [:]
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedKey.isEmpty {
        headers["Authorization"] = "Bearer \(trimmedKey)"
    }
    if base.lowercased().contains("openrouter.ai") {
        headers["HTTP-Referer"] = "https://skydive.local"
        headers["X-Title"] = "Skydive"
    }
    return try makeJSONHTTPRequest(url: url, body: body, headers: headers)
}

public static func parseOpenAIChatCompletionResponse(
    data: Data,
    pictureSize: CGSize,
    latencyMs: Double = 0,
    effectiveModel: String = ""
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
                let action = ModelCapabilityEmulator.adaptNormalizedCoordinates(action: rawAction, pictureSize: pictureSize)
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
            ModelCapabilityEmulator.adaptNormalizedCoordinates(action: $0, pictureSize: pictureSize)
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

private func pruneOldOpenAIImages() {
    ConversationHistoryManager.pruneHistoricalImages(in: &openAIMessages, imageBlockType: "image_url", maxRetainedImageTurns: 0)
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
