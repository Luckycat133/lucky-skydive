import AccessibilitySupport
import DesktopCapture
import DesktopControl
import SkydiveTransceiver
import XCTest

final class Track3SessionIntegrationTests: XCTestCase {
    func testAXStateDeltaSummarizesDisplayChange() {
        let delta = AXStateDelta.summarize(
            previousApp: "Calculator",
            previousWindowTitle: "Calculator",
            previousLines: ["[1] button \"=\"", "val=\"0\""],
            currentApp: "Calculator",
            currentWindowTitle: "Calculator",
            currentLines: ["[1] button \"=\"", "val=\"739,490\""]
        )
        XCTAssertTrue(delta.contains("739,490")) // 2026 * 365
    }

    func testCUAWindowAndZoomActionParsingAcrossLineAndToolProtocols() {
        // Fast-line DSL CUA commands
        XCTAssertEqual(FastLineCommandParser.parse(line: "list_windows"), .action(.listWindows))
        XCTAssertEqual(FastLineCommandParser.parse(line: "select_window 421"), .action(.selectWindow(windowID: 421)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "scope desktop"), .action(.captureScope(desktop: true)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "scope window"), .action(.captureScope(desktop: false)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "list_menus"), .action(.listMenus))
        XCTAssertEqual(FastLineCommandParser.parse(line: "set_value #12 Hello CUA"), .action(.setValue(elementID: 12, value: "Hello CUA")))
        XCTAssertEqual(
            FastLineCommandParser.parse(line: "window_frame 100 80 1200 800"),
            .action(.setWindowFrame(x: 100, y: 80, width: 1200, height: 800))
        )
        XCTAssertEqual(
            FastLineCommandParser.parse(line: "click zoom 450 220"),
            .action(.clickZoom(button: .left, count: .single, point: CGPoint(x: 450, y: 220)))
        )

        // JSON tool-call CUA commands
        let picSize = CGSize(width: 1280, height: 720)
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "list_windows", arguments: [:], pictureSize: picSize), .listWindows)
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "select_window", arguments: ["window_id": 421], pictureSize: picSize), .selectWindow(windowID: 421))
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "capture_scope", arguments: ["scope": "desktop"], pictureSize: picSize), .captureScope(desktop: true))
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "list_menus", arguments: [:], pictureSize: picSize), .listMenus)
        XCTAssertEqual(
            VisionTurnClient.parseToolCallCompatible(name: "set_value", arguments: ["element_id": 7, "value": "Test"], pictureSize: picSize),
            .setValue(elementID: 7, value: "Test")
        )
        XCTAssertEqual(
            VisionTurnClient.parseToolCallCompatible(name: "set_window_frame", arguments: ["x": 10, "y": 20, "width": 800, "height": 600], pictureSize: picSize),
            .setWindowFrame(x: 10, y: 20, width: 800, height: 600)
        )
        XCTAssertEqual(
            VisionTurnClient.parseToolCallCompatible(name: "click_mouse", arguments: ["x": 120, "y": 80, "from_zoom": true], pictureSize: picSize),
            .clickZoom(button: .left, count: .single, point: CGPoint(x: 120, y: 80))
        )

        // Safety mutating classification
        XCTAssertFalse(SafetyGuardian.isMutatingAction(.listWindows))
        XCTAssertFalse(SafetyGuardian.isMutatingAction(.captureScope(desktop: true)))
        XCTAssertFalse(SafetyGuardian.isMutatingAction(.listMenus))
        XCTAssertTrue(SafetyGuardian.isMutatingAction(.setValue(elementID: 1, value: "x")))
        XCTAssertTrue(SafetyGuardian.isMutatingAction(.clickZoom(button: .left, count: .single, point: .zero)))
    }

    func testAXStateDeltaCompactTreeUpdateSavesTokensOnStableWindowAndRefreshesOnResize() {
        let baseLines = [
            "[1] Window \"Calculator\"",
            "  [2] StaticText val=\"0\"",
            "  [3] Button \"1\" center=(40,200) size=48x48",
            "  [4] Button \"2\" center=(96,200) size=48x48",
            "  [5] Button \"3\" center=(152,200) size=48x48",
            "  [6] Button \"=\" center=(208,260) size=48x48",
            "  [7] Button \"+\" center=(208,200) size=48x48"
        ]
        // Identical tree on same window -> ultra-compact unchanged notice
        let unchanged = AXStateDelta.compactTreeUpdate(
            previousWindowKey: "wid1_230x408",
            previousLines: baseLines,
            currentWindowKey: "wid1_230x408",
            currentLines: baseLines
        )
        XCTAssertNotNil(unchanged)
        XCTAssertTrue(unchanged?.contains("unchanged") == true)

        // Small single-value edit on same window -> compact delta only (much smaller than full tree)
        var edited = baseLines
        edited[1] = "  [2] StaticText val=\"123\""
        let delta = AXStateDelta.compactTreeUpdate(
            previousWindowKey: "wid1_230x408",
            previousLines: baseLines,
            currentWindowKey: "wid1_230x408",
            currentLines: edited
        )
        XCTAssertNotNil(delta)
        XCTAssertTrue(delta?.contains("val=\"123\"") == true)
        XCTAssertLessThan(delta?.count ?? 999, baseLines.joined(separator: "\n").count)

        // Window resized (e.g. Basic 230x408 -> Scientific 674x408) -> must return nil to force full refresh!
        let resized = AXStateDelta.compactTreeUpdate(
            previousWindowKey: "wid1_230x408",
            previousLines: baseLines,
            currentWindowKey: "wid1_674x408",
            currentLines: edited
        )
        XCTAssertNil(resized)
    }
}
