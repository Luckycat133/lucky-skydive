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

final class PromptAndDiagnosticsTests: XCTestCase {
    private func renderedLine(_ metadata: PromptMetadata, prefix: String) -> String? {
        metadata.renderForPrompt().components(separatedBy: .newlines).first(where: { $0.hasPrefix(prefix) })
    }

    func testToolSchemasAndSystemPrompt() {
        let openAI = SkydiveToolSchemas.openAITools(forRealtime: false)
        let realtime = SkydiveToolSchemas.openAITools(forRealtime: true)
        let anthropic = SkydiveToolSchemas.anthropicTools()
        let gemini = SkydiveToolSchemas.geminiFunctionDeclarations()

        XCTAssertEqual(openAI.count, 16)
        XCTAssertEqual(realtime.count, 16)
        XCTAssertEqual(anthropic.count, 16)
        XCTAssertEqual(gemini.count, 16)

        let prompt = SkydiveSystemPrompt.build(
            pictureSize: CGSize(width: 1440, height: 900),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            cursorSpeed: .balanced,
            symbolicHotKeysEnabled: true,
            customInstructions: "Be brief.",
            memorySummary: "Prefers dark mode.",
            activeTasksSummary: "#1: Demo"
        )
        XCTAssertTrue(prompt.contains("1440 × 900"))
        XCTAssertTrue(prompt.contains("Be brief."))
        XCTAssertTrue(prompt.contains("Prefers dark mode."))
    }

    func testPromptMetadataCanonicalizesAndDeduplicatesModifiers() {
        let metadata = PromptMetadata(heldModifiers: [
            "Command", "⇧", "alt", "cmd", " control ", "hyper", "Hyper", "", "  ", "⌥", "caps", "function"
        ])
        XCTAssertEqual(
            renderedLine(metadata, prefix: "held_modifiers:"),
            "held_modifiers: ctrl+opt+shift+cmd+fn+capslock+hyper"
        )

        XCTAssertEqual(
            renderedLine(PromptMetadata(heldModifiers: ["SHIFT", "⌘", "shift"]), prefix: "held_modifiers:"),
            "held_modifiers: shift+cmd"
        )
        XCTAssertEqual(
            renderedLine(PromptMetadata(heldModifiers: []), prefix: "held_modifiers:"),
            "held_modifiers: none"
        )
        XCTAssertEqual(
            renderedLine(PromptMetadata(heldModifiers: ["", " "]), prefix: "held_modifiers:"),
            "held_modifiers: none"
        )
    }

    func testPromptMetadataTokenFormatting() {
        let cases: [(Int, String)] = [
            (0, "0"),
            (500, "500"),
            (999, "999"),
            (1_000, "1.0k"),
            (12_300, "12.3k"),
            (999_900, "999.9k"),
            (1_250_000, "1.25M"),
            (-42, "0") // negative totals clamp to zero
        ]
        for (tokens, expected) in cases {
            let metadata = PromptMetadata(sessionTurns: 3, totalTokens: tokens)
            XCTAssertEqual(
                renderedLine(metadata, prefix: "session:"),
                "session: turn 3 · \(expected) tokens",
                "tokens=\(tokens)"
            )
        }
    }

