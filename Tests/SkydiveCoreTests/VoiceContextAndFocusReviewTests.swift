import AccessibilitySupport
import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport
import SkydiveTransceiver
import XCTest

private final class ReviewMockURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var capturedRequests: [(url: String, body: Data?)] = []

    static func reset(handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.withLock {
            self.handler = handler
            self.capturedRequests = []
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

        let cb = Self.lock.withLock { () -> ((URLRequest) throws -> (HTTPURLResponse, Data))? in
            Self.capturedRequests.append((request.url?.absoluteString ?? "", bodyData))
            return Self.handler
        }

        guard let cb else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try cb(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Regression tests addressing the 5-axis code review of commit `347a7a8`:
/// - Guaranteed OpenAI & Anthropic history rollback on HTTP 500, network errors, malformed JSON, and 429 cancellation
/// - Strict Anthropic `user`/`assistant` alternation after `recordPendingToolResults` + next user turn
/// - `SafetyGuardian` strict-mode gating for sensitive apps in `focus_app`
/// - Untrusted data framing for running macOS app names in `SkydiveSystemPrompt`
/// - Thread-safe `DesktopAudioEngine` mute/stop lifecycle
final class VoiceContextAndFocusReviewTests: XCTestCase {
    private func makeDummyFrame() -> CapturedFrame {
        CapturedFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pictureSize: CGSize(width: 1280, height: 720),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            displayID: 1,
            displayUUID: "test-display",
            cursorLocation: CGPoint(x: 100, y: 100)
        )
    }

    private func makeMockSessionConfig() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ReviewMockURLProtocol.self]
        return cfg
    }

    func testOpenAIVisionTurnClientRollsBackHistoryOnErrorParseFailureAnd429Cancel() async throws {
        let profile = EngineProfile(
            name: "Mock OpenAI",
            provider: .openAICompatible,
            baseURL: "https://mock.local/v1",
            model: "gpt-4o"
        )
        let client = VisionTurnClient(
            profile: profile,
            apiKey: "test-key",
            sessionConfiguration: makeMockSessionConfig()
        )
        let frame = makeDummyFrame()

        // 1. Successful Turn 1 establishes baseline history: [system, user, assistant] = 3
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"choices":[{"message":{"role":"assistant","content":"Turn 1 OK"}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#
            return (resp, Data(body.utf8))
        }
        _ = try await client.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Turn 1", frame: frame, accessibilityText: "ax")
        )
        let baseline = await client.currentHistoryCount()
        XCTAssertEqual(baseline, 3)

        // 2. HTTP 500 error must roll back the failed user turn
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":{"message":"internal failure"}}"#.utf8))
        }
        do {
            _ = try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Turn 2 fails 500", frame: frame, accessibilityText: "ax")
            )
            XCTFail("Expected HTTP 500 error")
        } catch {}
        let after500 = await client.currentHistoryCount()
        XCTAssertEqual(after500, baseline, "HTTP 500 must roll back uncommitted user message")

        // 3. Malformed JSON parse throw must roll back the uncommitted user turn
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("not-json".utf8))
        }
        do {
            _ = try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Turn 2 bad json", frame: frame, accessibilityText: "ax")
            )
            XCTFail("Expected JSON parse error")
        } catch {}
        let afterParseError = await client.currentHistoryCount()
        XCTAssertEqual(afterParseError, baseline, "Malformed JSON must roll back uncommitted user message")

        // 4. Cancellation during 429 retry backoff sleep must roll back the uncommitted user turn
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":{"message":"rate limited"}}"#.utf8))
        }
        let cancelledTask = Task {
            try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Turn 2 cancelled on 429", frame: frame, accessibilityText: "ax")
            )
        }
        try await Task.sleep(for: .milliseconds(150))
        cancelledTask.cancel()
        _ = try? await cancelledTask.value
        let after429Cancel = await client.currentHistoryCount()
        XCTAssertEqual(after429Cancel, baseline, "Task cancellation during 429 backoff must roll back uncommitted user message")
    }

    func testAnthropicRecordPendingToolResultsMaintainsStrictRoleAlternationAndRollsBackOnError() async throws {
        let profile = EngineProfile(
            name: "Mock Claude",
            provider: .anthropic,
            baseURL: "https://mock.anthropic.local/v1",
            model: "claude-3-5-sonnet-20241022"
        )
        let client = VisionTurnClient(
            profile: profile,
            apiKey: "test-key",
            sessionConfiguration: makeMockSessionConfig()
        )
        let frame = makeDummyFrame()

        // Turn 1: assistant replies with a `tool_use` block (`finish_task`)
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"""
            {
              "content": [
                {"type": "tool_use", "id": "toolu_finish_1", "name": "finish_task", "input": {"summary": "Focused Codex"}}
              ],
              "usage": {"input_tokens": 20, "output_tokens": 12}
            }
            """#
            return (resp, Data(body.utf8))
        }
        let r1 = try await client.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Focus Codex", frame: frame, accessibilityText: "ax")
        )
        XCTAssertEqual(r1.toolCalls.count, 1)

        // Flush final tool result exactly as DesktopSession does on finish_task
        await client.recordPendingToolResults([(callID: "toolu_finish_1", name: "finish_task", result: "Task finished.")])
        let countAfterRecord = await client.currentHistoryCount()
        XCTAssertEqual(countAfterRecord, 2, "Anthropic deferred tool results must NOT append a premature standalone user message")

        // Failed Turn 2 must roll back AND preserve deferred tool results for the next attempt
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":{"message":"temporary error"}}"#.utf8))
        }
        do {
            _ = try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Which app did you focus?", frame: frame, accessibilityText: "ax")
            )
            XCTFail("Expected HTTP 500 error")
        } catch {}
        let countAfterFail = await client.currentHistoryCount()
        XCTAssertEqual(countAfterFail, 2)

        // Retried Turn 2 succeeds and MUST send strictly alternating ["user", "assistant", "user"]
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"content":[{"type":"text","text":"Codex."}],"usage":{"input_tokens":25,"output_tokens":4}}"#
            return (resp, Data(body.utf8))
        }
        let r2 = try await client.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Which app did you focus?", frame: frame, accessibilityText: "ax")
        )
        XCTAssertEqual(r2.assistantText, "Codex.")

        let lastBody = try XCTUnwrap(ReviewMockURLProtocol.lock.withLock { ReviewMockURLProtocol.capturedRequests.last?.body })
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: lastBody) as? [String: Any])
        let sentMessages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
        let roles = sentMessages.compactMap { $0["role"] as? String }
        XCTAssertEqual(roles, ["user", "assistant", "user"], "Anthropic roles must strictly alternate with zero consecutive user turns")

        let thirdBlocks = try XCTUnwrap(sentMessages[2]["content"] as? [[String: Any]])
        XCTAssertTrue(
            thirdBlocks.contains(where: { ($0["type"] as? String) == "tool_result" && ($0["tool_use_id"] as? String) == "toolu_finish_1" }),
            "Merged Turn 2 user message must carry the deferred tool_result block"
        )
        XCTAssertTrue(
            thirdBlocks.contains(where: { ($0["type"] as? String) == "text" && (($0["text"] as? String)?.contains("Which app did you focus?") == true) }),
            "Merged Turn 2 user message must carry the follow-up prompt text"
        )
    }

    func testFocusAppStrictSafetyGuardAndUntrustedRunningAppsFraming() {
        // Strict mode flags sensitive credential/settings apps, balanced allows ordinary switching
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .focusApp(name: "Keychain Access"), focus: nil, strictness: .strict).verdict,
            .requiresApproval
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .focusApp(name: "1Password"), focus: nil, strictness: .strict).verdict,
            .requiresApproval
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .focusApp(name: "Keychain Access"), focus: nil, strictness: .balanced).verdict,
            .allowed
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .focusApp(name: "Codex"), focus: nil, strictness: .strict).verdict,
            .allowed
        )

        let prompt = SkydiveSystemPrompt.build(
            pictureSize: CGSize(width: 1280, height: 720),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            cursorSpeed: .balanced,
            symbolicHotKeysEnabled: true,
            customInstructions: "",
            memorySummary: "",
            activeTasksSummary: "",
            runningAppsSummary: "ChatGPT (com.openai.codex), Finder"
        )
        XCTAssertTrue(prompt.contains("<running_apps_untrusted_data>"))
        XCTAssertTrue(prompt.contains("ChatGPT (com.openai.codex)"))
        XCTAssertTrue(prompt.contains("</running_apps_untrusted_data>"))
    }

    func testAnthropic429CancellationAndThinkingFallbackRollback() async throws {
        let profile = EngineProfile(
            name: "Mock Claude 4",
            provider: .anthropic,
            baseURL: "https://mock.anthropic.local/v1",
            model: "claude-sonnet-4-20250514",
            reasoningEffort: .medium
        )
        let client = VisionTurnClient(
            profile: profile,
            apiKey: "test-key",
            sessionConfiguration: makeMockSessionConfig()
        )
        let frame = makeDummyFrame()

        // Turn 1 succeeds with a `tool_use` block so we also verify deferred tool results survive 429 cancel
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"content":[{"type":"tool_use","id":"toolu_a1","name":"finish_task","input":{"summary":"Done"}}],"usage":{"input_tokens":10,"output_tokens":5}}"#
            return (resp, Data(body.utf8))
        }
        _ = try await client.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Turn 1", frame: frame, accessibilityText: "ax")
        )
        await client.recordPendingToolResults([(callID: "toolu_a1", name: "finish_task", result: "Task finished.")])
        let baselineCount = await client.currentHistoryCount()
        XCTAssertEqual(baselineCount, 2)

        // 1. Cancellation during Anthropic 429 retry-sleep rolls back message AND preserves pendingAnthropicToolResults
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":{"message":"rate limited"}}"#.utf8))
        }
        let cancelledTask = Task {
            try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Cancelled on 429", frame: frame, accessibilityText: "ax")
            )
        }
        try await Task.sleep(for: .milliseconds(150))
        cancelledTask.cancel()
        _ = try? await cancelledTask.value
        let afterCancelCount = await client.currentHistoryCount()
        XCTAssertEqual(afterCancelCount, baselineCount, "Anthropic 429 cancellation must roll back uncommitted user message")

        // 2. HTTP 400 rejecting `thinking` retries with omitThinking and if retry ALSO fails (502), rolls back cleanly
        var callNumber = 0
        ReviewMockURLProtocol.reset { req in
            callNumber += 1
            if callNumber == 1 {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"thinking parameter is not supported for this model"}}"#.utf8))
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 502, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":{"message":"upstream gateway error"}}"#.utf8))
        }
        do {
            _ = try await client.sendTurn(
                systemPrompt: "sys",
                input: ConversationStepInput(userPrompt: "Thinking fallback fails", frame: frame, accessibilityText: "ax")
            )
            XCTFail("Expected fallback 502 error")
        } catch {}
        XCTAssertEqual(callNumber, 2, "Expected initial request + omitThinking retry")
        let afterFallbackFail = await client.currentHistoryCount()
        XCTAssertEqual(afterFallbackFail, baselineCount, "Failed omitThinking fallback must roll back cleanly")

        // 3. Subsequent Turn 2 succeeds and STILL includes the preserved `toolu_a1` deferred tool_result
        ReviewMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"content":[{"type":"text","text":"Recovered OK"}],"usage":{"input_tokens":12,"output_tokens":4}}"#.utf8))
        }
        let recovered = try await client.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Recover", frame: frame, accessibilityText: "ax")
        )
        XCTAssertEqual(recovered.assistantText, "Recovered OK")
        let lastBody = try XCTUnwrap(ReviewMockURLProtocol.lock.withLock { ReviewMockURLProtocol.capturedRequests.last?.body })
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: lastBody) as? [String: Any])
        let msgs = try XCTUnwrap(payload["messages"] as? [[String: Any]])
        XCTAssertEqual(msgs.compactMap { $0["role"] as? String }, ["user", "assistant", "user"])
        let blocks = try XCTUnwrap(msgs[2]["content"] as? [[String: Any]])
        XCTAssertTrue(blocks.contains(where: { ($0["tool_use_id"] as? String) == "toolu_a1" }))
    }

    func testLocalVoiceCommitPolicyStopRaceGuardsAndAudioEngineLifecycleSafety() {
        // Live VAD utterance: committed only when voice is still active on the exact same generation
        XCTAssertTrue(LocalVoiceCommitPolicy.shouldCommitTranscript(
            isVoiceActive: true,
            isLocalVoiceMode: true,
            currentVoiceGeneration: 4,
            capturedVoiceGeneration: 4,
            isManualFlush: false,
            teardownStillValid: true
        ))
        // Stopped while ASR was in flight -> must NOT ghost-submit
        XCTAssertFalse(LocalVoiceCommitPolicy.shouldCommitTranscript(
            isVoiceActive: false,
            isLocalVoiceMode: false,
            currentVoiceGeneration: 5,
            capturedVoiceGeneration: 4,
            isManualFlush: false,
            teardownStillValid: true
        ))
        // Restarted new voice session while stale ASR returned -> must NOT ghost-submit
        XCTAssertFalse(LocalVoiceCommitPolicy.shouldCommitTranscript(
            isVoiceActive: true,
            isLocalVoiceMode: true,
            currentVoiceGeneration: 6,
            capturedVoiceGeneration: 4,
            isManualFlush: false,
            teardownStillValid: true
        ))
        // Manual mic-tap flush commits final phrase if stopEverything did NOT advance teardownGuard
        XCTAssertTrue(LocalVoiceCommitPolicy.shouldCommitTranscript(
            isVoiceActive: false,
            isLocalVoiceMode: false,
            currentVoiceGeneration: 5,
            capturedVoiceGeneration: 4,
            isManualFlush: true,
            teardownStillValid: true
        ))
        // Manual mic-tap flush cancelled by stopEverything -> must NOT submit
        XCTAssertFalse(LocalVoiceCommitPolicy.shouldCommitTranscript(
            isVoiceActive: false,
            isLocalVoiceMode: false,
            currentVoiceGeneration: 5,
            capturedVoiceGeneration: 4,
            isManualFlush: true,
            teardownStillValid: false
        ))

        // Spoken stop-command recognition
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceStopCommand("停下。"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceStopCommand("Stop!"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceStopCommand("别动"))
        XCTAssertFalse(LocalVoiceCommitPolicy.isVoiceStopCommand("把 Codex 放到最前台"))
        XCTAssertFalse(LocalVoiceCommitPolicy.isVoiceStopCommand("帮我把那个停止按钮点一下"))

        // DesktopAudioEngine mute/stop & late playback safety:
        // setMuted(true) emits zeroed meter reading; late enqueuePlaybackPCM16 after stop never starts AVAudioEngine.
        let engine = DesktopAudioEngine()
        var readings: [MicrophoneReading] = []
        engine.onMeterReading = { readings.append($0) }
        engine.setMuted(true)
        XCTAssertTrue(engine.muted)
        XCTAssertEqual(readings.count, 1)
        XCTAssertEqual(readings.last?.level, 0)
        XCTAssertEqual(readings.last?.isSpeaking, false)
        engine.setMuted(false)
        XCTAssertFalse(engine.muted)

        // Late playback PCM16 arriving while stopped must be ignored cleanly without starting AVAudioEngine
        let fakePCM = Data(repeating: 0x01, count: 640)
        engine.enqueuePlaybackPCM16(fakePCM, sampleRate: 24_000)
        XCTAssertFalse(engine.isAudioEngineRunning, "Stopped DesktopAudioEngine must ignore late playback frames")
        engine.interruptPlayback()
        engine.stop()
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    func testAnthropicModernModelAdaptiveThinkingPayloadsAndDefaults() throws {
        // 1. Default Anthropic model updated from retired claude-sonnet-4-20250514 to active claude-sonnet-5-5
        XCTAssertEqual(EngineProviderKind.anthropic.defaultModel, "claude-sonnet-5-5")
        let defaultAnthropic = try XCTUnwrap(EngineProfile.defaultProfiles().first(where: { $0.provider == .anthropic }))
        XCTAssertEqual(defaultAnthropic.model, "claude-sonnet-5-5")
        XCTAssertEqual(defaultAnthropic.name, "anthropic/claude-sonnet-5-5")

        // 2. Thinking mode classification across Claude 3.5 / 3.7 / 4.0 / 4.5 / 4.6 / 5.5 families
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-3-5-sonnet-20241022"), .unsupported)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-3-opus-20240229"), .unsupported)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-3-7-sonnet-20250219"), .legacyBudget)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-sonnet-4-20250514"), .legacyBudget)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-sonnet-4-5-20250929"), .legacyBudget)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-haiku-4-5-20251001"), .legacyBudget)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-sonnet-4-6"), .adaptive)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-opus-4-6"), .adaptive)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-opus-4-7"), .adaptive)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-sonnet-5-5"), .adaptive)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-haiku-5-5"), .adaptive)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-opus-5-5"), .adaptive)
        XCTAssertEqual(VisionTurnClient.anthropicThinkingMode(for: "claude-fable-5-2"), .adaptive)

        // 3. Claude 5.5 models use adaptive thinking + output_config.effort + generous max_tokens, never disabled/budget_tokens/sampling params
        for model in ["claude-sonnet-5-5", "claude-haiku-5-5", "claude-opus-5-5"] {
            for (effort, expectedEffort) in [
                (ReasoningEffort.none, "low"),
                (.low, "low"),
                (.medium, "medium"),
                (.high, "high"),
                (.extraHigh, "xhigh"),
                (.max, "max")
            ] {
                let profile = EngineProfile(
                    name: model,
                    provider: .anthropic,
                    baseURL: "https://api.anthropic.com/v1",
                    model: model,
                    reasoningEffort: effort
                )
                let req = try VisionTurnClient.buildAnthropicMessagesRequest(
                    profile: profile,
                    apiKey: "test-key",
                    systemPrompt: "Control macOS.",
                    messages: [["role": "user", "content": [["type": "text", "text": "Hi"]]]]
                )
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
                let thinking = try XCTUnwrap(body["thinking"] as? [String: Any], "model=\(model) effort=\(effort)")
                XCTAssertEqual(thinking["type"] as? String, "adaptive", "Never send enabled/disabled on \(model)")
                XCTAssertNil(thinking["budget_tokens"], "Never send legacy budget_tokens on \(model)")
                let outputConfig = try XCTUnwrap(body["output_config"] as? [String: Any])
                XCTAssertEqual(outputConfig["effort"] as? String, expectedEffort, "model=\(model) effort=\(effort)")
                let maxTokens = try XCTUnwrap(body["max_tokens"] as? Int)
                XCTAssertGreaterThanOrEqual(maxTokens, 4096, "Adaptive thinking needs generous max_tokens headroom")
                XCTAssertNil(body["temperature"])
                XCTAssertNil(body["top_p"])
                XCTAssertNil(body["top_k"])
            }
        }

        // 4. Claude 4.6 uses adaptive thinking when enabled, omits thinking for Instant, and clamps xhigh away
        let sonnet46Instant = EngineProfile(
            name: "Sonnet 4.6 Instant",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-6",
            reasoningEffort: .none
        )
        let p46Instant = VisionTurnClient.anthropicThinkingPayload(for: sonnet46Instant)
        XCTAssertNil(p46Instant["thinking"], "Claude 4.6 Instant should omit thinking rather than sending disabled")
        XCTAssertEqual((p46Instant["output_config"] as? [String: Any])?["effort"] as? String, "low")

        let sonnet46XHigh = EngineProfile(
            name: "Sonnet 4.6 XHigh",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-6",
            reasoningEffort: .extraHigh
        )
        let p46XHigh = VisionTurnClient.anthropicThinkingPayload(for: sonnet46XHigh)
        XCTAssertEqual((p46XHigh["thinking"] as? [String: Any])?["type"] as? String, "adaptive")
        let effort46 = (p46XHigh["output_config"] as? [String: Any])?["effort"] as? String
        XCTAssertNotEqual(effort46, "xhigh", "Claude 4.6 does not support xhigh effort")

        // 5. History block sanitization & thinking stripping preserve tool_use/text and drop unsigned thinking blocks
        let sanitized = ConversationHistoryManager.sanitizeStoredAnthropicAssistantBlocks([
            ["type": "thinking", "thinking": "", "signature": "valid_sig_123"],
            ["type": "thinking", "thinking": "unsigned garbage"],
            ["type": "redacted_thinking", "data": "encrypted_blob"],
            ["type": "redacted_thinking", "data": ""],
            ["type": "tool_use", "id": "tu_1", "name": "click_mouse", "input": ["x": 10, "y": 20]]
        ])
        XCTAssertEqual(sanitized.count, 3)
        XCTAssertEqual(sanitized[0]["type"] as? String, "thinking")
        XCTAssertEqual(sanitized[0]["signature"] as? String, "valid_sig_123")
        XCTAssertEqual(sanitized[1]["type"] as? String, "redacted_thinking")
        XCTAssertEqual(sanitized[2]["type"] as? String, "tool_use")

        var msgs: [[String: Any]] = [
            ["role": "user", "content": [["type": "text", "text": "Click it"]]],
            ["role": "assistant", "content": sanitized],
            ["role": "assistant", "content": [["type": "thinking", "thinking": "only thinking", "signature": "sig2"]]]
        ]
        let removed = ConversationHistoryManager.stripAnthropicThinkingBlocks(in: &msgs, fromIndex: 0)
        XCTAssertEqual(removed, 3)
        let m1Blocks = try XCTUnwrap(msgs[1]["content"] as? [[String: Any]])
        XCTAssertEqual(m1Blocks.map { $0["type"] as? String }, ["tool_use"])
        let m2Blocks = try XCTUnwrap(msgs[2]["content"] as? [[String: Any]])
        XCTAssertEqual(m2Blocks.map { $0["type"] as? String }, ["text"], "Empty assistant content gets safe fallback text block")
    }

    func testAnthropicSonnet55MultiTurnThinkingSignatureAndToolUseFlow() async throws {
        let frame = makeDummyFrame()

        // 1. Multi-turn claude-sonnet-5-5 with thinking + signature + tool_use -> tool_result
        //    When Turn 2 mutates Turn 1's screenshot (image pruning) and system prompt (`<turn_metadata>`),
        //    proactive prefix-invalidation strips stale thinking blocks BEFORE sending so Turn 2 succeeds in 1 call.
        let sonnet55 = EngineProfile(
            name: "Anthropic Sonnet 5.5",
            provider: .anthropic,
            baseURL: "https://mock.anthropic.local/v1",
            model: "claude-sonnet-5-5",
            reasoningEffort: .medium
        )
        let client55 = VisionTurnClient(
            profile: sonnet55,
            apiKey: "sk-ant-test",
            sessionConfiguration: makeMockSessionConfig()
        )

        var turn55Calls = 0
        ReviewMockURLProtocol.reset { req in
            turn55Calls += 1
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if turn55Calls == 1 {
                // Sonnet 5.5 default display="omitted": empty `thinking` text + cryptographic `signature` + `tool_use`
                let body = #"""
                {
                  "content": [
                    {"type": "thinking", "thinking": "", "signature": "ErUBCkYI_turn1_prefix_bound_sig"},
                    {"type": "redacted_thinking", "data": "enc_redacted_turn1"},
                    {"type": "tool_use", "id": "toolu_s55_1", "name": "click_mouse", "input": {"x": 640, "y": 360, "button": "left"}}
                  ],
                  "usage": {"input_tokens": 1200, "output_tokens": 180}
                }
                """#
                return (resp, Data(body.utf8))
            }
            let body = #"""
            {
              "content": [
                {"type": "thinking", "thinking": "Verified click succeeded.", "signature": "ErUBCkYI_turn2_sig"},
                {"type": "text", "text": "Clicked the target button."}
              ],
              "usage": {"input_tokens": 1400, "output_tokens": 90}
            }
            """#
            return (resp, Data(body.utf8))
        }

        let r1 = try await client55.sendTurn(
            systemPrompt: "sys <turn_metadata>turn 1</turn_metadata>",
            input: ConversationStepInput(userPrompt: "Click center", frame: frame, accessibilityText: "ax")
        )
        XCTAssertNil(r1.reasoningText, "Empty omitted thinking text should map to nil reasoningText")
        XCTAssertEqual(r1.toolCalls.count, 1)
        XCTAssertEqual(r1.toolCalls.first?.id, "toolu_s55_1")

        let r2 = try await client55.sendTurn(
            systemPrompt: "sys <turn_metadata>turn 2</turn_metadata>",
            input: ConversationStepInput(
                userPrompt: nil,
                frame: frame,
                accessibilityText: "ax2",
                toolFeedback: [(callID: "toolu_s55_1", name: "click_mouse", result: "Clicked (640, 360)")]
            )
        )
        XCTAssertEqual(turn55Calls, 2, "Turn 2 on claude-sonnet-5-5 must succeed on first attempt with zero 400 retries")
        XCTAssertEqual(r2.assistantText, "Clicked the target button.")
        XCTAssertEqual(r2.reasoningText, "Verified click succeeded.")

        let turn2ReqBody = try XCTUnwrap(ReviewMockURLProtocol.lock.withLock { ReviewMockURLProtocol.capturedRequests.last?.body })
        let turn2Payload = try XCTUnwrap(JSONSerialization.jsonObject(with: turn2ReqBody) as? [String: Any])
        XCTAssertEqual((turn2Payload["thinking"] as? [String: Any])?["type"] as? String, "adaptive")
        XCTAssertEqual((turn2Payload["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        let turn2Msgs = try XCTUnwrap(turn2Payload["messages"] as? [[String: Any]])
        XCTAssertEqual(turn2Msgs.compactMap { $0["role"] as? String }, ["user", "assistant", "user"])
        let msg1Blocks = try XCTUnwrap(turn2Msgs[1]["content"] as? [[String: Any]])
        XCTAssertFalse(msg1Blocks.contains(where: { ($0["type"] as? String) == "thinking" || ($0["type"] as? String) == "redacted_thinking" }),
                       "Invalidated prefix-bound thinking blocks must be stripped before Turn 2")
        XCTAssertEqual(msg1Blocks.map { $0["type"] as? String }, ["tool_use"], "tool_use block must remain intact")
        let msg2Blocks = try XCTUnwrap(turn2Msgs[2]["content"] as? [[String: Any]])
        XCTAssertTrue(msg2Blocks.contains(where: { ($0["type"] as? String) == "tool_result" && ($0["tool_use_id"] as? String) == "toolu_s55_1" }))

        // 2. Defensive HTTP 400 `Invalid 'signature' in 'thinking'` recovery on claude-sonnet-4-6 / gateways:
        //    Even when thinking blocks are kept initially, a 400 signature mismatch strips them and recovers automatically.
        let sonnet46 = EngineProfile(
            name: "Anthropic Sonnet 4.6",
            provider: .anthropic,
            baseURL: "https://mock.anthropic.local/v1",
            model: "claude-sonnet-4-6",
            reasoningEffort: .high
        )
        let client46 = VisionTurnClient(
            profile: sonnet46,
            apiKey: "sk-ant-test",
            sessionConfiguration: makeMockSessionConfig()
        )

        var turn46Calls = 0
        ReviewMockURLProtocol.reset { req in
            turn46Calls += 1
            if turn46Calls == 1 {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = #"{"content":[{"type":"thinking","thinking":"Inspecting screen","signature":"sig_46_proxy"},{"type":"tool_use","id":"toolu_46_1","name":"finish_task","input":{"summary":"Step 1"}}],"usage":{"input_tokens":100,"output_tokens":40}}"#
                return (resp, Data(body.utf8))
            }
            if turn46Calls == 2 {
                // Simulate upstream 400 Invalid 'signature' in 'thinking' block
                let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                let err = #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0: Invalid `signature` in `thinking` block. The block is bound to a different conversation."}}"#
                return (resp, Data(err.utf8))
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"content":[{"type":"text","text":"Recovered after stripping invalid signature"}],"usage":{"input_tokens":120,"output_tokens":30}}"#.utf8))
        }

        _ = try await client46.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Turn 1", frame: frame, accessibilityText: "ax")
        )
        let recovered46 = try await client46.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(
                userPrompt: "Turn 2",
                frame: frame,
                accessibilityText: "ax2",
                toolFeedback: [(callID: "toolu_46_1", name: "finish_task", result: "Done")]
            )
        )
        XCTAssertEqual(turn46Calls, 3, "Expected Turn 1 + Turn 2 initial 400 + automatic cleaned retry")
        XCTAssertEqual(recovered46.assistantText, "Recovered after stripping invalid signature")

        let retry46Body = try XCTUnwrap(ReviewMockURLProtocol.lock.withLock { ReviewMockURLProtocol.capturedRequests.last?.body })
        let retry46Payload = try XCTUnwrap(JSONSerialization.jsonObject(with: retry46Body) as? [String: Any])
        let retry46Msgs = try XCTUnwrap(retry46Payload["messages"] as? [[String: Any]])
        let retry46AssistantBlocks = try XCTUnwrap(retry46Msgs[1]["content"] as? [[String: Any]])
        XCTAssertFalse(retry46AssistantBlocks.contains(where: { ($0["type"] as? String) == "thinking" }))
        XCTAssertEqual(retry46AssistantBlocks.map { $0["type"] as? String }, ["tool_use"])

        // 3. Unsupported thinking config fallback is persisted so subsequent turns do not repeat 400 round-trips
        let proxyProfile = EngineProfile(
            name: "Proxy Claude",
            provider: .anthropic,
            baseURL: "https://mock.anthropic.local/v1",
            model: "claude-sonnet-5-5",
            reasoningEffort: .medium
        )
        let proxyClient = VisionTurnClient(
            profile: proxyProfile,
            apiKey: "sk-proxy",
            sessionConfiguration: makeMockSessionConfig()
        )
        var proxyCalls = 0
        ReviewMockURLProtocol.reset { req in
            proxyCalls += 1
            if proxyCalls == 1 {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"output_config: Extra inputs are not permitted"}}"#.utf8))
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"content":[{"type":"text","text":"Proxy OK"}],"usage":{"input_tokens":50,"output_tokens":10}}"#.utf8))
        }
        let p1 = try await proxyClient.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Hello", frame: frame, accessibilityText: "ax")
        )
        XCTAssertEqual(p1.assistantText, "Proxy OK")
        XCTAssertEqual(proxyCalls, 2)
        let p2 = try await proxyClient.sendTurn(
            systemPrompt: "sys",
            input: ConversationStepInput(userPrompt: "Follow-up", frame: frame, accessibilityText: "ax")
        )
        XCTAssertEqual(p2.assistantText, "Proxy OK")
        XCTAssertEqual(proxyCalls, 3, "Persisted omitAnthropicThinkingConfig avoids repeating 400 on Turn 2")
        let p2Body = try XCTUnwrap(ReviewMockURLProtocol.lock.withLock { ReviewMockURLProtocol.capturedRequests.last?.body })
        let p2Payload = try XCTUnwrap(JSONSerialization.jsonObject(with: p2Body) as? [String: Any])
        XCTAssertNil(p2Payload["thinking"])
        XCTAssertNil(p2Payload["output_config"])
        XCTAssertGreaterThanOrEqual((p2Payload["max_tokens"] as? Int) ?? 0, 4096)
    }
}
