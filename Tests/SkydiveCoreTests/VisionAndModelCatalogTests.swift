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

final class VisionAndModelCatalogTests: XCTestCase {
    func testVisionTurnClientParsingAndLocalGatewayFallback() throws {
        let viewport = CGSize(width: 1440, height: 900)

        // 1. OpenAI tool_calls with stringified arguments + content: null (standard loopback gateway shape)
        let openAIPayload = #"""
        {
          "id": "chatcmpl-test",
          "model": "gemini-4-auto",
          "choices": [{
            "index": 0,
            "message": {
              "role": "assistant",
              "content": null,
              "tool_calls": [
                {
                  "id": "toolu_1",
                  "type": "function",
                  "function": {
                    "name": "draw_on_screen",
                    "arguments": "{\"shape\":\"circle\",\"x\":720,\"y\":450,\"width\":120,\"color\":\"#3566F0\"}"
                  }
                },
                {
                  "id": "toolu_2",
                  "type": "function",
                  "function": {
                    "name": "task_complete",
                    "arguments": "{\"summary\":\"Highlighted center.\"}"
                  }
                }
              ]
            },
            "finish_reason": "tool_calls"
          }],
          "usage": {"prompt_tokens": 300, "completion_tokens": 40}
        }
        """#
        let parsed = try VisionTurnClient.parseOpenAIChatCompletionResponse(
            data: Data(openAIPayload.utf8),
            pictureSize: viewport,
            latencyMs: 120
        )
        XCTAssertEqual(parsed.response.toolCalls.count, 2)
        XCTAssertEqual(parsed.response.effectiveModel, "gemini-4-auto")
        XCTAssertEqual(parsed.response.inputTokens, 300)
        XCTAssertEqual(parsed.response.outputTokens, 40)

        if case .draw(let circle) = parsed.response.toolCalls[0].action {
            XCTAssertEqual(circle.kind, .circle)
            XCTAssertEqual(circle.points.first, CGPoint(x: 720, y: 450))
            XCTAssertEqual(circle.radius, 60)
            XCTAssertEqual(circle.pictureSize, viewport)
        } else {
            XCTFail("Expected draw circle from draw_on_screen")
        }
        XCTAssertEqual(parsed.response.toolCalls[1].action, .stop(summary: "Highlighted center."))

        // 2. Arrow & freehand adaptation on draw_on_screen
        let arrowAction = VisionTurnClient.parseToolCallCompatible(
            name: "draw_on_screen",
            arguments: ["shape": "arrow", "x1": 100, "y1": 100, "x2": 300, "y2": 200, "color": "red"],
            pictureSize: viewport
        )
        if case .draw(let arrow) = arrowAction {
            XCTAssertEqual(arrow.kind, .polyline)
            XCTAssertGreaterThanOrEqual(arrow.points.count, 4)
            XCTAssertEqual(arrow.pictureSize, viewport)
        } else {
            XCTFail("Expected polyline arrow")
        }

        let freehandAction = VisionTurnClient.parseToolCallCompatible(
            name: "draw_on_screen",
            arguments: ["shape": "freehand", "points": [["x": 10, "y": 20], ["x": 50, "y": 60]], "color": "blue"],
            pictureSize: viewport
        )
        if case .ink(let stroke) = freehandAction {
            XCTAssertEqual(stroke.tool, .pen)
            XCTAssertEqual(stroke.points.count, 2)
        } else {
            XCTFail("Expected ink stroke from freehand")
        }

        // 3. Mixed prose + fenced Skydive DSL + function-style DSL (no false positive on English prose)
        let mixedContent = """
        Sure, let's click the Save button and highlight the area first.
        ```skydive
        circle 300,400,45 #3566F0 width 3
        click left 300,400
        ```
        Then finish with:
        task_complete(summary="Saved file")
        """
        let inline = VisionTurnClient.extractInlineActions(from: mixedContent, pictureSize: viewport)
        XCTAssertEqual(inline.count, 3)
        if case .draw(let c) = inline[0] {
            XCTAssertEqual(c.kind, .circle)
            XCTAssertEqual(c.pictureSize, viewport)
        } else {
            XCTFail("Expected circle inline action")
        }
        XCTAssertEqual(inline[1], .click(button: .left, count: .single, point: CGPoint(x: 300, y: 400)))
        XCTAssertEqual(inline[2], .stop(summary: "Saved file"))

        // Plain English prose mentioning "click" or "stop" must not trigger phantom commands
        let proseOnly = "Please click the button when you are ready, or stop anytime."
        XCTAssertTrue(VisionTurnClient.extractInlineActions(from: proseOnly, pictureSize: viewport).isEmpty)

        // 4. Local gateway capability-unavailable fallback (gemini-4-hydrogen -> gemini-4-auto)
        let err502 = Data(#"{"error":{"type":"api_error","message":"The requested model or capability is unavailable."}}"#.utf8)
        XCTAssertEqual(
            VisionTurnClient.localVisionFallbackModel(
                statusCode: 502,
                responseBody: err502,
                baseURL: "http://127.0.0.1:8080/v1",
                attemptedModel: "gemini-4-hydrogen"
            ),
            "gemini-4-auto"
        )
        XCTAssertNil(
            VisionTurnClient.localVisionFallbackModel(
                statusCode: 502,
                responseBody: err502,
                baseURL: "https://api.openai.com/v1",
                attemptedModel: "gpt-4o"
            )
        )
        XCTAssertNil(
            VisionTurnClient.localVisionFallbackModel(
                statusCode: 502,
                responseBody: err502,
                baseURL: "http://127.0.0.1:8080/v1",
                attemptedModel: "gemini-4-auto"
            )
        )
    }
}

/// Interactive `SkyPermissions` guide tests: coordinate conversion, docking geometry,
/// stage transitions, Touch ID vs password copy, stale-entry recovery, and auto-advance.
final class SkyPermissionsGuideTests: XCTestCase {
    func testReasoningEffortSevenLevelsGaugeProgressAndWireMappings() {
        let expectedOrder: [ReasoningEffort] = [.none, .low, .medium, .high, .extraHigh, .max, .pro]
        XCTAssertEqual(ReasoningEffort.allCases, expectedOrder)
        XCTAssertEqual(ReasoningEffort.none.displayName, "Instant")
        XCTAssertEqual(ReasoningEffort.extraHigh.rawValue, "xhigh")

        // Strict monotonicity within (0, 1]
        var prevProgress = 0.0
        for effort in expectedOrder {
            let p = effort.gaugeProgress
            XCTAssertGreaterThan(p, prevProgress, "gaugeProgress must strictly increase at \(effort)")
            XCTAssertLessThanOrEqual(p, 1.0)
            prevProgress = p
        }
        XCTAssertEqual(ReasoningEffort.pro.gaugeProgress, 1.0, accuracy: 1e-9)

        // OpenAI / crouter reasoning_effort mapping
        XCTAssertNil(ReasoningEffort.none.openAIReasoningEffortValue)
        XCTAssertEqual(ReasoningEffort.low.openAIReasoningEffortValue, "low")
        XCTAssertEqual(ReasoningEffort.medium.openAIReasoningEffortValue, "medium")
        XCTAssertEqual(ReasoningEffort.high.openAIReasoningEffortValue, "high")
        XCTAssertEqual(ReasoningEffort.extraHigh.openAIReasoningEffortValue, "xhigh")
        XCTAssertEqual(ReasoningEffort.max.openAIReasoningEffortValue, "max")
        XCTAssertEqual(ReasoningEffort.pro.openAIReasoningEffortValue, "max")

        // Anthropic extended thinking budget monotonicity
        XCTAssertNil(ReasoningEffort.none.anthropicThinkingBudgetTokens)
        var prevBudget = 0
        for effort in expectedOrder.dropFirst() {
            let budget = effort.anthropicThinkingBudgetTokens ?? 0
            XCTAssertGreaterThan(budget, prevBudget, "Anthropic budget must strictly increase at \(effort)")
            prevBudget = budget
        }
        XCTAssertEqual(ReasoningEffort.pro.anthropicThinkingBudgetTokens, 16_384)
    }

    func testVisionTurnClientOpenAIReasoningEffortAndAnthropicThinkingPayloads() throws {
        // 1. OpenAI-compatible reasoning models (including local gateway & OpenRouter slugs) receive clamped reasoning_effort
        let reasoningModels: [(model: String, baseURL: String, expectedEffort: String)] = [
            ("o1", "https://api.openai.com/v1", "xhigh"),
            ("o3-mini", "https://api.openai.com/v1", "xhigh"),
            ("o4-mini", "https://api.openai.com/v1", "xhigh"),
            ("gpt-5", "https://api.openai.com/v1", "xhigh"),
            ("gemini-4-helium", "http://127.0.0.1:8080/v1", "high"),
            ("gemini-4-auto", "http://127.0.0.1:8080/v1", "low"),
            ("deepseek-reasoner", "https://api.deepseek.com/v1", "xhigh"),
            ("deepseek-r1", "https://openrouter.ai/api/v1", "xhigh"),
            ("deepseek/deepseek-r1", "https://openrouter.ai/api/v1", "xhigh"),
            ("qwq-32b", "https://openrouter.ai/api/v1", "xhigh"),
            ("qwen3-235b-a22b", "https://openrouter.ai/api/v1", "xhigh"),
            ("anthropic/claude-sonnet-4", "https://openrouter.ai/api/v1", "xhigh")
        ]

        for entry in reasoningModels {
            XCTAssertTrue(
                VisionTurnClient.supportsOpenAIReasoningEffort(model: entry.model, baseURL: entry.baseURL),
                "Expected reasoning_effort support for \(entry.model)"
            )
            let profile = EngineProfile(
                name: "Test",
                provider: .openAICompatible,
                baseURL: entry.baseURL,
                model: entry.model,
                reasoningEffort: .extraHigh
            )
            let payload = VisionTurnClient.reasoningEffortPayload(for: profile)
            XCTAssertEqual(payload["reasoning_effort"] as? String, entry.expectedEffort, "model=\(entry.model)")

            let req = try VisionTurnClient.buildOpenAIChatRequest(
                profile: profile,
                apiKey: "test-key",
                messages: [["role": "user", "content": "hi"]]
            )
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
            XCTAssertEqual(body["reasoning_effort"] as? String, entry.expectedEffort, "model=\(entry.model)")
        }

        // 2. `.none` (Instant) omits `reasoning_effort` when supported; clamps to `low` on Helium; non-reasoning models omit it
        let instantOpenAIProfile = EngineProfile(
            name: "Instant",
            provider: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            model: "o3-mini",
            reasoningEffort: .none
        )
        XCTAssertTrue(VisionTurnClient.reasoningEffortPayload(for: instantOpenAIProfile).isEmpty)

        let instantHeliumProfile = EngineProfile(
            name: "Instant Helium",
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:8080/v1",
            model: "gemini-4-helium",
            reasoningEffort: .none
        )
        XCTAssertEqual(VisionTurnClient.reasoningEffortPayload(for: instantHeliumProfile)["reasoning_effort"] as? String, "low")

        let gpt4oProfile = EngineProfile(
            name: "GPT-4o",
            provider: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o",
            reasoningEffort: .high
        )
        XCTAssertFalse(VisionTurnClient.supportsOpenAIReasoningEffort(model: "gpt-4o", baseURL: gpt4oProfile.baseURL))
        XCTAssertTrue(VisionTurnClient.reasoningEffortPayload(for: gpt4oProfile).isEmpty)

        // 3. Anthropic extended thinking budget & max_tokens > budget_tokens invariant
        let disabledAnthropic = VisionTurnClient.anthropicThinkingPayload(for: ReasoningEffort.none, maxTokens: 1200)
        XCTAssertEqual(disabledAnthropic["max_tokens"] as? Int, 1200)
        XCTAssertNil(disabledAnthropic["thinking"])

        for effort in ReasoningEffort.allCases where effort != .none {
            let payload = VisionTurnClient.anthropicThinkingPayload(for: effort, maxTokens: 1200)
            let maxTokens = try XCTUnwrap(payload["max_tokens"] as? Int)
            let thinking = try XCTUnwrap(payload["thinking"] as? [String: Any])
            XCTAssertEqual(thinking["type"] as? String, "enabled")
            let budget = try XCTUnwrap(thinking["budget_tokens"] as? Int)
            XCTAssertEqual(budget, effort.anthropicThinkingBudgetTokens)
            XCTAssertGreaterThan(maxTokens, budget, "Anthropic requires max_tokens > budget_tokens for \(effort)")
        }
    }

    private func makeSyntheticPNG(width: Int, height: Int, hasAlpha: Bool = true) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(CGColor(red: 0.21, green: 0.40, blue: 0.94, alpha: hasAlpha ? 0.65 : 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testVisionTurnClientMultimodalAttachmentPayloadsOpenAIAndAnthropic() throws {
        let png = try makeSyntheticPNG(width: 64, height: 64, hasAlpha: false)
        let imgAtt = try XCTUnwrap(ComposerAttachment.fromImageData(png, name: "diagram.png"))
        let textAtt = ComposerAttachment(
            kind: .textFile,
            displayName: "spec \"v1\" & notes.txt",
            mimeType: "text/plain",
            byteCount: 20_000,
            fileURL: URL(fileURLWithPath: "/tmp/spec.txt"),
            textPreview: "Line 1\nLine 2"
        )
        let binAtt = ComposerAttachment(
            kind: .file,
            displayName: "blob.dat",
            mimeType: "application/octet-stream",
            byteCount: 2048,
            fileURL: URL(fileURLWithPath: "/tmp/blob.dat")
        )

        let frame = CapturedFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pictureSize: CGSize(width: 1440, height: 900),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            displayID: 1,
            displayUUID: "MAIN-DISPLAY",
            cursorLocation: CGPoint(x: 500, y: 300)
        )

        let input: VisionTurnInput = VisionTurnInput(
            userPrompt: "Inspect the attached files",
            frame: frame,
            accessibilityText: "Focused: Finder",
            attachments: [imgAtt, textAtt, binAtt]
        )

        // 1. OpenAI user content blocks: header text + live screenshot + attached image_url + 2 attached_file text blocks
        let openAIBlocks = VisionTurnClient.buildOpenAIUserContentBlocks(for: input)
        XCTAssertEqual(openAIBlocks.count, 5)
        let headerText = try XCTUnwrap(openAIBlocks[0]["text"] as? String)
        XCTAssertTrue(headerText.contains("Inspect the attached files"))
        XCTAssertTrue(headerText.contains("diagram.png"))

        XCTAssertEqual(openAIBlocks[1]["type"] as? String, "image_url")
        XCTAssertEqual(openAIBlocks[2]["type"] as? String, "image_url")
        let attachedImageObj = try XCTUnwrap(openAIBlocks[2]["image_url"] as? [String: Any])
        let attachedImageURL = try XCTUnwrap(attachedImageObj["url"] as? String)
        XCTAssertTrue(attachedImageURL.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertTrue(attachedImageURL.contains(try XCTUnwrap(imgAtt.base64JPEG)))

        let textBlock = try XCTUnwrap(openAIBlocks[3]["text"] as? String)
        XCTAssertTrue(textBlock.contains("<attached_file name=\"spec &quot;v1&quot; &amp; notes.txt\">"))
        XCTAssertTrue(textBlock.contains("Line 1\nLine 2"))
        XCTAssertTrue(textBlock.contains("[Truncated at 16 KB of"))
        XCTAssertTrue(textBlock.contains("</attached_file>"))

        let binBlock = try XCTUnwrap(openAIBlocks[4]["text"] as? String)
        XCTAssertTrue(binBlock.contains("<attached_file name=\"blob.dat\">"))
        XCTAssertTrue(binBlock.contains("Binary file: application/octet-stream"))

        // 2. Anthropic user content blocks + request serialization
        let anthropicBlocks = VisionTurnClient.buildAnthropicUserContentBlocks(for: input)
        XCTAssertEqual(anthropicBlocks.count, 5)
        XCTAssertEqual(anthropicBlocks[1]["type"] as? String, "image")
        XCTAssertEqual(anthropicBlocks[2]["type"] as? String, "image")
        let anthSrc = try XCTUnwrap(anthropicBlocks[2]["source"] as? [String: Any])
        XCTAssertEqual(anthSrc["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(anthSrc["data"] as? String, imgAtt.base64JPEG)
        let anthText = try XCTUnwrap(anthropicBlocks[3]["text"] as? String)
        XCTAssertTrue(anthText.contains("<attached_file name=\"spec &quot;v1&quot; &amp; notes.txt\">"))

        let anthProfile = EngineProfile(
            name: "Claude",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514",
            reasoningEffort: .medium
        )
        let anthReq = try VisionTurnClient.buildAnthropicMessagesRequest(
            profile: anthProfile,
            apiKey: "test-key",
            systemPrompt: "Control macOS.",
            messages: [["role": "user", "content": anthropicBlocks]]
        )
        XCTAssertEqual(anthReq.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        let anthBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(anthReq.httpBody)) as? [String: Any])
        let msgs = try XCTUnwrap(anthBody["messages"] as? [[String: Any]])
        let firstContent = try XCTUnwrap(msgs.first?["content"] as? [[String: Any]])
        XCTAssertEqual(firstContent.count, 5)
    }

    func testModelCatalogClientParsesLocalGatewayPayloadAndFiltersNonChatModels() throws {
        let payload = #"""
        {
          "object": "list",
          "data": [
            {
              "id": "gemini-4-auto",
              "name": "Gemini 4 Auto",
              "context_length": 1000000,
              "max_output_tokens": 65536,
              "effort_levels": ["low"]
            },
            {
              "id": "gemini-4-helium",
              "name": "Gemini 4 Helium",
              "context_length": 1000000,
              "max_output_tokens": 65536,
              "effort_levels": ["low", "medium", "high"]
            },
            {
              "id": "gemini-4-neon",
              "display_name": "Gemini 4 Neon",
              "effort": { "supported_levels": ["low", "medium", "high"] }
            },
            {
              "id": "gemini-4-carbon",
              "effort_levels": ["low", "medium", "high"]
            },
            {
              "id": "imagen-4",
              "type": "image"
            },
            {
              "id": "text-embedding-004",
              "type": "embedding"
            },
            {
              "id": "gemini-batch-job",
              "batch_only": true
            },
            {
              "id": "tts-model",
              "output_modalities": ["audio"]
            }
          ]
        }
        """#

        let models = ModelCatalogClient.parseModelsPayload(Data(payload.utf8))
        XCTAssertEqual(models.map(\.id), ["gemini-4-auto", "gemini-4-helium", "gemini-4-neon", "gemini-4-carbon"])

        let auto = try XCTUnwrap(models.first(where: { $0.id == "gemini-4-auto" }))
        XCTAssertEqual(auto.displayName, "Gemini 4 Auto")
        XCTAssertEqual(auto.contextLength, 1_000_000)
        XCTAssertEqual(auto.maxOutputTokens, 65_536)
        XCTAssertEqual(auto.effortLevels, [.low])

        let helium = try XCTUnwrap(models.first(where: { $0.id == "gemini-4-helium" }))
        XCTAssertEqual(helium.displayName, "Gemini 4 Helium")
        XCTAssertEqual(helium.effortLevels, [.low, .medium, .high])

        let neon = try XCTUnwrap(models.first(where: { $0.id == "gemini-4-neon" }))
        XCTAssertEqual(neon.effortLevels, [.low, .medium, .high])

        let req = try ModelCatalogClient.buildModelsRequest(baseURL: "http://127.0.0.1:8080/v1/", apiKey: "  ")
        XCTAssertEqual(req.url?.absoluteString, "http://127.0.0.1:8080/v1/models")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))

        let authedReq = try ModelCatalogClient.buildModelsRequest(baseURL: "https://openrouter.ai/api/v1", apiKey: "sk-or-test")
        XCTAssertEqual(authedReq.url?.absoluteString, "https://openrouter.ai/api/v1/models")
        XCTAssertEqual(authedReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-test")
    }

    func testModelCatalogClientParsesCrouterTieredSuffixesAndThinkingLevels() throws {
        // 1. Bare family + tiered suffix variants (OpenAI-compatible router style)
        let bareAndTiered = #"""
        {
          "models": [
            { "id": "gemini-helium", "context_window": 200000 },
            { "id": "gemini-helium-low", "context_window": 200000 },
            { "id": "gemini-helium-medium", "context_window": 200000 },
            { "id": "gemini-helium-tiered-high", "context_window": 200000 },
            { "id": "gemini-helium-xhigh", "context_window": 200000 },
            { "id": "gemini-helium-tiered-max", "context_window": 200000 }
          ]
        }
        """#
        let collapsedBare = ModelCatalogClient.parseModelsPayload(Data(bareAndTiered.utf8))
        XCTAssertEqual(collapsedBare.count, 1)
        XCTAssertEqual(collapsedBare[0].id, "gemini-helium")
        XCTAssertEqual(collapsedBare[0].contextLength, 200_000)
        XCTAssertEqual(collapsedBare[0].effortLevels, [.low, .medium, .high, .extraHigh, .max])

        // 2. Variant-only list (no bare row) + standalone thinking_level.id model
        let variantsOnly = #"""
        [
          { "id": "gemini-helium-low", "max_tokens": 8192 },
          { "id": "gemini-helium-medium", "max_tokens": 8192 },
          { "id": "gemini-helium-tiered-high", "max_tokens": 8192 },
          { "id": "claude-sonnet-4", "thinking_level": { "id": "xhigh" } }
        ]
        """#
        let parsedVariants = ModelCatalogClient.parseModelsPayload(Data(variantsOnly.utf8))
        XCTAssertEqual(parsedVariants.map(\.id), ["gemini-helium", "claude-sonnet-4"])
        XCTAssertEqual(parsedVariants[0].effortLevels, [.low, .medium, .high])
        XCTAssertEqual(parsedVariants[0].maxOutputTokens, 8_192)
        XCTAssertEqual(parsedVariants[1].effortLevels, [.extraHigh])
    }

    func testReasoningEffortWireValuesFromWireValueAndClamping() {
        XCTAssertEqual(ReasoningEffort.crouterCanonicalOrder, [.low, .medium, .high, .extraHigh, .max])

        XCTAssertNil(ReasoningEffort.none.openAIReasoningEffortValue)
        XCTAssertEqual(ReasoningEffort.low.openAIReasoningEffortValue, "low")
        XCTAssertEqual(ReasoningEffort.medium.openAIReasoningEffortValue, "medium")
        XCTAssertEqual(ReasoningEffort.high.openAIReasoningEffortValue, "high")
        XCTAssertEqual(ReasoningEffort.extraHigh.openAIReasoningEffortValue, "xhigh")
        XCTAssertEqual(ReasoningEffort.max.openAIReasoningEffortValue, "max")
        XCTAssertEqual(ReasoningEffort.pro.openAIReasoningEffortValue, "max")

        XCTAssertEqual(ReasoningEffort.fromWireValue("NONE"), ReasoningEffort.none)
        XCTAssertEqual(ReasoningEffort.fromWireValue("off"), ReasoningEffort.none)
        XCTAssertEqual(ReasoningEffort.fromWireValue("Instant"), ReasoningEffort.none)
        XCTAssertEqual(ReasoningEffort.fromWireValue("low"), .low)
        XCTAssertEqual(ReasoningEffort.fromWireValue("MEDIUM"), .medium)
        XCTAssertEqual(ReasoningEffort.fromWireValue("high"), .high)
        XCTAssertEqual(ReasoningEffort.fromWireValue("xhigh"), .extraHigh)
        XCTAssertEqual(ReasoningEffort.fromWireValue("extra_high"), .extraHigh)
        XCTAssertEqual(ReasoningEffort.fromWireValue("extra-high"), .extraHigh)
        XCTAssertEqual(ReasoningEffort.fromWireValue("max"), .max)
        XCTAssertEqual(ReasoningEffort.fromWireValue("pro"), .pro)
        XCTAssertNil(ReasoningEffort.fromWireValue("unknown_tier"))

        let heliumLevels: [ReasoningEffort] = [.low, .medium, .high]
        XCTAssertEqual(ReasoningEffort.medium.clamped(to: heliumLevels), .medium)
        XCTAssertEqual(ReasoningEffort.extraHigh.clamped(to: heliumLevels), .high)
        XCTAssertEqual(ReasoningEffort.max.clamped(to: heliumLevels), .high)
        XCTAssertEqual(ReasoningEffort.pro.clamped(to: heliumLevels), .high)
        XCTAssertEqual(ReasoningEffort.none.clamped(to: heliumLevels), .low)
        XCTAssertEqual(ReasoningEffort.high.clamped(to: [.low]), .low)
        XCTAssertEqual(ReasoningEffort.extraHigh.clamped(to: []), .extraHigh)
    }

    func testEngineProfileHeliumDefaultAvailableEffortLevelsAndClamping() throws {
        // Public repo defaults expose clean crouter-style OpenAI / Anthropic / OpenRouter (:free only) / Local standards
        let defaults = EngineProfile.defaultProfiles()
        let first = try XCTUnwrap(defaults.first)
        XCTAssertEqual(first.name, "openai/gpt-4o")
        XCTAssertEqual(first.provider, .openAICompatible)
        XCTAssertEqual(first.baseURL, "https://api.openai.com/v1")
        XCTAssertEqual(first.model, "gpt-4o")
        XCTAssertEqual(first.availableEffortLevels, [.none])
        XCTAssertTrue(defaults.contains(where: { $0.provider == .anthropic }))
        let openRouterDefaults = defaults.filter { $0.baseURL.contains("openrouter.ai") }
        XCTAssertFalse(openRouterDefaults.isEmpty)
        XCTAssertTrue(openRouterDefaults.allSatisfy { $0.model.hasSuffix(":free") }, "Default OpenRouter presets must be :free models only")

        // Legacy profile JSON without `supportedEffortLevels` decodes seamlessly and infers smart defaults
        let legacyJSON = Data(#"""
        {"id":"11111111-2222-3333-4444-555555555555","name":"Helium","provider":"openAICompatible","baseURL":"http://127.0.0.1:8080/v1","model":"gemini-4-helium","voiceName":"alloy","reasoningEffort":"pro","customInstructions":"","maxStepsPerTurn":25}
        """#.replacingOccurrences(of: "openAICompatible", with: "openai_compatible").utf8)
        let decoded = try JSONDecoder().decode(EngineProfile.self, from: legacyJSON)
        XCTAssertNil(decoded.supportedEffortLevels)
        XCTAssertEqual(decoded.availableEffortLevels, [.low, .medium, .high])
        XCTAssertEqual(decoded.effectiveReasoningEffort, .high)

        let autoProfile = EngineProfile(name: "Auto", provider: .openAICompatible, baseURL: "http://127.0.0.1:8080/v1", model: "gemini-4-auto", reasoningEffort: .high)
        XCTAssertEqual(autoProfile.availableEffortLevels, [.low])
        XCTAssertEqual(autoProfile.effectiveReasoningEffort, .low)

        // Model override fallback to `gemini-4-auto` clamps payload reasoning_effort to `"low"`
        let fallbackPayload = VisionTurnClient.reasoningEffortPayload(for: decoded, modelOverride: "gemini-4-auto")
        XCTAssertEqual(fallbackPayload["reasoning_effort"] as? String, "low")

        let openAIProfile = EngineProfile(name: "OpenAI", provider: .openAICompatible, baseURL: "https://api.openai.com/v1", model: "o3", reasoningEffort: .extraHigh)
        XCTAssertEqual(openAIProfile.availableEffortLevels, [.none, .low, .medium, .high, .extraHigh, .max])
        XCTAssertEqual(openAIProfile.effectiveReasoningEffort, .extraHigh)
        XCTAssertEqual(VisionTurnClient.reasoningEffortPayload(for: openAIProfile)["reasoning_effort"] as? String, "xhigh")
    }

    func testVisionTurnClientPrunesHistoricalImagesToSingleLiveFrame() {
        var openAIMsgs: [[String: Any]] = [
            ["role": "system", "content": "sys"],
            ["role": "user", "content": [
                ["type": "text", "text": "Turn 1"],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,AAA", "detail": "auto"]]
            ]],
            ["role": "assistant", "content": "Clicked 1"],
            ["role": "user", "content": [
                ["type": "text", "text": "Turn 2"],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,BBB", "detail": "auto"]]
            ]]
        ]
        VisionTurnClient.pruneHistoricalImages(in: &openAIMsgs, imageBlockType: "image_url", maxRetainedImageTurns: 0)
        for idx in [1, 3] {
            let blocks = (openAIMsgs[idx]["content"] as? [[String: Any]]) ?? []
            XCTAssertFalse(blocks.contains(where: { ($0["type"] as? String) == "image_url" }))
            XCTAssertTrue(blocks.contains(where: { (($0["text"] as? String) ?? "").contains("Earlier screenshot omitted") }))
        }

        var anthropicMsgs: [[String: Any]] = [
            ["role": "user", "content": [
                ["type": "text", "text": "Turn 1"],
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "AAA"]]
            ]]
        ]
        VisionTurnClient.pruneHistoricalImages(in: &anthropicMsgs, imageBlockType: "image", maxRetainedImageTurns: 0)
        let aBlocks = (anthropicMsgs[0]["content"] as? [[String: Any]]) ?? []
        XCTAssertFalse(aBlocks.contains(where: { ($0["type"] as? String) == "image" }))
    }

    func testOpenRouterClaude35SonnetAnthropicAndLocalQwen4Compatibility() throws {
        // 1. OpenRouter Claude 3.5 Sonnet attaches attribution headers and NEVER sends invalid `reasoning_effort`
        let orSonnet = EngineProfile(
            name: "OpenRouter (Claude 3.5 Sonnet)",
            provider: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            model: "anthropic/claude-3.5-sonnet",
            reasoningEffort: .high
        )
        XCTAssertEqual(orSonnet.availableEffortLevels, [.none])
        XCTAssertFalse(VisionTurnClient.supportsOpenAIReasoningEffort(model: orSonnet.model, baseURL: orSonnet.baseURL))
        let orReq = try VisionTurnClient.buildOpenAIChatRequest(
            profile: orSonnet,
            apiKey: "sk-or-test",
            messages: [["role": "user", "content": "hi"]]
        )
        XCTAssertEqual(orReq.value(forHTTPHeaderField: "HTTP-Referer"), "https://skydive.local")
        XCTAssertEqual(orReq.value(forHTTPHeaderField: "X-Title"), "Skydive")
        let orBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(orReq.httpBody)) as? [String: Any])
        XCTAssertNil(orBody["reasoning_effort"])

        // 2. Anthropic Claude 3.5 Sonnet omits unsupported `thinking`; Claude Sonnet 4 includes it
        let claude35 = EngineProfile(
            name: "Anthropic 3.5",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-3-5-sonnet-20241022",
            reasoningEffort: .high
        )
        XCTAssertNil(VisionTurnClient.anthropicThinkingPayload(for: claude35)["thinking"])
        let claude4 = EngineProfile(
            name: "Anthropic 4",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514",
            reasoningEffort: .medium
        )
        XCTAssertNotNil(VisionTurnClient.anthropicThinkingPayload(for: claude4)["thinking"])

        // 3. Local Qwen-4 (`qwen4-35b-a3b`) supports reasoning effort, `<think>` separation, and `<tool_call>` parsing
        let qwen4 = EngineProfile(
            name: "Local (Qwen-4 35B)",
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1",
            model: "qwen4-35b-a3b",
            reasoningEffort: .medium,
            supportedEffortLevels: [.none, .low, .medium, .high]
        )
        XCTAssertTrue(VisionTurnClient.supportsOpenAIReasoningEffort(model: qwen4.model, baseURL: qwen4.baseURL))
        let qwenResponseJSON = Data(#"""
        {
          "model": "qwen4-35b-a3b",
          "choices": [{
            "message": {
              "role": "assistant",
              "content": "<think>Locating the Sunrise row at 780,300</think>\n<tool_call>{\"name\":\"click_mouse\",\"arguments\":{\"x\":780,\"y\":300,\"button\":\"left\"}}</tool_call>"
            }
          }],
          "usage": {"prompt_tokens": 900, "completion_tokens": 42}
        }
        """#.utf8)
        let parsed = try VisionTurnClient.parseOpenAIChatCompletionResponse(
            data: qwenResponseJSON,
            pictureSize: CGSize(width: 1280, height: 720)
        )
        XCTAssertEqual(parsed.response.reasoningText, "Locating the Sunrise row at 780,300")
        XCTAssertFalse(parsed.response.assistantText.contains("<think>"))
        XCTAssertEqual(parsed.response.inlineActions.count, 1)
        if case .click(let btn, _, let pt) = parsed.response.inlineActions.first {
            XCTAssertEqual(btn, .left)
            XCTAssertEqual(pt?.x ?? -1, 780, accuracy: 0.5)
            XCTAssertEqual(pt?.y ?? -1, 300, accuracy: 0.5)
        } else {
            XCTFail("Expected parsed Qwen <tool_call> click action")
        }

        // 4. Auto-retry detection when a third-party server rejects `reasoning_effort`
        XCTAssertTrue(VisionTurnClient.shouldRetryWithoutReasoningEffort(
            statusCode: 400,
            responseBody: Data(#"{"error":{"message":"Unrecognized request argument supplied: reasoning_effort"}}"#.utf8)
        ))
        XCTAssertFalse(VisionTurnClient.shouldRetryWithoutReasoningEffort(
            statusCode: 401,
            responseBody: Data(#"{"error":{"message":"Invalid API key"}}"#.utf8)
        ))

        // 5. Friendly error extraction unwraps nested OpenRouter metadata.raw + provider_name cleanly
        let openRouter503 = Data(#"{"error":{"message":"Provider returned error","code":503,"metadata":{"raw":"{\"error\":{\"message\":\"content safety screening is temporarily unavailable\"}}","provider_name":"Nvidia"}}}"#.utf8)
        let msg503 = VisionTurnClient.extractProviderErrorMessage(from: openRouter503, statusCode: 503, model: "nvidia/nemotron-3.5-super-vl:free")
        XCTAssertEqual(msg503, "HTTP 503 (Nvidia · nvidia/nemotron-3.5-super-vl:free): content safety screening is temporarily unavailable")

        let openRouter429 = Data(#"{"error":{"message":"Provider returned error","code":429,"metadata":{"raw":"google/gemma-4-31b-it:free is temporarily rate-limited upstream.","provider_name":"Google AI Studio"}}}"#.utf8)
        let msg429 = VisionTurnClient.extractProviderErrorMessage(from: openRouter429, statusCode: 429, model: "google/gemma-4-31b-it:free")
        XCTAssertTrue(msg429.contains("Google AI Studio"))
        XCTAssertTrue(msg429.contains("temporarily rate-limited upstream"))

        // 6. OpenRouter :free failover ONLY returns :free vision candidates and NEVER fires for paid models
        let freeFallbacks = VisionTurnClient.openRouterFreeVisionFallbacks(
            baseURL: "https://openrouter.ai/api/v1",
            attemptedModel: "nvidia/nemotron-3.5-super-vl:free"
        )
        XCTAssertFalse(freeFallbacks.isEmpty)
        XCTAssertFalse(freeFallbacks.contains("nvidia/nemotron-3.5-super-vl:free"))
        XCTAssertTrue(freeFallbacks.allSatisfy { $0.hasSuffix(":free") || $0 == "openrouter/free" })
        XCTAssertTrue(VisionTurnClient.openRouterFreeVisionFallbacks(
            baseURL: "https://openrouter.ai/api/v1",
            attemptedModel: "openai/gpt-4o"
        ).isEmpty)
        XCTAssertTrue(VisionTurnClient.openRouterFreeVisionFallbacks(
            baseURL: "https://api.openai.com/v1",
            attemptedModel: "nvidia/nemotron-3.5-super-vl:free"
        ).isEmpty)
    }

    func testVisionTurnClientDanglingToolCallRepairAndHistoryTrimming() {
        // 1. Repair dangling OpenAI tool_calls before next user turn so reused client never hits HTTP 400
        var openAIMsgs: [[String: Any]] = [
            ["role": "system", "content": "sys"],
            ["role": "user", "content": "Bring Codex to front"],
            [
                "role": "assistant",
                "content": NSNull(),
                "tool_calls": [
                    ["id": "call_focus_1", "type": "function", "function": ["name": "focus_app", "arguments": "{\"name\":\"Codex\"}"]],
                    ["id": "call_finish_2", "type": "function", "function": ["name": "finish_task", "arguments": "{\"summary\":\"Done\"}"]]
                ]
            ],
            ["role": "tool", "tool_call_id": "call_focus_1", "content": "OK"]
        ]
        VisionTurnClient.repairDanglingOpenAIToolCalls(in: &openAIMsgs, incomingFeedback: [])
        XCTAssertEqual(openAIMsgs.count, 5)
        XCTAssertEqual(openAIMsgs.last?["role"] as? String, "tool")
        XCTAssertEqual(openAIMsgs.last?["tool_call_id"] as? String, "call_finish_2")

        // 2. Detect missing Anthropic tool_use replies
        let anthropicMsgs: [[String: Any]] = [
            ["role": "user", "content": [["type": "text", "text": "Hi"]]],
            ["role": "assistant", "content": [["type": "tool_use", "id": "tu_99", "name": "finish_task", "input": ["summary": "ok"]]]]
        ]
        XCTAssertEqual(VisionTurnClient.missingAnthropicToolUseIDs(in: anthropicMsgs, incomingFeedback: []), ["tu_99"])
        XCTAssertTrue(VisionTurnClient.missingAnthropicToolUseIDs(
            in: anthropicMsgs,
            incomingFeedback: [(callID: "tu_99", name: "finish_task", result: "ok")]
        ).isEmpty)

        // 3. History trimming preserves system message and cuts strictly at a `user` message boundary
        var longHistory: [[String: Any]] = [["role": "system", "content": "sys"]]
        for i in 0..<15 {
            longHistory.append(["role": "user", "content": "Turn \(i)"])
            longHistory.append(["role": "assistant", "content": "Reply \(i)"])
        }
        VisionTurnClient.trimOpenAIHistory(&longHistory, maxNonSystemMessages: 10)
        XCTAssertEqual(longHistory.first?["role"] as? String, "system")
        XCTAssertEqual(longHistory[1]["role"] as? String, "user")
        XCTAssertLessThanOrEqual(longHistory.count, 11)

        // 4. Client profile matching helper
        let p = EngineProfile(name: "Test", provider: .openAICompatible, baseURL: "http://127.0.0.1:8080/v1", model: "demo")
        let client = VisionTurnClient(profile: p, apiKey: " key1 ")
        let matchedSame = client.matches(profile: p, apiKey: "key1")
        let matchedDiff = client.matches(profile: p, apiKey: "key2")
        XCTAssertTrue(matchedSame)
        XCTAssertFalse(matchedDiff)
    }
}



