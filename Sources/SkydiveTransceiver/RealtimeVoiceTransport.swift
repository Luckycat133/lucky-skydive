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

/// Real-time bidirectional WebSocket transceiver mirroring `SkydiveTransceiver.TransceiverPeer`.
/// Supports BOTH:
/// 1. OpenAI Realtime API (`wss://api.openai.com/v1/realtime?model=...`)
/// 2. Google Gemini Live BidiGenerateContent API (`wss://generativelanguage.googleapis.com/ws/...`)
public actor RealtimeVoiceTransceiver {
    private let profile: EngineProfile
    private let apiKey: String
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var lastPictureSize: CGSize = CGSize(width: 1440, height: 900)
    private var onEvent: (@Sendable (RealtimeEvent) -> Void)?

    public init(profile: EngineProfile, apiKey: String) {
        self.profile = profile
        self.apiKey = apiKey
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
            var components = URLComponents(string: profile.baseURL)
            var items = components?.queryItems ?? []
            if !items.contains(where: { $0.name == "model" }) {
                items.append(URLQueryItem(name: "model", value: profile.model))
            }
            components?.queryItems = items
            guard let url = components?.url else {
                throw SkydiveError.invalidConfiguration("Invalid OpenAI Realtime URL: \(profile.baseURL)")
            }
            var req = URLRequest(url: url)
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
            request = req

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

        let ws = URLSession.shared.webSocketTask(with: request)
        self.webSocketTask = ws
        ws.resume()

        // Send initial session bootstrap payload
        switch profile.provider {
        case .openAIRealtime:
            let bootstrap: [String: Any] = [
                "type": "session.update",
                "session": [
                    "modalities": ["audio", "text"],
                    "instructions": systemPrompt,
                    "voice": profile.voiceName,
                    "input_audio_format": "pcm16",
                    "output_audio_format": "pcm16",
                    "turn_detection": [
                        "type": "server_vad",
                        "threshold": 0.5,
                        "prefix_padding_ms": 250,
                        "silence_duration_ms": 500
                    ],
                    "tools": SkydiveToolSchemas.openAITools(forRealtime: true),
                    "tool_choice": "auto"
                ]
            ]
            try await sendJSON(bootstrap)

        case .geminiLive:
            let setup: [String: Any] = [
                "setup": [
                    "model": profile.model,
                    "generationConfig": [
                        "responseModalities": ["AUDIO"],
                        "speechConfig": [
                            "voiceConfig": [
                                "prebuiltVoiceConfig": ["voiceName": profile.voiceName]
                            ]
                        ]
                    ],
                    "systemInstruction": [
                        "parts": [["text": systemPrompt]]
                    ],
                    "tools": [
                        ["functionDeclarations": SkydiveToolSchemas.geminiFunctionDeclarations()]
                    ]
                ]
            ]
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
            try? await sendJSON([
                "type": "conversation.item.create",
                "item": [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "[Screen frame \(Int(frame.pictureSize.width))x\(Int(frame.pictureSize.height)), cursor at (\(Int(frame.cursorLocation.x)), \(Int(frame.cursorLocation.y)))]"
                        ]
                    ]
                ]
            ])
        default:
            break
        }
    }

    public func sendTextPrompt(_ text: String, latestFrame: CapturedFrame?) async {
        if let latestFrame {
            await sendVideoFrame(latestFrame)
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

    public func sendToolOutput(callID: String, name: String, output: String) async {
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
            try? await sendJSON(["type": "response.create"])

        case .geminiLive:
            try? await sendJSON([
                "toolResponse": [
                    "functionResponses": [
                        [
                            "id": callID,
                            "name": name,
                            "response": ["result": output]
                        ]
                    ]
                ]
            ])
        default:
            break
        }
    }

    public func cancelCurrentResponse() async {
        if profile.provider == .openAIRealtime {
            try? await sendJSON(["type": "response.cancel"])
        }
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
        guard let type = json["type"] as? String else { return }
        switch type {
        case "session.created", "session.updated":
            let sid = (json["session"] as? [String: Any])?["id"] as? String ?? "realtime"
            onEvent?(.connected(sessionID: sid))

        case "input_audio_buffer.speech_started":
            onEvent?(.speechStarted)

        case "input_audio_buffer.speech_stopped":
            onEvent?(.speechStopped)

        case "response.audio.delta":
            if let b64 = json["delta"] as? String, let pcm = Data(base64Encoded: b64) {
                onEvent?(.audioDeltaPCM16(pcm, sampleRate: 24_000))
            }

        case "response.audio_transcript.delta", "response.text.delta":
            if let delta = json["delta"] as? String {
                onEvent?(.assistantTranscriptDelta(delta))
            }

        case "conversation.item.input_audio_transcription.completed":
            if let transcript = json["transcript"] as? String {
                onEvent?(.userTranscript(transcript))
            }

        case "response.function_call_arguments.done":
            let callID = (json["call_id"] as? String) ?? UUID().uuidString
            let name = (json["name"] as? String) ?? ""
            let argStr = (json["arguments"] as? String) ?? "{}"
            let argDict = (try? JSONSerialization.jsonObject(with: Data(argStr.utf8))) as? [String: Any] ?? [:]
            if let action = DesktopCommandParser.parseToolCall(name: name, arguments: argDict, pictureSize: lastPictureSize) {
                onEvent?(.toolCall(ProposedToolCall(id: callID, name: name, action: action, rawArgumentsJSON: argStr)))
            }

        case "response.done":
            onEvent?(.turnCompleted)

        case "error":
            let msg = (json["error"] as? [String: Any])?["message"] as? String ?? "Realtime server error"
            onEvent?(.error(msg))

        default:
            break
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
