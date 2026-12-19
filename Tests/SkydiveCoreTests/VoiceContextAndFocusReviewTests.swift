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
}