    func testPromptMetadataBuilderRollingWindowAndCounters() {
        let builder = PromptMetadataBuilder(historyCapacity: 3)
        builder.recordCommand("move 10,10")
        builder.recordCommand("   \n ")           // whitespace-only commands are ignored
        builder.recordCommand("  click left 1,1 ") // trimmed
        builder.recordCommand("text a")
        builder.recordCommand("text b")
        builder.beginTurn()
        builder.beginTurn()
        builder.addTokens(1_500)
        builder.addTokens(0)
        builder.addTokens(-20)

        let snapshot = builder.snapshot(
            mousePosition: CGPoint(x: 5, y: 6),
            heldModifiers: ["cmd"],
            activeAnnotationCount: 1,
            clickPacingMs: 0
        )
        XCTAssertEqual(snapshot.recentCommands, ["click left 1,1", "text a", "text b"])
        XCTAssertEqual(snapshot.sessionTurns, 2)
        XCTAssertEqual(snapshot.totalTokens, 1_500)
        XCTAssertEqual(snapshot.mousePosition, CGPoint(x: 5, y: 6))
        XCTAssertEqual(snapshot.heldModifiers, ["cmd"])
        XCTAssertEqual(renderedLine(snapshot, prefix: "session:"), "session: turn 2 · 1.5k tokens")

        // Capacity is clamped to at least one entry.
        let tiny = PromptMetadataBuilder(historyCapacity: 0)
        tiny.recordCommand("first")
        tiny.recordCommand("second")
        XCTAssertEqual(
            tiny.snapshot(mousePosition: nil, heldModifiers: [], activeAnnotationCount: 0, clickPacingMs: 0).recentCommands,
            ["second"]
        )

        builder.reset()
        let cleared = builder.snapshot(mousePosition: nil, heldModifiers: [], activeAnnotationCount: 0, clickPacingMs: 0)
        XCTAssertEqual(cleared.recentCommands, [])
        XCTAssertEqual(cleared.sessionTurns, 0)
        XCTAssertEqual(cleared.totalTokens, 0)
    }

    func testPromptMetadataRecentCommandsWindowAndSingleLineTruncation() {
        let metadata = PromptMetadata(recentCommands: [
            "first",
            "click   left\n420,300",
            "   \n\t ",
            String(repeating: "x", count: 30)
        ])
        let rendered = metadata.renderForPrompt(limits: .init(maxRecentCommands: 2, maxCommandLength: 10))
        XCTAssertTrue(rendered.contains("recent_commands:\n  1. click lef…\n  2. xxxxxxxxx…\n"), rendered)
        XCTAssertFalse(rendered.contains("first"))

        // Multiline commands collapse onto one line within the standard limits.
        let multiline = PromptMetadata(recentCommands: ["type   hello\n\nworld\t!"]).renderForPrompt()
        XCTAssertTrue(multiline.contains("  1. type hello world !\n"), multiline)

        // Exactly-at-limit commands are not truncated.
        let exact = PromptMetadata(recentCommands: ["abcdefghij"])
            .renderForPrompt(limits: .init(maxRecentCommands: 5, maxCommandLength: 10))
        XCTAssertTrue(exact.contains("  1. abcdefghij\n"), exact)

        // Default limit keeps only the five most recent commands.
        let many = PromptMetadata(recentCommands: (1...8).map { "cmd\($0)" }).renderForPrompt()
        XCTAssertFalse(many.contains("cmd3"))
        XCTAssertTrue(many.contains("  1. cmd4\n"))
        XCTAssertTrue(many.contains("  5. cmd8\n"))

        // Limits clamp: commands never shorter than 8 characters, recent count never negative.
        let limits = PromptMetadata.RenderLimits(maxRecentCommands: -3, maxCommandLength: 2)
        XCTAssertEqual(limits.maxRecentCommands, 0)
        XCTAssertEqual(limits.maxCommandLength, 8)
        XCTAssertTrue(metadata.renderForPrompt(limits: limits).contains("recent_commands: none"))
    }

    func testPromptMetadataRendersTurnMetadataBlock() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let epoch = Date(timeIntervalSince1970: 0)
        let abbreviation = utc.abbreviation(for: epoch) ?? utc.identifier

