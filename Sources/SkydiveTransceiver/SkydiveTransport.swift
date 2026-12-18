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

public struct ModelTurnResponse: Sendable {
    public let assistantText: String
    public let reasoningText: String?
    public let toolCalls: [ProposedToolCall]
    public let inlineActions: [DesktopAction]
    public let inputTokens: Int
    public let outputTokens: Int
    public let latencyMs: Double

    public init(
        assistantText: String,
        reasoningText: String? = nil,
        toolCalls: [ProposedToolCall] = [],
        inlineActions: [DesktopAction] = [],
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        latencyMs: Double = 0
    ) {
        self.assistantText = assistantText
        self.reasoningText = reasoningText
        self.toolCalls = toolCalls
        self.inlineActions = inlineActions
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.latencyMs = latencyMs
    }
}

public struct ConversationStepInput: Sendable {
    public let userPrompt: String?
    public let frame: CapturedFrame
    public let accessibilityText: String
    public let toolFeedback: [(callID: String, name: String, result: String)]

    public init(
        userPrompt: String?,
        frame: CapturedFrame,
        accessibilityText: String,
        toolFeedback: [(callID: String, name: String, result: String)] = []
    ) {
        self.userPrompt = userPrompt
        self.frame = frame
        self.accessibilityText = accessibilityText
        self.toolFeedback = toolFeedback
    }
}

