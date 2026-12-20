import AccessibilitySupport
import CoreGraphics
import DesktopControl
import Foundation
import SkydiveSupport
import SkydiveTransceiver
import XCTest

final class ReaParityAndRecoveryTests: XCTestCase {
    func testIndexedElementTableFiltersRegionSanitizesLabelsAndCapsCount() {
        let elements: [IndexedUIElement] = [
            IndexedUIElement(role: "AXButton", title: "Save\nNow\t[injected]", frame: CGRect(x: 100, y: 100, width: 80, height: 30), isEnabled: true),
            IndexedUIElement(role: "AXTextField", title: "Search", frame: CGRect(x: 120, y: 140, width: 160, height: 26), isEnabled: false),
            IndexedUIElement(role: "AXButton", title: "Far Away", frame: CGRect(x: 1200, y: 900, width: 80, height: 30), isEnabled: true)
        ]

        let region = CGRect(x: 80, y: 80, width: 240, height: 120)
        let formatted = IndexedElementTable.format(elements: elements, inRegion: region, maxCount: 24)
        XCTAssertTrue(formatted.contains("[r1] Button \"Save Now [injected]\" center=(140,115) size=80x30"))
        XCTAssertTrue(formatted.contains("[r2] TextField \"Search\" center=(200,153) size=160x26 [disabled]"))
        XCTAssertFalse(formatted.contains("Far Away"))
        XCTAssertFalse(formatted.contains("\nNow"))

        let capped = IndexedElementTable.format(elements: elements, inRegion: nil, maxCount: 1)
        XCTAssertEqual(capped.components(separatedBy: "\n").count, 1)
    }

    func testInspectRegionActionParsingNormalizationAndNonMutatingSafety() {
        let fromTool = DesktopCommandParser.parseToolCall(
            name: "inspect_region",
            arguments: ["x": 100, "y": 50, "width": 320, "height": 180]
        )
        XCTAssertEqual(fromTool, .inspectRegion(x: 100, y: 50, width: 320, height: 180))

        let fromAlias = DesktopCommandParser.parseToolCall(
            name: "zoom_region",
            arguments: ["x1": 10, "y1": 20, "x2": 210, "y2": 120]
        )
        XCTAssertEqual(fromAlias, .inspectRegion(x: 10, y: 20, width: 200, height: 100))

        let fromLine = DesktopCommandParser.parseSingleLine("crop_region 0.1,0.2 0.3,0.4")
        XCTAssertEqual(fromLine, .inspectRegion(x: 0.1, y: 0.2, width: 0.3, height: 0.4))

        let adapted = ModelCapabilityEmulator.adaptNormalizedCoordinates(
            action: fromLine!,
            pictureSize: CGSize(width: 1000, height: 500)
        )
        XCTAssertEqual(adapted, .inspectRegion(x: 100, y: 100, width: 300, height: 200))

        XCTAssertFalse(SafetyGuardian.isMutatingAction(fromTool!))
        XCTAssertNil(DesktopCommandParser.parseToolCall(name: "inspect_region", arguments: ["x": 0, "y": 0, "width": -5, "height": 20]))
    }

    func testSanitizeDisplayReplyStripsGatewayCitationsPreservesMarkdownAndCode() {
        XCTAssertEqual(
            ModelCapabilityEmulator.sanitizeDisplayReply("Blender is currently active[cite: 1]."),
            "Blender is currently active."
        )
        XCTAssertEqual(
            ModelCapabilityEmulator.sanitizeDisplayReply("当前前台是访达 [cite: 1, 2] 。"),
            "当前前台是访达。"
        )
        XCTAssertEqual(
            ModelCapabilityEmulator.sanitizeDisplayReply("See [docs](https://example.com) and items[0]."),
            "See [docs](https://example.com) and items[0]."
        )
    }

    func testSteeringMailboxCoalescesDeduplicatesAndDrains() {
        let mailbox = SteeringMailbox()
        XCTAssertTrue(mailbox.isEmpty)
        XCTAssertNil(mailbox.queueReminderText())

        XCTAssertFalse(mailbox.enqueue("   ", source: .text))
        XCTAssertTrue(mailbox.enqueue("Open Safari instead", source: .voice))
        // Identical back-to-back voice duplicate should be deduplicated
        XCTAssertFalse(mailbox.enqueue("open safari instead", source: .voice))
        XCTAssertEqual(mailbox.pendingCount, 1)
        XCTAssertTrue(mailbox.queueReminderText()?.contains("Open Safari instead") == true)

        XCTAssertTrue(mailbox.enqueue("and go to github.com", source: .text))
        XCTAssertEqual(mailbox.pendingCount, 2)
        XCTAssertTrue(mailbox.queueReminderText()?.contains("2 steering updates queued") == true)

        let drained = mailbox.drainCoalesced()
        XCTAssertEqual(drained?.count, 2)
        XCTAssertTrue(drained?.promptBlock.contains("[User steering · voice] Open Safari instead") == true)
        XCTAssertTrue(drained?.promptBlock.contains("[User steering · text] and go to github.com") == true)
        XCTAssertTrue(mailbox.isEmpty)
        XCTAssertNil(mailbox.drainCoalesced())
    }