        let metadata = PromptMetadata(
            displayTime: epoch,
            timeZone: utc,
            mousePosition: CGPoint(x: 100.6, y: 200.4),
            heldModifiers: ["cmd", "shift"],
            activeAnnotationCount: 2,
            clickPacingMs: 1500,
            recentCommands: ["move 420,300", "click left 420,300"],
            sessionTurns: 3,
            totalTokens: 500
        )
        XCTAssertEqual(metadata.renderForPrompt(), """
        <turn_metadata>
        time: Thu 1970-01-01 00:00:00 \(abbreviation)
        mouse: (101, 200) screenshot px
        held_modifiers: shift+cmd
        annotations_on_screen: 2
        click_pacing: 1500 ms review pause
        recent_commands:
          1. move 420,300
          2. click left 420,300
        session: turn 3 · 500 tokens
        </turn_metadata>
        """)

        let empty = PromptMetadata(
            displayTime: epoch,
            timeZone: utc,
            activeAnnotationCount: -4,
            clickPacingMs: -10,
            sessionTurns: -1
        )
        XCTAssertEqual(empty.activeAnnotationCount, 0)
        XCTAssertEqual(empty.clickPacingMs, 0)
        XCTAssertEqual(empty.sessionTurns, 0)
        XCTAssertEqual(empty.renderForPrompt(), """
        <turn_metadata>
        time: Thu 1970-01-01 00:00:00 \(abbreviation)
        mouse: unknown
        held_modifiers: none
        annotations_on_screen: 0
        click_pacing: immediate
        recent_commands: none
        session: turn 0 · 0 tokens
        </turn_metadata>
        """)
    }

    func testSystemPromptIncludesTurnMetadataWhenProvided() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let metadata = PromptMetadata(
            displayTime: Date(timeIntervalSince1970: 86_400),
            timeZone: utc,
            mousePosition: CGPoint(x: 42, y: 24),
            heldModifiers: ["option"],
            activeAnnotationCount: 1,
            clickPacingMs: 800,
            recentCommands: ["hotkey cmd+space"],
            sessionTurns: 7,
            totalTokens: 12_300
        )

        func build(_ turnMetadata: PromptMetadata?) -> String {
            SkydiveSystemPrompt.build(
                pictureSize: CGSize(width: 1440, height: 900),
                displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                cursorSpeed: .balanced,
                symbolicHotKeysEnabled: true,
                customInstructions: "Be brief.",
                memorySummary: "Prefers dark mode.",
                activeTasksSummary: "#1: Demo",
                turnMetadata: turnMetadata
            )
        }

        let withMetadata = build(metadata)
        XCTAssertTrue(withMetadata.contains(metadata.renderForPrompt()))
        XCTAssertTrue(withMetadata.contains("mouse: (42, 24) screenshot px"))
        XCTAssertTrue(withMetadata.contains("held_modifiers: opt"))
        XCTAssertTrue(withMetadata.contains("session: turn 7 · 12.3k tokens"))
        XCTAssertTrue(withMetadata.contains("Be brief."))

        let withoutMetadata = build(nil)
        XCTAssertFalse(withoutMetadata.contains("<turn_metadata>"))
        XCTAssertFalse(withoutMetadata.contains("</turn_metadata>"))
        XCTAssertTrue(withoutMetadata.contains("Be brief."))
    }
}

/// Parity-gap coverage for pure diagnostics, fail-closed safety, task storage, multi-display
/// prompting, and backward-compatible capture settings.
final class SkydiveParityGapTests: XCTestCase {
    // MARK: - SessionDiagnosticsCore: LatencyMath