/// Turn-based multimodal vision + tool calling client supporting:
/// - OpenAI-Compatible endpoints (OpenAI, OpenRouter, Ollama, LM Studio, MLX)
/// - Anthropic Messages API (Claude)
public actor VisionTurnClient {
    private let profile: EngineProfile
    private let apiKey: String
    private let session: URLSession
    private var openAIMessages: [[String: Any]] = []
    private var anthropicMessages: [[String: Any]] = []

    public init(profile: EngineProfile, apiKey: String) {
        self.profile = profile
        self.apiKey = apiKey
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 180
        self.session = URLSession(configuration: config)
    }

    public func resetHistory() {
        openAIMessages.removeAll()
        anthropicMessages.removeAll()
    }

    public func sendTurn(systemPrompt: String, input: ConversationStepInput) async throws -> ModelTurnResponse {
        switch profile.provider {
        case .anthropic:
            return try await sendAnthropicTurn(systemPrompt: systemPrompt, input: input)
        case .openAICompatible, .openAIRealtime, .geminiLive:
            return try await sendOpenAICompatibleTurn(systemPrompt: systemPrompt, input: input)
        }
    }

    // MARK: - OpenAI-Compatible Chat Completions Vision + Tools

    private func sendOpenAICompatibleTurn(systemPrompt: String, input: ConversationStepInput) async throws -> ModelTurnResponse {
        let startTs = SessionTimestamp()

        if openAIMessages.isEmpty {
            openAIMessages.append(["role": "system", "content": systemPrompt])
        } else {
            openAIMessages[0] = ["role": "system", "content": systemPrompt]
        }

        // Attach prior tool call results
        for fb in input.toolFeedback {
            openAIMessages.append([
                "role": "tool",
                "tool_call_id": fb.callID,
                "content": fb.result
            ])
        }

        // Strip older base64 images beyond the last 2 user turns to keep context fast and lean
        pruneOldOpenAIImages()

        var contentBlocks: [[String: Any]] = []
        var textHeader = ""
        if let prompt = input.userPrompt, !prompt.isEmpty {
            textHeader += "User request: \(prompt)\n\n"
        }
        textHeader += """
        Display: \(Int(input.frame.pictureSize.width))x\(Int(input.frame.pictureSize.height)) | Cursor: (\(Int(input.frame.cursorLocation.x)), \(Int(input.frame.cursorLocation.y)))
        Accessibility context:
        \(input.accessibilityText)
        """
        contentBlocks.append(["type": "text", "text": textHeader])
        contentBlocks.append([
            "type": "image_url",
            "image_url": [
                "url": "data:image/jpeg;base64,\(input.frame.base64JPEG)",
                "detail": "high"
            ]
        ])
        openAIMessages.append(["role": "user", "content": contentBlocks])

        let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointString) else {
            throw SkydiveError.invalidConfiguration("Invalid endpoint URL: \(endpointString)")
        }

        var body: [String: Any] = [
            "model": profile.model,
            "messages": openAIMessages,
            "tools": SkydiveToolSchemas.openAITools(forRealtime: false),
            "tool_choice": "auto",
            "max_tokens": 1200
        ]
        if profile.reasoningEffort != .none,
           (profile.model.hasPrefix("o1") || profile.model.hasPrefix("o3") || profile.model.hasPrefix("o4") || profile.model.contains("gpt-5")) {
            body["reasoning_effort"] = profile.reasoningEffort.rawValue
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SkydiveError.wire("Non-HTTP response from \(endpointString)")
        }
        guard (200...299).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw SkydiveError.providerError("HTTP \(http.statusCode): \(errText.prefix(400))")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw SkydiveError.wire("Malformed chat completion JSON response.")
        }

        openAIMessages.append(message)

        let assistantText = (message["content"] as? String) ?? ""
        let reasoningText = message["reasoning_content"] as? String ?? message["reasoning"] as? String

        var proposedCalls: [ProposedToolCall] = []
        if let rawCalls = message["tool_calls"] as? [[String: Any]] {
            for call in rawCalls {
                let callID = (call["id"] as? String) ?? UUID().uuidString
                guard let fn = call["function"] as? [String: Any],
                      let name = fn["name"] as? String else { continue }
                let argStr = (fn["arguments"] as? String) ?? "{}"
                let argDict = (try? JSONSerialization.jsonObject(with: Data(argStr.utf8))) as? [String: Any] ?? [:]
                if let action = DesktopCommandParser.parseToolCall(name: name, arguments: argDict, pictureSize: input.frame.pictureSize) {
                    proposedCalls.append(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: argStr))
                }
            }
        }

        let inlineActions = proposedCalls.isEmpty ? extractSkydiveFencedCommands(from: assistantText, pictureSize: input.frame.pictureSize) : []
        let usage = json["usage"] as? [String: Any]
        let inTok = (usage?["prompt_tokens"] as? Int) ?? 0
        let outTok = (usage?["completion_tokens"] as? Int) ?? 0
        let elapsed = startTs.elapsedMilliseconds(to: SessionTimestamp())

        return ModelTurnResponse(
            assistantText: assistantText,
            reasoningText: reasoningText,
            toolCalls: proposedCalls,
            inlineActions: inlineActions,
            inputTokens: inTok,
            outputTokens: outTok,
            latencyMs: elapsed
        )
    }

    private func pruneOldOpenAIImages() {
        var imageUserIndices: [Int] = []
        for (idx, msg) in openAIMessages.enumerated() {
            if (msg["role"] as? String) == "user", let blocks = msg["content"] as? [[String: Any]],
               blocks.contains(where: { ($0["type"] as? String) == "image_url" }) {
                imageUserIndices.append(idx)
            }
        }
        guard imageUserIndices.count > 2 else { return }
        for idx in imageUserIndices.dropLast(2) {
            if let blocks = openAIMessages[idx]["content"] as? [[String: Any]] {
                let textOnly = blocks.filter { ($0["type"] as? String) != "image_url" }
                openAIMessages[idx]["content"] = textOnly
            }
        }
    }

    // MARK: - Anthropic Messages API Vision + Tools

    private func sendAnthropicTurn(systemPrompt: String, input: ConversationStepInput) async throws -> ModelTurnResponse {
        let startTs = SessionTimestamp()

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
        textHeader += "Display: \(Int(input.frame.pictureSize.width))x\(Int(input.frame.pictureSize.height))\n\(input.accessibilityText)"
        userBlocks.append(["type": "text", "text": textHeader])
        userBlocks.append([
            "type": "image",
            "source": [
                "type": "base64",
                "media_type": "image/jpeg",
                "data": input.frame.base64JPEG
            ]
        ])
        anthropicMessages.append(["role": "user", "content": userBlocks])

        let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointString = base.hasSuffix("/messages") ? base : "\(base)/messages"
        guard let url = URL(string: endpointString) else {
            throw SkydiveError.invalidConfiguration("Invalid Anthropic URL: \(endpointString)")
        }

        let body: [String: Any] = [
            "model": profile.model,
            "max_tokens": 1200,
            "system": systemPrompt,
            "tools": SkydiveToolSchemas.anthropicTools(),
            "messages": anthropicMessages
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP error"
            throw SkydiveError.providerError("Anthropic error: \(errText.prefix(400))")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            throw SkydiveError.wire("Malformed Anthropic response.")
        }

        anthropicMessages.append(["role": "assistant", "content": content])

        var textParts: [String] = []
        var thinkingParts: [String] = []
        var proposedCalls: [ProposedToolCall] = []

        for block in content {
            let bType = block["type"] as? String
            if bType == "text", let t = block["text"] as? String {
                textParts.append(t)
            } else if bType == "thinking", let t = block["thinking"] as? String {
                thinkingParts.append(t)
            } else if bType == "tool_use",
                      let callID = block["id"] as? String,
                      let name = block["name"] as? String,
                      let inputDict = block["input"] as? [String: Any] {
                let rawData = try? JSONSerialization.data(withJSONObject: inputDict)
                let rawStr = rawData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                if let action = DesktopCommandParser.parseToolCall(name: name, arguments: inputDict, pictureSize: input.frame.pictureSize) {
                    proposedCalls.append(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: rawStr))
                }
            }
        }

        let fullText = textParts.joined(separator: "\n")
        let inlineActions = proposedCalls.isEmpty ? extractSkydiveFencedCommands(from: fullText, pictureSize: input.frame.pictureSize) : []
        let usage = json["usage"] as? [String: Any]
        let inTok = (usage?["input_tokens"] as? Int) ?? 0
        let outTok = (usage?["output_tokens"] as? Int) ?? 0

        return ModelTurnResponse(
            assistantText: fullText,
            reasoningText: thinkingParts.isEmpty ? nil : thinkingParts.joined(separator: "\n"),
            toolCalls: proposedCalls,
            inlineActions: inlineActions,
            inputTokens: inTok,
            outputTokens: outTok,
            latencyMs: startTs.elapsedMilliseconds(to: SessionTimestamp())
        )
    }

    private func extractSkydiveFencedCommands(from text: String, pictureSize: CGSize) -> [DesktopAction] {
        guard text.contains("```skydive") else { return [] }
        let segments = text.components(separatedBy: "```skydive")
        var all: [DesktopAction] = []
        for seg in segments.dropFirst() {
            if let endRange = seg.range(of: "```") {
                let block = String(seg[..<endRange.lowerBound])
                all.append(contentsOf: DesktopCommandParser.parseLines(block, pictureSize: pictureSize))
            }
        }
        return all
    }
}
