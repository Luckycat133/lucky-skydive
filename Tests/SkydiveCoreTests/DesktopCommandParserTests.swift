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

final class DesktopCommandParserTests: XCTestCase {
    func testLineCommandParserCoversFullSkydiveDSL() {
        let script = """
        move420,300
        click left 420,300
        rightclick 500,400
        doubleclick 120,240
        drag 10,20 50,60 200,300
        scroll -180,20 400,400
        hotkey cmd+shift+p
        symbolic_hotkey mission_control
        text Hello Skydive
        confirm 1500 320,180 Click Send
        confirm cancel
        release
        platter 100,120,420,260 tint #3566F0 radius 16 id card1
        circle 250,250,40 #3566F0 width 3 id ring1
        polyline 10,10 50,40 90,20 red width 2
        label 120,130 white style headline emphasized id tip1 : Click this switch
        clearAnnotations card1
        stop Done!
        """

        let actions = DesktopCommandParser.parseLines(script, pictureSize: CGSize(width: 1440, height: 900))
        XCTAssertEqual(actions.count, 18)

        if case .move(let pt, _) = actions[0] {
            XCTAssertEqual(pt, CGPoint(x: 420, y: 300))
        } else {
            XCTFail("Expected move")
        }

        if case .drag(let from, let to, let waypoints, _, _) = actions[4] {
            XCTAssertEqual(from, CGPoint(x: 10, y: 20))
            XCTAssertEqual(to, CGPoint(x: 200, y: 300))
            XCTAssertEqual(waypoints, [CGPoint(x: 50, y: 60)])
        } else {
            XCTFail("Expected drag with waypoint")
        }

        if case .symbolicHotKey(let sym) = actions[7] {
            XCTAssertEqual(sym, .missionControl)
        } else {
            XCTFail("Expected symbolicHotKey")
        }

        if case .draw(let platter) = actions[12] {
            XCTAssertEqual(platter.kind, .platter)
            XCTAssertEqual(platter.id, "card1")
            XCTAssertEqual(platter.radius, 16)
        } else {
            XCTFail("Expected platter drawing")
        }

        if case .draw(let label) = actions[15] {
            XCTAssertEqual(label.kind, .label)
            XCTAssertEqual(label.text, "Click this switch")
            XCTAssertEqual(label.textStyle, .headline)
            XCTAssertTrue(label.emphasized)
        } else {
            XCTFail("Expected label drawing")
        }

        if case .stop(let summary) = actions[17] {
            XCTAssertEqual(summary, "Done!")
        } else {
            XCTFail("Expected stop")
        }
    }

    func testJSONToolCallParser() {
        let click = DesktopCommandParser.parseToolCall(
            name: "click_mouse",
            arguments: ["x": 640, "y": 360, "button": "right", "click_type": "double"]
        )
        XCTAssertEqual(click, .click(button: .right, count: .double, point: CGPoint(x: 640, y: 360)))

        let ink = DesktopCommandParser.parseToolCall(
            name: "ink_stroke",
            arguments: [
                "tool": "pen",
                "color": "#3566F0",
                "size": 6,
                "points": [["x": 10, "y": 20], ["x": 30, "y": 40]]
            ]
        )
        if case .ink(let cmd) = ink {
            XCTAssertEqual(cmd.tool, .pen)
            XCTAssertEqual(cmd.points.count, 2)
        } else {
            XCTFail("Expected ink stroke")
        }

        let note = DesktopCommandParser.parseToolCall(
            name: "memory_note",
            arguments: ["operation": "append", "path": "memory.md", "content": "User prefers Safari"]
        )
        XCTAssertEqual(note, .vfs(.append(path: "memory.md", content: "User prefers Safari")))

        let switchDisp = DesktopCommandParser.parseToolCall(
            name: "switch_display",
            arguments: ["display": "2"]
        )
        XCTAssertEqual(switchDisp, .switchDisplay(identifier: "2"))

        let inkSel = DesktopCommandParser.parseToolCall(
            name: "ink_stroke",
            arguments: [
                "tool": "selection",
                "selection_op": "paste",
                "paste_x": 320,
                "paste_y": 180,
                "points": [["x": 10, "y": 10], ["x": 80, "y": 80]]
            ]
        )
        if case .ink(let selCmd) = inkSel {
            XCTAssertEqual(selCmd.tool, .selection)
            XCTAssertEqual(selCmd.selectionOperation, .paste)
            XCTAssertEqual(selCmd.pasteOffset, CGPoint(x: 320, y: 180))
        } else {
            XCTFail("Expected selection ink command")
        }
    }

    func testFocusAppActionParsingSchemaAndNonDestructiveSafety() {
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "focus_app", arguments: ["name": "Codex"]),
            .focusApp(name: "Codex")
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "activate_app", arguments: ["app": "com.openai.codex"]),
            .focusApp(name: "com.openai.codex")
        )
        XCTAssertEqual(
            DesktopCommandParser.parseSingleLine("focus_app Google Chrome"),
            .focusApp(name: "Google Chrome")
        )

        let openAIToolNames = SkydiveToolSchemas.openAITools(forRealtime: false).compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        }
        XCTAssertTrue(openAIToolNames.contains("focus_app"))

        let focusAction = DesktopAction.focusApp(name: "Codex")
        XCTAssertFalse(SafetyGuardian.isMutatingAction(focusAction))
        XCTAssertEqual(SafetyGuardian.evaluate(action: focusAction, focus: nil, strictness: .strict).verdict, .allowed)
    }
}