    func testLatencyMathPercentileMedianAndAverage() {
        let values: [Double] = [50, 10, 40, 20, 30] // intentionally unsorted

        XCTAssertEqual(LatencyMath.percentile(values, 50), 30, accuracy: 1e-9)
        // rank = 0.95 * 4 = 3.8 → 40 + (50 - 40) * 0.8
        XCTAssertEqual(LatencyMath.percentile(values, 95), 48, accuracy: 1e-9)
        XCTAssertEqual(LatencyMath.percentile(values, 0), 10, accuracy: 1e-9)
        XCTAssertEqual(LatencyMath.percentile(values, 100), 50, accuracy: 1e-9)
        // Out-of-range percentiles clamp to 0...100.
        XCTAssertEqual(LatencyMath.percentile(values, 150), 50, accuracy: 1e-9)
        XCTAssertEqual(LatencyMath.percentile(values, -5), 10, accuracy: 1e-9)

        XCTAssertEqual(LatencyMath.percentile([42], 95), 42)
        XCTAssertEqual(LatencyMath.percentile([42], 5), 42)
        XCTAssertEqual(LatencyMath.percentile([], 50), 0)

        XCTAssertEqual(LatencyMath.median([4, 1, 3, 2]), 2.5, accuracy: 1e-9)
        XCTAssertEqual(LatencyMath.median([7, 1, 9]), 7, accuracy: 1e-9)
        XCTAssertEqual(LatencyMath.median([]), 0)

        XCTAssertEqual(LatencyMath.average(values), 30, accuracy: 1e-9)
        XCTAssertEqual(LatencyMath.average([]), 0)

        let stats = LatencyStageStats(values: values)
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(stats.p50Ms, 30, accuracy: 1e-9)
        XCTAssertEqual(stats.p95Ms, 48, accuracy: 1e-9)
        XCTAssertEqual(stats.minMs, 10)
        XCTAssertEqual(stats.maxMs, 50)
    }

    func testLatencyMathFormatSwitchesBetweenMillisecondsAndSeconds() {
        XCTAssertEqual(LatencyMath.format(0), "0 ms")
        XCTAssertEqual(LatencyMath.format(640), "640 ms")
        XCTAssertEqual(LatencyMath.format(999.4), "999 ms")
        XCTAssertEqual(LatencyMath.format(1_000), "1.0 s")
        XCTAssertEqual(LatencyMath.format(2_400), "2.4 s")
        XCTAssertEqual(LatencyMath.format(15_000), "15.0 s")
    }

    // MARK: - SessionDiagnosticsCore: SlowConnectionDetector

    func testSlowConnectionDetectorEscalatesUnknownHealthyDegradedSlow() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        // Window of 2 makes the rolling median track the two most recent samples exactly.
        var detector = SlowConnectionDetector(windowSize: 2)
        XCTAssertEqual(detector.evaluation.status, .unknown)
        XCTAssertFalse(detector.isSlow)

        detector.record(.modelRoundTrip, latencyMs: 800, at: t0)
        XCTAssertEqual(detector.evaluation.status, .healthy)
        detector.record(.modelRoundTrip, latencyMs: 900, at: t0.addingTimeInterval(1))
        XCTAssertEqual(detector.evaluation.status, .healthy)
        XCTAssertEqual(detector.evaluation.medianModelRoundTripMs ?? -1, 850, accuracy: 1e-9)
        XCTAssertNil(detector.evaluation.reason)
        XCTAssertFalse(detector.isSlow)

        detector.record(.modelRoundTrip, latencyMs: 3_000, at: t0.addingTimeInterval(2)) // median 1950
        XCTAssertEqual(detector.evaluation.status, .healthy)

        detector.record(.modelRoundTrip, latencyMs: 3_200, at: t0.addingTimeInterval(3)) // median 3100 > 2500
        XCTAssertEqual(detector.evaluation.status, .degraded)
        XCTAssertTrue(detector.isSlow)
        XCTAssertTrue(detector.evaluation.reason?.contains("Model round-trip median") == true)

        detector.record(.modelRoundTrip, latencyMs: 6_000, at: t0.addingTimeInterval(4)) // median 4600
        XCTAssertEqual(detector.evaluation.status, .degraded)

        detector.record(.modelRoundTrip, latencyMs: 7_000, at: t0.addingTimeInterval(5)) // median 6500 > 5000
        XCTAssertEqual(detector.evaluation.status, .slow)
        XCTAssertTrue(detector.isSlow)
        XCTAssertEqual(detector.evaluation.medianModelRoundTripMs ?? -1, 6_500, accuracy: 1e-9)
        XCTAssertTrue(detector.evaluation.reason?.contains("exceeds 5.0 s") == true)