    func testComposerIssueRecoveryPrefersLocalProfileOnQuotaError() {
        let openRouter = EngineProfile(
            name: "openrouter/gemma-4:free",
            provider: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            model: "google/gemma-4-31b-it:free"
        )
        let anotherOpenRouter = EngineProfile(
            name: "openrouter/nemotron:free",
            provider: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            model: "nvidia/nemotron-3.5-super-vl:free"
        )
        let localMLX = EngineProfile(
            name: "local/qwen4-35b-a3b",
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:8000/v1",
            model: "qwen4-35b-a3b"
        )

        let pickedQuota = ComposerIssueRecovery.selectFallbackProfile(
            currentID: openRouter.id,
            profiles: [openRouter, anotherOpenRouter, localMLX],
            preferLocalOnQuotaError: true
        )
        XCTAssertEqual(pickedQuota?.id, localMLX.id)

        let pickedGeneral = ComposerIssueRecovery.selectFallbackProfile(
            currentID: openRouter.id,
            profiles: [openRouter, anotherOpenRouter, localMLX],
            preferLocalOnQuotaError: false
        )
        XCTAssertEqual(pickedGeneral?.id, anotherOpenRouter.id)

        let pickedSingle = ComposerIssueRecovery.selectFallbackProfile(
            currentID: openRouter.id,
            profiles: [openRouter],
            preferLocalOnQuotaError: true
        )
        XCTAssertNil(pickedSingle)
    }

    func testGuardianAssessmentWithTargetEvidenceAndTextOnlyVisionFallback() {
        let base = GuardianAssessment(
            verdict: .requiresApproval,
            actionSummary: "left click (420, 310)",
            reason: "Clicking Send in Mail",
            source: .semanticLLM,
            riskCategory: "external_send"
        )
        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let enriched = base.withTargetEvidence(appName: "Mail", previewJPEG: sampleJPEG)
        XCTAssertEqual(enriched.targetAppName, "Mail")
        XCTAssertEqual(enriched.targetPreviewJPEG, sampleJPEG)
        XCTAssertEqual(enriched.verdict, .requiresApproval)

        let noVisionErr = #"{"error":{"message":"Model deepseek-r1 does not support image input"}}"#.data(using: .utf8)!
        XCTAssertTrue(ModelCapabilityEmulator.shouldFallbackToTextOnlyVision(statusCode: 400, responseBody: noVisionErr))
        XCTAssertFalse(ModelCapabilityEmulator.shouldFallbackToTextOnlyVision(statusCode: 500, responseBody: noVisionErr))

        var messages: [[String: Any]] = [
            ["role": "system", "content": "sys"],
            [
                "role": "user",
                "content": [
                    ["type": "text", "text": "Open Safari"],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,AAAA"]]
                ]
            ]
        ]
        ModelCapabilityEmulator.stripOpenAIImagesForTextOnlyModel(&messages)
        let strippedText = messages[1]["content"] as? String
        XCTAssertTrue(strippedText?.contains("Open Safari") == true)
        XCTAssertTrue(strippedText?.contains("text-only Accessibility mode") == true)
        XCTAssertFalse(strippedText?.contains("base64") == true)
    }

    func testSanitizeDisplayReplyLeavesNonCitationTextByteForByteUnchanged() {
        let untouched = "Wait . . . check items[0] and [docs](https://example.com)."
        XCTAssertEqual(ModelCapabilityEmulator.sanitizeDisplayReply(untouched), untouched)
    }

    func testAXPictureMappingProjectsOffsetDisplayDesktopPointsIntoPicturePixels() {
        // Secondary display at x=1920..3840 (1920x1080 points) captured at 1280x720 picture pixels
        let mapping = AXPictureMapping(
            displayBounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
            pictureSize: CGSize(width: 1280, height: 720)
        )
        let desktopButton = CGRect(x: 1920 + 900, y: 540, width: 120, height: 30)
        let mapped = mapping.mapDesktopRect(desktopButton)
        XCTAssertEqual(mapped.minX, 600, accuracy: 0.5)
        XCTAssertEqual(mapped.minY, 360, accuracy: 0.5)
        XCTAssertEqual(mapped.width, 80, accuracy: 0.5)
        XCTAssertEqual(mapped.height, 20, accuracy: 0.5)

        let element = IndexedUIElement(role: "AXButton", title: "Export PDF", frame: desktopButton, isEnabled: true)
        let formatted = IndexedElementTable.format(
            elements: [element],
            inRegion: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
            pictureMapping: mapping,
            maxCount: 10
        )
        XCTAssertTrue(formatted.contains("center=(640,370) size=80x20"), formatted)
    }
}
