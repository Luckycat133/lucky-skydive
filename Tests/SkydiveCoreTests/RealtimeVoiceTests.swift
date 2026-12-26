import AccessibilitySupport
import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import ImageIO
import Metal
import SkydiveSupport
import SkydiveTransceiver
import SkyPermissions
import UniformTypeIdentifiers
import XCTest

final class RealtimeVoiceTests: XCTestCase {
    private func makeToolCall(id: String, name: String = "move_mouse") -> ProposedToolCall {
        ProposedToolCall(
            id: id,
            name: name,
            action: .move(point: CGPoint(x: 100, y: 200), speed: nil),
            rawArgumentsJSON: #"{"x":100,"y":200}"#
        )
    }
    func testVoiceToolQueueStateFIFOAndBatchCompletion() {
        var queue = VoiceToolQueueState()
        XCTAssertFalse(queue.isAgentActing)
        XCTAssertFalse(queue.shouldTriggerResponse)

        let c1 = makeToolCall(id: "c1")
        let c2 = makeToolCall(id: "c2", name: "click_mouse")
        XCTAssertEqual(queue.enqueue(c1), .enqueued(shouldStartWorker: true))
        XCTAssertEqual(queue.enqueue(c2), .enqueued(shouldStartWorker: false))
        XCTAssertEqual(queue.pendingCount, 2)

        let first = queue.dequeueNext()
        XCTAssertEqual(first?.id, "c1")
        XCTAssertTrue(queue.isAgentActing)
        XCTAssertEqual(queue.pendingCount, 1)
        XCTAssertFalse(queue.shouldTriggerResponse)

        queue.completeCurrent(didSendOutput: true)
        XCTAssertFalse(queue.isAgentActing)
        XCTAssertFalse(queue.shouldTriggerResponse, "Batch is not complete while c2 is still queued")

        let second = queue.dequeueNext()
        XCTAssertEqual(second?.id, "c2")
        XCTAssertTrue(queue.isAgentActing)
        XCTAssertEqual(queue.pendingCount, 0)

        queue.completeCurrent(didSendOutput: true)
        XCTAssertFalse(queue.isAgentActing)
        XCTAssertTrue(queue.shouldTriggerResponse)

        XCTAssertTrue(queue.consumeResponseTrigger())
        XCTAssertFalse(queue.shouldTriggerResponse)
        XCTAssertFalse(queue.consumeResponseTrigger())
    }

    func testVoiceToolQueueStateInterruptionDrainsAndSuppressesUntilNextTurn() {
        var queue = VoiceToolQueueState()
        _ = queue.enqueue(makeToolCall(id: "c1"))
        _ = queue.enqueue(makeToolCall(id: "c2"))
        _ = queue.enqueue(makeToolCall(id: "c3"))

        XCTAssertEqual(queue.dequeueNext()?.id, "c1")
        XCTAssertTrue(queue.isAgentActing)

        let drained = queue.interrupt()
        XCTAssertEqual(drained.map(\.id), ["c2", "c3"])
        XCTAssertEqual(queue.pendingCount, 0)
        XCTAssertFalse(queue.isAgentActing)
        XCTAssertTrue(queue.interruptedUntilNextTurn)
        XCTAssertFalse(queue.shouldTriggerResponse)

        // Late completion from unwinding worker must not trigger a response.
        queue.completeCurrent(didSendOutput: true)
        XCTAssertFalse(queue.shouldTriggerResponse)

        // New tool calls arriving while interrupted are suppressed.
        XCTAssertEqual(queue.enqueue(makeToolCall(id: "c4")), .suppressed)
        XCTAssertEqual(queue.pendingCount, 0)
        XCTAssertNil(queue.dequeueNext())

        // A new user turn re-arms the queue.
        queue.beginNextUserTurn()
        XCTAssertFalse(queue.interruptedUntilNextTurn)
        XCTAssertEqual(queue.enqueue(makeToolCall(id: "c5")), .enqueued(shouldStartWorker: true))
        XCTAssertEqual(queue.dequeueNext()?.id, "c5")
    }