        // Invalid samples are ignored.
        let countBefore = detector.samples.count
        detector.record(.modelRoundTrip, latencyMs: -1, at: t0.addingTimeInterval(6))
        detector.record(.modelRoundTrip, latencyMs: .nan, at: t0.addingTimeInterval(7))
        XCTAssertEqual(detector.samples.count, countBefore)
    }

    func testSlowConnectionDetectorFlagsSuddenThreeTimesSpike() {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var detector = SlowConnectionDetector()
        for (i, ms) in [400.0, 500, 600].enumerated() {
            detector.record(.modelRoundTrip, latencyMs: ms, at: t0.addingTimeInterval(Double(i)))
        }
        XCTAssertEqual(detector.evaluation.status, .healthy)

        // 2600 ≥ 3 × 500 baseline and ≥ the 2500 ms degraded floor, while the overall median (550) stays low.
        detector.record(.modelRoundTrip, latencyMs: 2_600, at: t0.addingTimeInterval(3))
        XCTAssertEqual(detector.evaluation.status, .degraded)
        XCTAssertTrue(detector.evaluation.reason?.contains("spiked") == true)
        XCTAssertEqual(detector.evaluation.medianModelRoundTripMs ?? -1, 550, accuracy: 1e-9)

        // A 3.5× jump that stays under the degraded floor is not a spike.
        var quiet = SlowConnectionDetector()
        for (i, ms) in [100.0, 100, 100, 350].enumerated() {
            quiet.record(.modelRoundTrip, latencyMs: ms, at: t0.addingTimeInterval(Double(i)))
        }
        XCTAssertEqual(quiet.evaluation.status, .healthy)
        XCTAssertNil(quiet.evaluation.reason)
    }

    func testSlowConnectionDetectorNetworkFailureEscalationWindowAndReset() {
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        var detector = SlowConnectionDetector()

        detector.recordFailure("The request timed out.", at: t0)
        XCTAssertEqual(detector.evaluation.status, .degraded)
        XCTAssertEqual(detector.evaluation.recentNetworkFailures, 1)
        XCTAssertTrue(detector.evaluation.reason?.contains("The request timed out.") == true)
        XCTAssertEqual(detector.lastFailureDescription, "The request timed out.")

        detector.recordFailure("Socket is not connected", at: t0.addingTimeInterval(10))
        XCTAssertEqual(detector.evaluation.status, .slow)
        XCTAssertEqual(detector.evaluation.recentNetworkFailures, 2)
        XCTAssertTrue(detector.evaluation.reason?.contains("2 network errors") == true)
        XCTAssertTrue(detector.evaluation.reason?.contains("Socket is not connected") == true)

        // Failures older than the 120 s window stop counting on the next evaluation.
        detector.record(.modelRoundTrip, latencyMs: 500, at: t0.addingTimeInterval(200))
        XCTAssertEqual(detector.evaluation.recentNetworkFailures, 0)
        XCTAssertEqual(detector.evaluation.status, .healthy)

        detector.reset()
        XCTAssertEqual(detector.evaluation, .unknown)
        XCTAssertTrue(detector.samples.isEmpty)
        XCTAssertTrue(detector.failures.isEmpty)
        XCTAssertNil(detector.lastFailureDescription)
        XCTAssertFalse(detector.isSlow)

        XCTAssertTrue(SlowConnectionDetector.isNetworkFailure("NSURLErrorDomain -1001: The request timed out."))
        XCTAssertTrue(SlowConnectionDetector.isNetworkFailure("HTTP 503 Service Unavailable"))
        XCTAssertTrue(SlowConnectionDetector.isNetworkFailure("Rate limit exceeded"))
        XCTAssertFalse(SlowConnectionDetector.isNetworkFailure("Invalid JSON in tool arguments"))
    }

    // MARK: - SessionDiagnosticsCore: SecretRedactor

    func testSystemPromptMultiDisplayPeekGuidance() {
        func build(_ multiDisplaySummary: String) -> String {
            SkydiveSystemPrompt.build(
                pictureSize: CGSize(width: 1440, height: 900),
                displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                cursorSpeed: .balanced,
                symbolicHotKeysEnabled: true,
                customInstructions: "",
                memorySummary: "",
                activeTasksSummary: "",
                multiDisplaySummary: multiDisplaySummary
            )
        }

        let summary = "## Connected Displays\n- Display 1: Built-in Retina (mouse)\n- Display 2: Studio Display"
        let prompt = build(summary)
        XCTAssertTrue(prompt.contains(summary))
        XCTAssertTrue(prompt.contains("## Working Across Multiple Displays"))
        // Follow-mouse
        XCTAssertTrue(prompt.contains("follows the display the mouse pointer is on"))
        // Red outline
        XCTAssertTrue(prompt.contains("red outline"))
        // Temporary peek that snaps back on the next cross-display mouse move
        XCTAssertTrue(prompt.contains("`switch_display`"))
        XCTAssertTrue(prompt.contains("temporarily"))
        XCTAssertTrue(prompt.contains("goes back to the mouse's display"))
        // Per-display drawing persistence
        XCTAssertTrue(prompt.contains("belong to the display they were drawn on"))
        XCTAssertTrue(prompt.contains("still there when you return"))

        for singleDisplay in [build(""), build("  \n\t ")] {
            XCTAssertFalse(singleDisplay.contains("## Working Across Multiple Displays"))
            XCTAssertFalse(singleDisplay.contains("red outline"))
        }
    }

    // MARK: - ScreenCaptureSettings backward-compatible decode

    func testSessionUsageSummaryFormattingAndFactory() {
        let idle = SessionUsageSummary(turns: 0, inputTokens: 0, outputTokens: 0, modelName: "openai/gpt-5")
        XCTAssertEqual(idle.shortModelName, "gpt-5")
        XCTAssertEqual(idle.badgeLabel, "gpt-5 · Ready")

        let active = SessionUsageSummary(
            turns: 4,
            inputTokens: 10_200,
            outputTokens: 2_300,
            cachedTokens: 4_500,
            estimatedActiveSeconds: 125,
            modelName: "gemini-4-auto"
        )
        XCTAssertEqual(active.totalTokens, 12_500)
        XCTAssertEqual(active.formattedTotalTokens, "12.5K")
        XCTAssertEqual(active.formattedActiveDuration, "2m 5s")
        XCTAssertEqual(active.badgeLabel, "4 turns · 12.5K tok · 4.5K cached")

        let singleTurn = SessionUsageSummary(
            turns: 1,
            inputTokens: 400,
            outputTokens: 200,
            cachedTokens: 0,
            estimatedActiveSeconds: 38,
            modelName: ""
        )
        XCTAssertEqual(singleTurn.shortModelName, "Model")
        XCTAssertEqual(singleTurn.badgeLabel, "1 turn · 600 tok · 38s")

        var stats = EngineStatisticsSnapshot()
        stats.turns = 2
        stats.inputTokens = 1_000_000
        stats.outputTokens = 250_000
        let fromStats = SessionUsageSummary.from(statistics: stats, modelName: "anthropic/claude-opus-4", cachedTokens: 0, estimatedActiveSeconds: 3660)
        XCTAssertEqual(fromStats.shortModelName, "claude-opus-4")
        XCTAssertEqual(fromStats.formattedTotalTokens, "1.25M")
        XCTAssertEqual(fromStats.formattedActiveDuration, "1h 01m")
    }

    // MARK: - 2. AXTreeCache, SkydiveWindowPin & Window-Pinned Capture
}


