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
}
