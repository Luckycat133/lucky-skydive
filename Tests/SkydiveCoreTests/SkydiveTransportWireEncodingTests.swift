import CoreGraphics
import Foundation
@testable import SkydiveSupport
@testable import SkydiveTransceiver
import XCTest

final class SkydiveTransportWireEncodingTests: XCTestCase {
    func testAttachedFileBlockEscapesAndTruncates() {
        let attachment = ComposerAttachment(
            id: UUID(),
            kind: .textFile,
            displayName: "notes & \"draft\".txt",
            mimeType: "text/plain",
            byteCount: 20_000,
            fileURL: URL(fileURLWithPath: "/tmp/notes.txt"),
            imageJPEGData: nil,
            textPreview: "hello"
        )
        let rendered = VisionTurnClient.formatAttachedFileBlock(for: attachment)
        XCTAssertTrue(rendered.contains("<attached_file name=\"notes &amp; &quot;draft&quot;.txt\">"))
        XCTAssertTrue(rendered.contains("[Truncated at 16 KB of"))
        XCTAssertTrue(rendered.contains("</attached_file>"))
    }

    func testOpenAIAndAnthropicRequestBuildersRoundTripJSON() throws {
        let profile = EngineProfile(
            id: UUID(),
            name: "Test",
            provider: .openAICompatible,
            baseURL: "https://api.openai..com/v1](https://api.openai.com/v1)",
            model: "gpt-4o",
            reasoningEffort: .medium
        )
        let messages: [[String: Any]] = [
            ["role": "user", "content": "hello"]
        ]

        let openAIReq = try VisionTurnClient.buildOpenAIChatRequest(
            profile: profile,
            apiKey: "sk-test",
            messages: messages
        )
        XCTAssertEqual(openAIReq.httpMethod, "POST")
        XCTAssertEqual(openAIReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        let openAIBody: Data = try XCTUnwrap(openAIReq.httpBody)
        let openAIJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: openAIBody) as? [String: Any])
        XCTAssertEqual(openAIJSON["model"] as? String, "gpt-4o")

        var anthropicProfile = profile
        anthropicProfile.provider = .anthropic
        anthropicProfile.baseURL = "https://api.anthropic.com/v1"
        anthropicProfile.model = "claude-sonnet-4-5"
        let anthropicReq = try VisionTurnClient.buildAnthropicMessagesRequest(
            profile: anthropicProfile,
            apiKey: "sk-ant-test",
            systemPrompt: "system",
            messages: messages
        )
        XCTAssertEqual(anthropicReq.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        let anthropicBody: Data = try XCTUnwrap(anthropicReq.httpBody)
        let anthropicJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: anthropicBody) as? [String: Any])
        XCTAssertEqual(anthropicJSON["model"] as? String, "claude-sonnet-4-5")
    }

    func testOpenAIChatCompletionResponseParsesTextAndUsage() throws {
        let payload: [String: Any] = [
            "model": "gpt-4o-mini",
            "choices": [
                [
                    "message": [
                        "role": "assistant",
                        "content": "<think>internal</think>Done."
                    ]
                ]
            ],
            "usage": [
                "prompt_tokens": 120,
                "completion_tokens": 30,
                "prompt_tokens_details": ["cached_tokens": 64]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let (turn, rawMessage) = try VisionTurnClient.parseOpenAIChatCompletionResponse(
            data: data,
            pictureSize: CGSize(width: 1440, height: 900),
            latencyMs: 12.5
        )
        XCTAssertEqual(turn.assistantText, "Done.")
        XCTAssertEqual(turn.reasoningText, "internal")
        XCTAssertEqual(turn.inputTokens, 120)
        XCTAssertEqual(turn.outputTokens, 30)
        XCTAssertEqual(turn.cachedTokens, 64)
        XCTAssertEqual(rawMessage["role"] as? String, "assistant")
    }
}
