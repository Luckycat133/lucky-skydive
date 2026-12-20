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

    func testWorkflowSkillDistillRejectsRawClicksAndKeepsDeterministicActions() {
        let deterministic: [DesktopAction] = [
            .focusApp(name: "Calculator"),
            .typeInto(targetText: "input", nearPoint: nil, text: "2026*365", submit: true),
            .invokeMenu(path: ["Edit", "Copy"])
        ]
        XCTAssertNotNil(WorkflowSkillStore.distill(actions: deterministic))

        let withRawClick: [DesktopAction] = [
            .click(button: .left, count: .single, point: CGPoint(x: 120, y: 240))
        ]
        XCTAssertNil(WorkflowSkillStore.distill(actions: withRawClick))
    }
}
