import CoreGraphics
import DesktopControl
import Foundation
import SkydiveSupport
import XCTest
@testable import SkydiveTransceiver

final class ModelPresetsAndParserRegressionTests: XCTestCase {
    func testModelPresetCatalogHygieneAndCategories() {
        let presets = ModelPresetCatalog.all
        XCTAssertEqual(presets.count, 7)

        let allowedLocalPorts: Set<Int> = [11434, 1234, 8000]
        for preset in presets {
            XCTAssertFalse(preset.id.isEmpty)
            XCTAssertFalse(preset.title.isEmpty)
            XCTAssertFalse(preset.model.isEmpty)
            let url = URL(string: preset.baseURL)
            XCTAssertNotNil(url, "Invalid URL for \(preset.id): \(preset.baseURL)")
            if preset.category == .localOffline {
                XCTAssertEqual(url?.host, "127.0.0.1")
                XCTAssertTrue(allowedLocalPorts.contains(url?.port ?? -1), "Unexpected local port in \(preset.baseURL)")
                XCTAssertLessThanOrEqual(preset.recommendedMaxCaptureDimension, 1024)
            } else if preset.category == .realtimeVoice {
                XCTAssertEqual(url?.scheme, "wss", "Expected wss scheme for realtime preset \(preset.id)")
            } else {
                XCTAssertEqual(url?.scheme, "https", "Expected https scheme for cloud preset \(preset.id)")
            }
            let profile = preset.makeProfile()
            XCTAssertEqual(profile.baseURL, preset.baseURL)
            XCTAssertEqual(profile.model, preset.model)
            XCTAssertEqual(profile.provider, preset.provider)
            let secondProfile = preset.makeProfile()
            XCTAssertNotEqual(profile.id, secondProfile.id)
        }

        let categoriesWithPresets = Set(presets.map(\.category))
        XCTAssertEqual(categoriesWithPresets, Set(ModelPreset.Category.allCases))
    }

    func testPresetURLBuildersProduceValidProviderEndpoints() throws {
        let anthropicPreset = try XCTUnwrap(ModelPresetCatalog.all.first { $0.id == "anthropic-claude" })
        let anthropicRequest = try VisionTurnClient.buildAnthropicMessagesRequest(
            profile: anthropicPreset.makeProfile(),
            apiKey: "test-key",
            systemPrompt: "sys",
            messages: [["role": "user", "content": "hi"]]
        )
        XCTAssertEqual(anthropicRequest.url?.absoluteString, "https://api.anthropic.com/v1/messages")

        let openaiRealtimePreset = try XCTUnwrap(ModelPresetCatalog.all.first { $0.id == "openai-realtime-ga" })
        let realtimeProfile = openaiRealtimePreset.makeProfile()
        let realtimeRequest = try RealtimeVoiceTransceiver.buildOpenAIRealtimeURLRequest(
            baseURL: realtimeProfile.baseURL,
            model: realtimeProfile.model,
            apiKey: "test-key"
        )
        let realtimeURL = try XCTUnwrap(realtimeRequest.url)
        XCTAssertEqual(realtimeURL.scheme, "wss")
        XCTAssertEqual(realtimeURL.host, "api.openai.com")
        XCTAssertEqual(realtimeURL.path, "/v1/realtime")
        let queryItems = URLComponents(url: realtimeURL, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(queryItems?.first(where: { $0.name == "model" })?.value, "gpt-realtime")

        let geminiLivePreset = try XCTUnwrap(ModelPresetCatalog.all.first { $0.id == "google-gemini-live" })
        XCTAssertEqual(geminiLivePreset.baseURL, EngineProviderKind.geminiLive.defaultBaseURL)
    }

    func testExtractEmulatedToolCallPayloadsQuirks() {
        let fixture = #"""
        <tool_call>{"name":"click_mouse","arguments":{"x":120,"y":240,}}</tool_call>
        <function_call>```json
        {"name":"move_mouse","parameters":{"x":300,"y":400,}}
        ```</function_call>
        [TOOL_CALL]{"name":"type_text","arguments":"{\"text\":\"hello\"}"}[/TOOL_CALL]
        """#

        let payloads = ModelCapabilityEmulator.extractEmulatedToolCallPayloads(from: fixture)
        XCTAssertEqual(payloads.count, 3)
        XCTAssertEqual(payloads[0].name, "click_mouse")
        XCTAssertEqual(payloads[1].name, "move_mouse")
        XCTAssertEqual(payloads[2].name, "type_text")
        XCTAssertEqual(payloads[2].arguments["text"] as? String, "hello")

        let actions = VisionTurnClient.extractInlineActions(from: fixture, pictureSize: CGSize(width: 1280, height: 720))
        XCTAssertEqual(actions.count, 3)
    }

    func testExtractInlineActionsFencedJSONInsideFunctionCallEmitsOnce() {
        let fixture = #"""
        <function_call>```json
        {"name":"click_mouse","arguments":{"x":120,"y":240}}
        ```</function_call>
        """#
        let actions = VisionTurnClient.extractInlineActions(from: fixture, pictureSize: CGSize(width: 1280, height: 720))
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions.first, .click(button: .left, count: .single, point: CGPoint(x: 120, y: 240)))
    }

    func testExtractInlineActionsPreservesRepeatedIdenticalToolCalls() {
        let fixture = #"""
        <tool_call>{"name":"press_key","arguments":{"key":"down"}}</tool_call>
        <tool_call>{"name":"press_key","arguments":{"key":"down"}}</tool_call>
        """#
        let actions = VisionTurnClient.extractInlineActions(from: fixture, pictureSize: CGSize(width: 1280, height: 720))
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[0], .press(key: "down"))
        XCTAssertEqual(actions[1], .press(key: "down"))
    }

    func testExtractInlineActionsSkydiveBlockBeforeToolCallParsesBothWithoutDuplicates() {
        let fixture = #"""
        ```skydive
        move 100,200
        ```
        <tool_call>{"name":"click_mouse","arguments":{"x":100,"y":200}}</tool_call>
        """#
        let actions = VisionTurnClient.extractInlineActions(from: fixture, pictureSize: CGSize(width: 1280, height: 720))
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[0], .move(point: CGPoint(x: 100, y: 200), speed: nil))
        XCTAssertEqual(actions[1], .click(button: .left, count: .single, point: CGPoint(x: 100, y: 200)))
    }

    func testFormatAttachmentsForTextOnlyModel() {
        let imageAttachment = ComposerAttachment(
            kind: .image,
            displayName: "screenshot.png",
            mimeType: "image/png",
            byteCount: 2048,
            imageJPEGData: Data([0xFF, 0xD8, 0xFF])
        )
        let textAttachment = ComposerAttachment(
            kind: .file,
            displayName: "notes.txt",
            mimeType: "text/plain",
            byteCount: 12,
            textPreview: "hello world"
        )

        let formatted = ModelCapabilityEmulator.formatAttachmentsForTextOnlyModel([imageAttachment, textAttachment])
        XCTAssertTrue(formatted.contains("[Attached image: screenshot.png"), formatted)
        XCTAssertTrue(formatted.contains("omitted in text-only Accessibility mode"), formatted)
        XCTAssertTrue(formatted.contains("<attached_file name=\"notes.txt\">"), formatted)
        XCTAssertTrue(formatted.contains("hello world"), formatted)
    }
}
