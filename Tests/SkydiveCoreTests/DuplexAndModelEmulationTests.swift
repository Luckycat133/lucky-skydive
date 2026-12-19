import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport
import SkydiveTransceiver
import XCTest

private final class EmulationMockURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest, Data?) throws -> (HTTPURLResponse, Data))?
    static var capturedBodies: [Data] = []

    static func reset(handler: @escaping (URLRequest, Data?) throws -> (HTTPURLResponse, Data)) {
        lock.withLock {
            self.handler = handler
            self.capturedBodies = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData: Data? = {
            if let direct = request.httpBody { return direct }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var acc = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n > 0 { acc.append(buf, count: n) } else { break }
            }
            return acc
        }()

        let cb = Self.lock.withLock { () -> ((URLRequest, Data?) throws -> (HTTPURLResponse, Data))? in
            if let bodyData { Self.capturedBodies.append(bodyData) }
            return Self.handler
        }
        guard let cb else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try cb(request, bodyData)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class DuplexAndModelEmulationTests: XCTestCase {
    private func makeFrame() -> CapturedFrame {
        CapturedFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pictureSize: CGSize(width: 1280, height: 720),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            displayID: 1,
            displayUUID: "disp-1",
            cursorLocation: CGPoint(x: 200, y: 200)
        )
    }

    func testPromptToolEmulationFallbackAndToolFeedbackTranslationForNonToolModels() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [EmulationMockURLProtocol.self]

        let profile = EngineProfile(
            name: "Gemma Free",
            provider: .openAICompatible,
            baseURL: "https://mock.openrouter.local/v1",
            model: "google/gemma-4-31b-it:free",
            reasoningEffort: .medium
        )
        let client = VisionTurnClient(profile: profile, apiKey: "test-key", sessionConfiguration: cfg)
        let frame = makeFrame()

        var callCount = 0
        EmulationMockURLProtocol.reset { req, body in
            callCount += 1
            let json = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            if callCount == 1 {
                // First request sends native `tools`; simulate upstream rejecting tools
                XCTAssertNotNil(json["tools"])
                let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"No endpoints found that support tool use."}}"#.utf8))
            }
            // Retry & subsequent turns MUST omit `tools` and include `<skydive_tool_emulation>` instructions
            XCTAssertNil(json["tools"], "Prompt-tool emulation mode must omit `tools`")
            let msgs = (json["messages"] as? [[String: Any]]) ?? []
            let sysText = (msgs.first?["content"] as? String) ?? ""
            XCTAssertTrue(sysText.contains("Tool-Call Emulation Mode"))
            XCTAssertFalse(msgs.contains(where: { ($0["role"] as? String) == "tool" }), "Non-tool endpoints must not receive role:tool messages")

            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let reply = callCount == 2
                ? #"<tool_call>{"name":"focus_app","arguments":{"name":"Codex"}}</tool_call>"#
                : #"<tool_call>{"name":"finish_task","arguments":{"summary":"Done via emulated tools"}}</tool_call>"#
            let payload: [String: Any] = [
                "choices": [["message": ["role": "assistant", "content": reply]]],
                "usage": ["prompt_tokens": 15, "completion_tokens": 10]
            ]
            return (resp, try JSONSerialization.data(withJSONObject: payload))
        }

        // Turn 1: hits 400 on native tools -> automatically falls back to prompt-emulated tools and parses <tool_call>
        let t1 = try await client.sendTurn(
            systemPrompt: "Base prompt",
            input: ConversationStepInput(userPrompt: "Focus Codex", frame: frame, accessibilityText: "ax")
        )
        XCTAssertEqual(callCount, 2)
        XCTAssertEqual(t1.inlineActions, [.focusApp(name: "Codex")])

        // Turn 2: stays in prompt-emulated tool mode and encodes toolFeedback into user-turn text
        let t2 = try await client.sendTurn(
            systemPrompt: "Base prompt",
            input: ConversationStepInput(
                userPrompt: nil,
                frame: frame,
                accessibilityText: "ax",
                toolFeedback: [(callID: "c1", name: "focus_app", result: "OK: activated Codex")]
            )
        )
        XCTAssertEqual(callCount, 3)
        XCTAssertEqual(t2.inlineActions, [.stop(summary: "Done via emulated tools")])

        let lastBody = try XCTUnwrap(EmulationMockURLProtocol.lock.withLock { EmulationMockURLProtocol.capturedBodies.last })
        let lastJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: lastBody) as? [String: Any])
        let lastMsgs = try XCTUnwrap(lastJSON["messages"] as? [[String: Any]])
        let lastUserBlocks = try XCTUnwrap(lastMsgs.last?["content"] as? [[String: Any]])
        let lastUserText = (lastUserBlocks.first?["text"] as? String) ?? ""
        XCTAssertTrue(lastUserText.contains("OK: activated Codex"))
    }

    func testNormalizedCoordinateAdaptationAndReasoningPromptEmulation() {
        let size = CGSize(width: 1280, height: 720)

        // Fractional [0..1] unit coordinates are scaled cleanly to picture pixels
        let unitClick = DesktopAction.click(button: .left, count: .single, point: CGPoint(x: 0.5, y: 0.25))
        XCTAssertEqual(
            ModelCapabilityEmulator.adaptNormalizedCoordinates(action: unitClick, pictureSize: size),
            .click(button: .left, count: .single, point: CGPoint(x: 640, y: 180))
        )

        // Integer pixel coordinates and origin (0,0) are left untouched
        let pixelClick = DesktopAction.click(button: .left, count: .single, point: CGPoint(x: 640, y: 180))
        XCTAssertEqual(
            ModelCapabilityEmulator.adaptNormalizedCoordinates(action: pixelClick, pictureSize: size),
            pixelClick
        )
        let originMove = DesktopAction.move(point: CGPoint(x: 0, y: 0), speed: nil)
        XCTAssertEqual(
            ModelCapabilityEmulator.adaptNormalizedCoordinates(action: originMove, pictureSize: size),
            originMove
        )

        // Software-emulated reasoning guidance only fires when wire reasoning is unsupported
        XCTAssertNil(ModelCapabilityEmulator.reasoningEffortGuidance(for: .high, wireSupported: true))
        let guidance = ModelCapabilityEmulator.reasoningEffortGuidance(for: .high, wireSupported: false)
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("<think>") == true)
    }

    func testSimulatedDuplexVoiceLanguageDetectionAndEchoGuardedBargeIn() throws {
        // Automatic CJK / English / Japanese / Korean script detection for LocalVoiceSpeaker
        XCTAssertEqual(LocalVoiceSpeaker.preferredLanguageCode(for: "已将 Codex 切换到最前台。"), "zh-CN")
        XCTAssertEqual(LocalVoiceSpeaker.preferredLanguageCode(for: "Focused Codex and clicked Send."), "en-US")
        XCTAssertEqual(LocalVoiceSpeaker.preferredLanguageCode(for: "画面を確認しました。"), "ja-JP")
        XCTAssertEqual(LocalVoiceSpeaker.preferredLanguageCode(for: "작업을 완료했습니다."), "ko-KR")

        // LocalVoiceASRSettings enables spoken talkback by default for simulated full-duplex
        XCTAssertTrue(LocalVoiceASRSettings().speakReplies)

        // MicrophoneMeter echo-guard: while assistant is speaking, faint speaker bleed (~0.015 RMS)
        // must NOT trigger fake speech, while louder human barge-in (~0.18 RMS) MUST interrupt immediately.
        let meter = MicrophoneMeter()
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))

        func makeSineBuffer(amplitude: Float) throws -> AVAudioPCMBuffer {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024))
            buf.frameLength = 1024
            if let ch = buf.floatChannelData?[0] {
                for i in 0..<1024 { ch[i] = sinf(Float(i) * 0.25) * amplitude }
            }
            return buf
        }

        meter.setAssistantSpeaking(true)
        let softEcho = try makeSineBuffer(amplitude: 0.012)
        for _ in 0..<6 {
            XCTAssertFalse(meter.process(buffer: softEcho).isSpeaking, "Faint TTS echo must not self-trigger VAD")
        }

        let humanBargeIn = try makeSineBuffer(amplitude: 0.22)
        var bargedIn = false
        for _ in 0..<5 {
            if meter.process(buffer: humanBargeIn).isSpeaking {
                bargedIn = true
                break
            }
        }
        XCTAssertTrue(bargedIn, "Real human speech must still trigger instant barge-in while TTS is playing")
    }

    func testTransportAwareRelaxedSlowConnectionThresholdsAndSymbolicHotKeyParity() {
        // Healthy 8.8s and 12s HTTP vision reasoning turns must stay `.healthy` under `.visionTurn`
        var visionDetector = SlowConnectionDetector(thresholds: .visionTurn)
        visionDetector.record(.modelRoundTrip, latencyMs: 8_800)
        visionDetector.record(.modelRoundTrip, latencyMs: 11_500)
        visionDetector.record(.modelRoundTrip, latencyMs: 9_200)
        XCTAssertEqual(visionDetector.evaluation.status, .healthy)

        // Sustaining > 35s median genuinely flags `.slow`
        visionDetector.record(.modelRoundTrip, latencyMs: 38_000)
        visionDetector.record(.modelRoundTrip, latencyMs: 40_000)
        visionDetector.record(.modelRoundTrip, latencyMs: 42_000)
        visionDetector.record(.modelRoundTrip, latencyMs: 41_000)
        XCTAssertEqual(visionDetector.evaluation.status, .slow)

        // Meanwhile `.realtimeVoice` still flags 8.8s as `.slow`
        var realtimeDetector = SlowConnectionDetector(thresholds: .realtimeVoice)
        realtimeDetector.record(.modelRoundTrip, latencyMs: 8_800)
        realtimeDetector.record(.modelRoundTrip, latencyMs: 9_000)
        XCTAssertEqual(realtimeDetector.evaluation.status, .slow)

        // REA symbolic hotkey parity
        XCTAssertEqual(SymbolicHotKey.toggleVoiceOver.rawValue, "toggle_voice_over")
    }

    func testPromptToolEmulationSanitizesPriorToolMessagesAndUtteranceIDTrackingPreventsStaleCancel() async throws {
        // 1. Historical `role: "tool"` & `tool_calls` are rewritten cleanly when prompt-tool emulation activates
        var msgs: [[String: Any]] = [
            ["role": "system", "content": "sys"],
            ["role": "user", "content": "hi"],
            [
                "role": "assistant",
                "content": NSNull(),
                "tool_calls": [["id": "c1", "type": "function", "function": ["name": "focus_app", "arguments": "{}"]]]
            ],
            ["role": "tool", "tool_call_id": "c1", "content": "OK: focused"]
        ]
        VisionTurnClient.sanitizeOpenAIHistoryForPromptToolEmulation(&msgs)
        XCTAssertFalse(msgs.contains(where: { ($0["role"] as? String) == "tool" }))
        XCTAssertNil(msgs[2]["tool_calls"])
        XCTAssertEqual((msgs[3]["role"] as? String), "user")
        XCTAssertTrue(((msgs[3]["content"] as? String) ?? "").contains("OK: focused"))

        // 2. LocalVoiceSpeaker utterance-ID tracker: stale didCancel from utterance A must NOT clear active utterance B
        let uA = AVSpeechUtterance(string: "Old")
        let uB = AVSpeechUtterance(string: "New")
        var active: Set<ObjectIdentifier> = [ObjectIdentifier(uB)]
        let stillSpeakingAfterStaleCancel = LocalVoiceSpeaker.applyUtteranceCompletion(
            completedID: ObjectIdentifier(uA),
            activeIDs: &active
        )
        XCTAssertTrue(stillSpeakingAfterStaleCancel, "Stale didCancel for old utterance must not drop isSpeaking while new utterance is active")
        let stillSpeakingAfterNewFinish = LocalVoiceSpeaker.applyUtteranceCompletion(
            completedID: ObjectIdentifier(uB),
            activeIDs: &active
        )
        XCTAssertFalse(stillSpeakingAfterNewFinish)

        // 3. Tight coordinate heuristic: a 1px-radius drawing with pixel coordinates is NOT scaled
        let smallPixelCircle = DesktopAction.draw(DesktopDrawing(
            kind: .circle,
            points: [CGPoint(x: 1, y: 1)],
            radius: 1.0
        ))
        XCTAssertEqual(
            ModelCapabilityEmulator.adaptNormalizedCoordinates(action: smallPixelCircle, pictureSize: CGSize(width: 1280, height: 720)),
            smallPixelCircle
        )
    }

    func testAccountWideQuotaFastFailoverSkipResetHintAndLocalModelOptimization() async throws {
        let dailyLimitJSON = Data(#"""
        {
          "error": {
            "message": "Rate limit exceeded: free-models-per-day-high-balance.",
            "code": 429,
            "metadata": {
              "headers": {
                "X-RateLimit-Limit": "1000",
                "X-RateLimit-Remaining": "0",
                "X-RateLimit-Reset": "1797724800000"
              }
            }
          }
        }
        """#.utf8)

        XCTAssertTrue(ModelCapabilityEmulator.isAccountWideQuotaExhausted(statusCode: 429, responseBody: dailyLimitJSON))
        let resetHint = ModelCapabilityEmulator.formatQuotaResetHint(from: dailyLimitJSON, timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(resetHint, "resets at 00:00")

        let friendly = VisionTurnClient.extractProviderErrorMessage(
            from: dailyLimitJSON,
            statusCode: 429,
            model: "nvidia/nemotron-3.5-super-vl:free"
        )
        XCTAssertTrue(friendly.contains("resets at"), "Expected formatted reset time in error: \(friendly)")
        XCTAssertTrue(friendly.contains("switch to a local model"))

        // Verify VisionTurnClient makes strictly 1 HTTP call (skipping 1.2s retry + 2 sibling :free failovers)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [EmulationMockURLProtocol.self]
        let profile = EngineProfile(
            name: "OpenRouter Free",
            provider: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            model: "nvidia/nemotron-3.5-super-vl:free"
        )
        let client = VisionTurnClient(profile: profile, apiKey: "sk-or-test", sessionConfiguration: cfg)
        var calls = 0
        EmulationMockURLProtocol.reset { req, _ in
            calls += 1
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (resp, dailyLimitJSON)
        }
        do {
            _ = try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Hi", frame: makeFrame(), accessibilityText: "ax")
            )
            XCTFail("Expected HTTP 429 error")
        } catch {}
        XCTAssertEqual(calls, 1, "Account-wide daily quota exhaustion must fail fast without wasteful retries or sibling :free failovers")

        // Verify local on-device MLX/Ollama model capture tuning & `.localModel` latency thresholds
        let localTuning = ModelCapabilityEmulator.recommendedLocalCaptureDimension(
            baseURL: "http://127.0.0.1:11434/v1",
            model: "qwen4-35b-a3b",
            userConfiguredMaxDimension: 1280
        )
        XCTAssertEqual(localTuning.maxDimension, 1024)
        XCTAssertEqual(localTuning.jpegQuality, 0.62, accuracy: 0.001)

        var localDetector = SlowConnectionDetector(thresholds: .localModel)
        localDetector.record(.modelRoundTrip, latencyMs: 31_460)
        localDetector.record(.modelRoundTrip, latencyMs: 28_900)
        XCTAssertEqual(localDetector.evaluation.status, .healthy)
    }
}
