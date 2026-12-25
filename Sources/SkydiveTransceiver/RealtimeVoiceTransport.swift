import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport

public enum RealtimeEvent: Sendable {
    case connected(sessionID: String)
    case assistantTranscriptDelta(String)
    case userTranscript(String)
    case audioDeltaPCM16(Data, sampleRate: Double)
    case toolCall(ProposedToolCall)
    case speechStarted
    case speechStopped
    case turnCompleted
    case error(String)
    case disconnected(String)
}

public struct GeminiFunctionResponseItem: Sendable, Equatable {
    public let id: String
    public let name: String
    public let output: String

    public init(id: String, name: String, output: String) {
        self.id = id
        self.name = name
        self.output = output
    }
}

/// Real-time bidirectional WebSocket transceiver mirroring `SkydiveTransceiver.TransceiverPeer`.
/// Supports BOTH:
/// 1. OpenAI Realtime GA API (`wss://api.openai.com/v1/realtime?model=...`)
/// 2. Google Gemini Live BidiGenerateContent API (`wss://generativelanguage.googleapis.com/ws/...`)
public actor RealtimeVoiceTransceiver {
    private let profile: EngineProfile
    private let apiKey: String
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var lastPictureSize: CGSize = CGSize(width: 1440, height: 900)
    private var onEvent: (@Sendable (RealtimeEvent) -> Void)?

    // OpenAI Realtime screen-frame bookkeeping (throttling + context pruning).
    /// Minimum spacing between two *changed* screen frames.
    public var minimumFrameInterval: TimeInterval = 1.0
    /// An unchanged screen is re-sent only after this long, so the model keeps a fresh view.
    public var unchangedFrameRefreshInterval: TimeInterval = 15.0
    /// Maximum number of screen-frame image items kept in the Realtime conversation.
    public var maxRetainedImageItems: Int = 2
    private var lastSentFrameHash: Int?
    private var lastSentFrameAt: Date?
    private var sentImageItemIDs: [String] = []
    private static let pruneEventPrefix = "sdprune_"

    // Gemini Live batched tool response buffer (flushed together on `createResponse()`).
    private var pendingGeminiToolResponses: [GeminiFunctionResponseItem] = []

    /// Number of Gemini Live `functionResponses` currently buffered awaiting `createResponse()`.
    public var bufferedGeminiToolResponseCount: Int {
        pendingGeminiToolResponses.count
    }

    public init(profile: EngineProfile, apiKey: String) {
        self.profile = profile
        self.apiKey = apiKey
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    // MARK: - Pure Wire Builders & Parsers

    public static func buildOpenAIRealtimeURLRequest(
        baseURL: String,
        model: String,
        apiKey: String
    ) throws -> URLRequest {
        var components = URLComponents(string: baseURL)
        var items = components?.queryItems ?? []
        if !items.contains(where: { $0.name == "model" }) {
            items.append(URLQueryItem(name: "model", value: model))
        }
        components?.queryItems = items
        guard let url = components?.url else {
            throw SkydiveError.invalidConfiguration("Invalid OpenAI Realtime URL: \(baseURL)")
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return req
    }

    public static func reasoningGuidance(for effort: ReasoningEffort) -> String? {
        switch effort {
        case .none:
            return "Reasoning depth: Instant — respond immediately with minimal deliberation and direct actions."
        case .low:
            return "Reasoning depth: Low — keep analysis brief and act quickly."
        case .medium:
            return nil
        case .high:
            return "Reasoning depth: High — think through screen state and edge cases carefully before acting."
        case .extraHigh:
            return "Reasoning depth: Extra High — verify visual details, UI hierarchy, and potential side effects thoroughly before each step."
        case .max:
            return "Reasoning depth: Max — perform deep multi-step verification and double-check coordinates and state transitions before acting."
        case .pro:
            return "Reasoning depth: Pro — apply exhaustive, deliberate verification across screen context, accessibility state, and recovery paths before acting."
        }
    }

    public static func instructionsWithReasoningEffort(
        systemPrompt: String,
        reasoningEffort: ReasoningEffort
    ) -> String {
        guard let guidance = reasoningGuidance(for: reasoningEffort) else {
            return systemPrompt
        }
        return systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? guidance
            : "\(systemPrompt)\n\n\(guidance)"
    }

    public static func buildOpenAISessionUpdatePayload(
        systemPrompt: String,
        voiceName: String,
        reasoningEffort: ReasoningEffort = .medium,
        tools: [[String: Any]] = SkydiveToolSchemas.openAITools(forRealtime: true)
    ) -> [String: Any] {
        let effectiveInstructions = instructionsWithReasoningEffort(
            systemPrompt: systemPrompt,
            reasoningEffort: reasoningEffort
        )
        return [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "output_modalities": ["audio"],
                "instructions": effectiveInstructions,
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": 24_000
                        ],
                        "transcription": [
                            "model": "gpt-4o-mini-transcribe"
                        ],
                        "turn_detection": [
                            "type": "server_vad",
                            "threshold": 0.5,
                            "prefix_padding_ms": 250,
                            "silence_duration_ms": 500
                        ]
                    ],
                    "output": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": 24_000
                        ],
                        "voice": voiceName
                    ]
                ],
                "tools": tools,
                "tool_choice": "auto"
            ]
        ]
    }

    public static func buildGeminiLiveSetupPayload(
        model: String,
        voiceName: String,
        systemPrompt: String,
        reasoningEffort: ReasoningEffort = .medium,
        functionDeclarations: [[String: Any]] = SkydiveToolSchemas.geminiFunctionDeclarations()
    ) -> [String: Any] {
        let effectiveInstructions = instructionsWithReasoningEffort(
            systemPrompt: systemPrompt,
            reasoningEffort: reasoningEffort
        )
        return [
            "setup": [
                "model": model,
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": ["voiceName": voiceName]
                        ]
                    ]
                ],
                "systemInstruction": [
                    "parts": [["text": effectiveInstructions]]
                ],
                "tools": [
                    ["functionDeclarations": functionDeclarations]
                ]
            ]
        ]
    }

    public static func buildGeminiToolResponsePayload(
        responses: [GeminiFunctionResponseItem]
    ) -> [String: Any] {
        [
            "toolResponse": [
                "functionResponses": responses.map { item in
                    [
                        "id": item.id,
                        "name": item.name,
                        "response": ["result": item.output]
                    ]
                }
            ]
        ]
    }

    public static func parseOpenAIRealtimeEvent(
        _ json: [String: Any],
        pictureSize: CGSize
    ) -> RealtimeEvent? {
        guard let type = json["type"] as? String else { return nil }
        switch type {
        case "session.created", "session.updated":
            let sid = (json["session"] as? [String: Any])?["id"] as? String ?? "realtime"
            return .connected(sessionID: sid)

        case "input_audio_buffer.speech_started":
            return .speechStarted

        case "input_audio_buffer.speech_stopped":
            return .speechStopped

        case "response.output_audio.delta", "response.audio.delta":
            guard let b64 = json["delta"] as? String, let pcm = Data(base64Encoded: b64) else { return nil }
            return .audioDeltaPCM16(pcm, sampleRate: 24_000)

        case "response.output_audio_transcript.delta",
             "response.audio_transcript.delta",
             "response.output_text.delta",
             "response.text.delta":
            guard let delta = json["delta"] as? String else { return nil }
            return .assistantTranscriptDelta(delta)

        case "conversation.item.input_audio_transcription.completed":
            guard let transcript = json["transcript"] as? String else { return nil }
            return .userTranscript(transcript)

        case "response.function_call_arguments.done":
            let callID = (json["call_id"] as? String) ?? UUID().uuidString
            let name = (json["name"] as? String) ?? ""
            let argStr = (json["arguments"] as? String) ?? "{}"
            let argDict = (try? JSONSerialization.jsonObject(with: Data(argStr.utf8))) as? [String: Any] ?? [:]
            guard let action = DesktopCommandParser.parseToolCall(name: name, arguments: argDict, pictureSize: pictureSize) else {
                return nil
            }
            return .toolCall(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: argStr))

        case "response.done":
            return .turnCompleted

        case "error":
            let err = json["error"] as? [String: Any]
            // Deleting an already-evicted screen-frame item is harmless; don't surface it.
            if let eventID = err?["event_id"] as? String, eventID.hasPrefix(pruneEventPrefix) {
                return nil
            }
            let msg = err?["message"] as? String ?? "Realtime server error"
            return .error(msg)

        default:
            return nil
        }
    }

    public func connect(
        systemPrompt: String,
        pictureSize: CGSize,
        onEvent: @escaping @Sendable (RealtimeEvent) -> Void
    ) async throws {
        disconnect()
        self.lastPictureSize = pictureSize
        self.onEvent = onEvent

        let request: URLRequest
        switch profile.provider {
        case .openAIRealtime:
            request = try Self.buildOpenAIRealtimeURLRequest(
                baseURL: profile.baseURL,
                model: profile.model,
                apiKey: apiKey
            )

        case .geminiLive:
            var components = URLComponents(string: profile.baseURL)
            var items = components?.queryItems ?? []
            if !items.contains(where: { $0.name == "key" }) {
                items.append(URLQueryItem(name: "key", value: apiKey))
            }
            components?.queryItems = items
            guard let url = components?.url else {
                throw SkydiveError.invalidConfiguration("Invalid Gemini Live URL: \(profile.baseURL)")
            }
            request = URLRequest(url: url)

        default:
            throw SkydiveError.invalidConfiguration("\(profile.provider.displayName) does not use WebSocket realtime mode.")
        }

        let ws = session.webSocketTask(with: request)
        self.webSocketTask = ws
        ws.resume()

        // Send initial session bootstrap payload
        switch profile.provider {
        case .openAIRealtime:
            let bootstrap = Self.buildOpenAISessionUpdatePayload(
                systemPrompt: systemPrompt,
                voiceName: profile.voiceName,
                reasoningEffort: profile.reasoningEffort
            )
            try await sendJSON(bootstrap)

        case .geminiLive:
            let setup = Self.buildGeminiLiveSetupPayload(
                model: profile.model,
                voiceName: profile.voiceName,
                systemPrompt: systemPrompt,
                reasoningEffort: profile.reasoningEffort
            )
            try await sendJSON(setup)

        default:
            break
        }

        receiveTask = Task { [weak self] in
            await self?.receiveLoop()
        }
    }

    public func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        lastSentFrameHash = nil
        lastSentFrameAt = nil
        sentImageItemIDs.removeAll()
        pendingGeminiToolResponses.removeAll()
    }

    public func sendMicrophonePCM16(_ pcmData: Data, sampleRate: Int) async {
        let b64 = pcmData.base64EncodedString()
        switch profile.provider {
        case .openAIRealtime:
            try? await sendJSON([
                "type": "input_audio_buffer.append",
                "audio": b64
            ])
        case .geminiLive:
            try? await sendJSON([
                "realtimeInput": [
                    "mediaChunks": [
                        [
                            "mimeType": "audio/pcm;rate=\(sampleRate)",
                            "data": b64
                        ]
                    ]
                ]
            ])
        default:
            break
        }
    }

    public func sendVideoFrame(_ frame: CapturedFrame) async {
        await sendVideoFrame(frame, force: false)
    }

    /// - Parameter force: For OpenAI Realtime, bypasses the time throttle (used right before a text
    ///   prompt) but still skips a frame identical to the last one sent.
    private func sendVideoFrame(_ frame: CapturedFrame, force: Bool) async {
        lastPictureSize = frame.pictureSize
        switch profile.provider {
        case .geminiLive:
            try? await sendJSON([
                "realtimeInput": [
                    "mediaChunks": [
                        [
                            "mimeType": "image/jpeg",
                            "data": frame.base64JPEG
                        ]
                    ]
                ]
            ])
        case .openAIRealtime:
            let hash = frame.base64JPEG.hashValue
            let now = Date()
            let changed = hash != lastSentFrameHash
            let elapsed = lastSentFrameAt.map { now.timeIntervalSince($0) } ?? .infinity
            let due: Bool
            if force {
                due = changed
            } else if changed {
                due = elapsed >= minimumFrameInterval
            } else {
                due = elapsed >= unchangedFrameRefreshInterval
            }
            guard due, !frame.base64JPEG.isEmpty else { return }

            let itemID = "sdimg_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
            do {
                try await sendJSON([
                    "type": "conversation.item.create",
                    "item": [
                        "id": itemID,
                        "type": "message",
                        "role": "user",
                        "content": [
                            [
                                "type": "input_text",
                                "text": "[Screen frame \(Int(frame.pictureSize.width))x\(Int(frame.pictureSize.height)), cursor at (\(Int(frame.cursorLocation.x)), \(Int(frame.cursorLocation.y)))]"
                            ],
                            [
                                "type": "input_image",
                                "image_url": "data:image/jpeg;base64,\(frame.base64JPEG)"
                            ]
                        ]
                    ]
                ])
            } catch {
                return
            }
            lastSentFrameHash = hash
            lastSentFrameAt = now
            sentImageItemIDs.append(itemID)
            await pruneOldImageItems()
        default:
            break
        }
    }

    /// Deletes older screen-frame items so the Realtime context does not grow without bound.
    private func pruneOldImageItems() async {
        let keep = max(1, maxRetainedImageItems)
        while sentImageItemIDs.count > keep {
            let stale = sentImageItemIDs.removeFirst()
            try? await sendJSON([
                "type": "conversation.item.delete",
                "event_id": Self.pruneEventPrefix + stale,
                "item_id": stale
            ])
        }
    }

    public func sendTextPrompt(_ text: String, latestFrame: CapturedFrame?) async {
        if let latestFrame {
            await sendVideoFrame(latestFrame, force: true)
        }
        switch profile.provider {
        case .openAIRealtime:
            try? await sendJSON([
                "type": "conversation.item.create",
                "item": [
                    "type": "message",
                    "role": "user",
                    "content": [["type": "input_text", "text": text]]
                ]
            ])
            try? await sendJSON(["type": "response.create"])

        case .geminiLive:
            try? await sendJSON([
                "clientContent": [
                    "turns": [
                        ["role": "user", "parts": [["text": text]]]
                    ],
                    "turnComplete": true
                ]
            ])
        default:
            break
        }
    }

    /// Sends (or queues) a tool result back to the model.
    /// - Parameter triggerResponse: Pass `false` for all but the last output of a batch (or for all of
    ///   them, then call `createResponse()` once) so the model replies a single time.
    ///   On Gemini Live, outputs are buffered in order and flushed together in a single
    ///   `toolResponse.functionResponses` message when `triggerResponse` is `true` or `createResponse()` is called.
    public func sendToolOutput(callID: String, name: String, output: String, triggerResponse: Bool = true) async {
        switch profile.provider {
        case .openAIRealtime:
            try? await sendJSON([
                "type": "conversation.item.create",
                "item": [
                    "type": "function_call_output",
                    "call_id": callID,
                    "output": output
                ]
            ])
            if triggerResponse {
                await createResponse()
            }

        case .geminiLive:
            pendingGeminiToolResponses.append(
                GeminiFunctionResponseItem(id: callID, name: name, output: output)
            )
            if triggerResponse {
                await createResponse()
            }
        default:
            break
        }
    }

    /// Asks the model to generate a response from the current conversation state
    /// (e.g. after a batch of `sendToolOutput(..., triggerResponse: false)` calls).
    /// On Gemini Live, flushes all buffered `functionResponses` in one `toolResponse` frame.
    public func createResponse() async {
        switch profile.provider {
        case .openAIRealtime:
            try? await sendJSON(["type": "response.create"])
        case .geminiLive:
            guard !pendingGeminiToolResponses.isEmpty else { return }
            let batch = pendingGeminiToolResponses
            pendingGeminiToolResponses.removeAll()
            let payload = Self.buildGeminiToolResponsePayload(responses: batch)
            try? await sendJSON(payload)
        default:
            break
        }
    }

    /// Interrupts the in-flight model response.
    /// OpenAI Realtime: `response.cancel`. Gemini Live: clears any buffered tool responses and sends
    /// an empty, non-final `clientContent` message, which interrupts generation without adding a user turn.
    public func cancelResponse() async {
        switch profile.provider {
        case .openAIRealtime:
            try? await sendJSON(["type": "response.cancel"])
        case .geminiLive:
            pendingGeminiToolResponses.removeAll()
            try? await sendJSON([
                "clientContent": [
                    "turns": [] as [Any],
                    "turnComplete": false
                ]
            ])
        default:
            break
        }
    }

    public func cancelCurrentResponse() async {
        await cancelResponse()
    }

    // MARK: - WebSocket I/O

    private func sendJSON(_ object: [String: Any]) async throws {
        guard let ws = webSocketTask else { return }
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let str = String(data: data, encoding: .utf8) else { return }
        try await ws.send(.string(str))
    }

    private func receiveLoop() async {
        guard let ws = webSocketTask else { return }
        while !Task.isCancelled {
            do {
                let message = try await ws.receive()
                let data: Data
                switch message {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                handleIncomingJSON(json)
            } catch {
                if !Task.isCancelled {
                    onEvent?(.disconnected(error.localizedDescription))
                }
                break
            }
        }
    }

    private func handleIncomingJSON(_ json: [String: Any]) {
        switch profile.provider {
        case .openAIRealtime:
            handleOpenAIRealtimeEvent(json)
        case .geminiLive:
            handleGeminiLiveEvent(json)
        default:
            break
        }
    }

    private func handleOpenAIRealtimeEvent(_ json: [String: Any]) {
        if let event = Self.parseOpenAIRealtimeEvent(json, pictureSize: lastPictureSize) {
            onEvent?(event)
        }
    }

    private func handleGeminiLiveEvent(_ json: [String: Any]) {
        if json["setupComplete"] != nil {
            onEvent?(.connected(sessionID: "gemini-live"))
            return
        }

        if let serverContent = json["serverContent"] as? [String: Any] {
            if let modelTurn = serverContent["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let text = part["text"] as? String {
                        onEvent?(.assistantTranscriptDelta(text))
                    }
                    if let inline = part["inlineData"] as? [String: Any],
                       let mime = inline["mimeType"] as? String,
                       mime.hasPrefix("audio/pcm"),
                       let b64 = inline["data"] as? String,
                       let pcm = Data(base64Encoded: b64) {
                        onEvent?(.audioDeltaPCM16(pcm, sampleRate: 24_000))
                    }
                }
            }
            if (serverContent["turnComplete"] as? Bool) == true {
                onEvent?(.turnCompleted)
            }
        }

        if let toolCall = json["toolCall"] as? [String: Any],
           let calls = toolCall["functionCalls"] as? [[String: Any]] {
            for call in calls {
                let callID = (call["id"] as? String) ?? UUID().uuidString
                let name = (call["name"] as? String) ?? ""
                let args = (call["args"] as? [String: Any]) ?? [:]
                let rawData = try? JSONSerialization.data(withJSONObject: args)
                let rawStr = rawData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                if let action = DesktopCommandParser.parseToolCall(name: name, arguments: args, pictureSize: lastPictureSize) {
                    onEvent?(.toolCall(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: rawStr)))
                }
            }
        }
    }
}