    // MARK: - OpenAI Realtime GA & Gemini Live Batched Tool Responses

    func testOpenAIRealtimeGAURLRequestOmitsLegacyBetaHeader() throws {
        let req = try RealtimeVoiceTransceiver.buildOpenAIRealtimeURLRequest(
            baseURL: "wss://api.openai.com/v1/realtime",
            model: "gpt-realtime",
            apiKey: "sk-test-token"
        )
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-token")
        XCTAssertNil(req.value(forHTTPHeaderField: "OpenAI-Beta"))
        XCTAssertTrue(req.url?.absoluteString.contains("model=gpt-realtime") == true)
    }

    func testOpenAIRealtimeGASessionUpdatePayloadSchema() throws {
        let payload = RealtimeVoiceTransceiver.buildOpenAISessionUpdatePayload(
            systemPrompt: "Control macOS safely.",
            voiceName: "verse"
        )

        // Verify valid JSON serialization
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(decoded["type"] as? String, "session.update")
        let session = try XCTUnwrap(decoded["session"] as? [String: Any])
        XCTAssertEqual(session["type"] as? String, "realtime")
        XCTAssertEqual(session["instructions"] as? String, "Control macOS safely.")
        XCTAssertEqual(session["tool_choice"] as? String, "auto")

        let tools = try XCTUnwrap(session["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 16)

        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        let inputFmt = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(inputFmt["type"] as? String, "audio/pcm")
        XCTAssertEqual(inputFmt["rate"] as? Int, 24_000)

        let transcription = try XCTUnwrap(input["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["model"] as? String, "gpt-4o-mini-transcribe")

        let output = try XCTUnwrap(audio["output"] as? [String: Any])
        let outputFmt = try XCTUnwrap(output["format"] as? [String: Any])
        XCTAssertEqual(outputFmt["type"] as? String, "audio/pcm")
        XCTAssertEqual(outputFmt["rate"] as? Int, 24_000)
        XCTAssertEqual(output["voice"] as? String, "verse")
    }

    func testOpenAIRealtimeEventParserSupportsGAAndLegacyBetaEvents() {
        let pcmSample = Data([0x01, 0x02, 0x03, 0x04])
        let b64 = pcmSample.base64EncodedString()
        let size = CGSize(width: 1440, height: 900)

        for audioType in ["response.output_audio.delta", "response.audio.delta"] {
            let ev = RealtimeVoiceTransceiver.parseOpenAIRealtimeEvent(["type": audioType, "delta": b64], pictureSize: size)
            if case .audioDeltaPCM16(let data, let rate)? = ev {
                XCTAssertEqual(data, pcmSample)
                XCTAssertEqual(rate, 24_000)
            } else {
                XCTFail("Expected audioDeltaPCM16 for \(audioType)")
            }
        }

        for transcriptType in ["response.output_audio_transcript.delta", "response.audio_transcript.delta"] {
            let ev = RealtimeVoiceTransceiver.parseOpenAIRealtimeEvent(["type": transcriptType, "delta": "Hello"], pictureSize: size)
            if case .assistantTranscriptDelta(let delta)? = ev {
                XCTAssertEqual(delta, "Hello")
            } else {
                XCTFail("Expected assistantTranscriptDelta for \(transcriptType)")
            }
        }

        // Benign prune errors are suppressed; real errors surface.
        XCTAssertNil(RealtimeVoiceTransceiver.parseOpenAIRealtimeEvent([
            "type": "error",
            "error": ["event_id": "sdprune_abc", "message": "already deleted"]
        ], pictureSize: size))
        if case .error(let msg)? = RealtimeVoiceTransceiver.parseOpenAIRealtimeEvent([
            "type": "error",
            "error": ["message": "Rate limited"]
        ], pictureSize: size) {
            XCTAssertEqual(msg, "Rate limited")
        } else {
            XCTFail("Expected surfaced error")
        }
    }

    func testGeminiLiveBatchedToolResponsePayloadWireJSON() throws {
        let items = [
            GeminiFunctionResponseItem(id: "call_1", name: "move_mouse", output: "OK: moved"),
            GeminiFunctionResponseItem(id: "call_2", name: "click_mouse", output: "OK: clicked")
        ]
        let payload = RealtimeVoiceTransceiver.buildGeminiToolResponsePayload(responses: items)
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        let toolResponse = try XCTUnwrap(decoded["toolResponse"] as? [String: Any])
        let functionResponses = try XCTUnwrap(toolResponse["functionResponses"] as? [[String: Any]])
        XCTAssertEqual(functionResponses.count, 2)

        XCTAssertEqual(functionResponses[0]["id"] as? String, "call_1")
        XCTAssertEqual(functionResponses[0]["name"] as? String, "move_mouse")
        XCTAssertEqual((functionResponses[0]["response"] as? [String: Any])?["result"] as? String, "OK: moved")

        XCTAssertEqual(functionResponses[1]["id"] as? String, "call_2")
        XCTAssertEqual(functionResponses[1]["name"] as? String, "click_mouse")
        XCTAssertEqual((functionResponses[1]["response"] as? [String: Any])?["result"] as? String, "OK: clicked")
    }

    func testGeminiLiveTransceiverBuffersAndFlushesToolOutputs() async {
        let profile = EngineProfile(name: "Gemini Live", provider: .geminiLive)
        let transceiver = RealtimeVoiceTransceiver(profile: profile, apiKey: "test-key")

        let initialCount = await transceiver.bufferedGeminiToolResponseCount
        XCTAssertEqual(initialCount, 0)

        await transceiver.sendToolOutput(callID: "g1", name: "move_mouse", output: "OK 1", triggerResponse: false)
        await transceiver.sendToolOutput(callID: "g2", name: "click_mouse", output: "OK 2", triggerResponse: false)
        let bufferedCount = await transceiver.bufferedGeminiToolResponseCount
        XCTAssertEqual(bufferedCount, 2)

        await transceiver.createResponse()
        let afterFlushCount = await transceiver.bufferedGeminiToolResponseCount
        XCTAssertEqual(afterFlushCount, 0)

        // triggerResponse: true flushes immediately
        await transceiver.sendToolOutput(callID: "g3", name: "wait", output: "OK 3", triggerResponse: true)
        let afterImmediateCount = await transceiver.bufferedGeminiToolResponseCount
        XCTAssertEqual(afterImmediateCount, 0)

        // cancelResponse discards buffered outputs
        await transceiver.sendToolOutput(callID: "g4", name: "press_key", output: "OK 4", triggerResponse: false)
        let beforeCancelCount = await transceiver.bufferedGeminiToolResponseCount
        XCTAssertEqual(beforeCancelCount, 1)
        await transceiver.cancelResponse()
        let afterCancelCount = await transceiver.bufferedGeminiToolResponseCount
        XCTAssertEqual(afterCancelCount, 0)
    }

    // MARK: - Live E2E Runtime Hardening (Worker C)

    func testRealtimeVoiceTransceiverReasoningEffortInstructions() throws {
        let openAIPro = RealtimeVoiceTransceiver.buildOpenAISessionUpdatePayload(
            systemPrompt: "Control macOS.",
            voiceName: "verse",
            reasoningEffort: .pro
        )
        let session = try XCTUnwrap(openAIPro["session"] as? [String: Any])
        let proInstructions = try XCTUnwrap(session["instructions"] as? String)
        XCTAssertTrue(proInstructions.hasPrefix("Control macOS."))
        XCTAssertTrue(proInstructions.contains("Reasoning depth: Pro"))

        let geminiInstant = RealtimeVoiceTransceiver.buildGeminiLiveSetupPayload(
            model: "models/gemini-2.0-flash-exp",
            voiceName: "Aoede",
            systemPrompt: "Control macOS.",
            reasoningEffort: .none
        )
        let setup = try XCTUnwrap(geminiInstant["setup"] as? [String: Any])
        let sysInst = try XCTUnwrap(setup["systemInstruction"] as? [String: Any])
        let parts = try XCTUnwrap(sysInst["parts"] as? [[String: Any]])
        let instantText = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertTrue(instantText.contains("Reasoning depth: Instant"))
    }
}


