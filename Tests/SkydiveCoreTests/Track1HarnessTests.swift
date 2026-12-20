import AccessibilitySupport
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import ImageIO
import SkydiveTransceiver
import UniformTypeIdentifiers
import XCTest

final class Track1HarnessTests: XCTestCase {
    private func makeSolidPNG(width: Int, height: Int, gray: UInt8) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw XCTSkip("CGContext unavailable")
        }
        ctx.setFillColor(CGColor(gray: CGFloat(gray) / 255.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeCompositePNG(width: Int, height: Int, baseGray: UInt8, patchRect: CGRect, patchGray: UInt8) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw XCTSkip("CGContext unavailable")
        }
        ctx.setFillColor(CGColor(gray: CGFloat(baseGray) / 255.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Convert top-left picture-pixel `patchRect` into CoreGraphics bottom-left drawing space
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(gray: CGFloat(patchGray) / 255.0, alpha: 1.0))
        ctx.fill(patchRect)
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testMenuBarNavigatorMatchMenuTitle() {
        XCTAssertEqual(MenuBarNavigator.matchMenuTitle("File", candidate: "File"), 100)
        XCTAssertEqual(MenuBarNavigator.matchMenuTitle("file", candidate: "File"), 90)
        XCTAssertGreaterThan(MenuBarNavigator.matchMenuTitle("File", candidate: "文件"), 0)
        XCTAssertGreaterThan(MenuBarNavigator.matchMenuTitle("新建", candidate: "New"), 0)
        XCTAssertGreaterThan(MenuBarNavigator.matchMenuTitle("Scientific", candidate: "科学型"), 0)
        XCTAssertEqual(MenuBarNavigator.matchMenuTitle("NonExistent", candidate: "Edit"), 0)
    }

    func testAXStateDeltaSummarize() {
        let unchanged = AXStateDelta.summarize(
            previousApp: "Calculator",
            previousWindowTitle: "Calculator",
            previousLines: ["[1] StaticText val=\"0\""],
            currentApp: "Calculator",
            currentWindowTitle: "Calculator",
            currentLines: ["[1] StaticText val=\"0\""]
        )
        XCTAssertEqual(unchanged, "No visible Accessibility state change.")

        let changed = AXStateDelta.summarize(
            previousApp: "Finder",
            previousWindowTitle: "Desktop",
            previousLines: ["[1] StaticText val=\"0\""],
            currentApp: "Calculator",
            currentWindowTitle: "Scientific",
            currentLines: ["[1] StaticText val=\"739,490\""]
        )
        XCTAssertTrue(changed.contains("App changed: Finder → Calculator"))
        XCTAssertTrue(changed.contains("Window changed: Desktop → Scientific"))
        XCTAssertTrue(changed.contains("739,490"))
        XCTAssertLessThan(changed.count, 450)
    }

    func testLocalROIFingerprintIgnoresDistantChangesAndDetectsLocalChanges() throws {
        let before = try makeCompositePNG(
            width: 640,
            height: 480,
            baseGray: 40,
            patchRect: CGRect(x: 500, y: 400, width: 80, height: 60),
            patchGray: 40
        )
        let distantChanged = try makeCompositePNG(
            width: 640,
            height: 480,
            baseGray: 40,
            patchRect: CGRect(x: 500, y: 400, width: 80, height: 60),
            patchGray: 240
        )
        let localChanged = try makeCompositePNG(
            width: 640,
            height: 480,
            baseGray: 40,
            patchRect: CGRect(x: 100, y: 120, width: 80, height: 60),
            patchGray: 240
        )

        let roiCenter = CGPoint(x: 120, y: 140)
        let fpBefore = try XCTUnwrap(LocalROIFingerprint(imageData: before, center: roiCenter))
        let fpDistant = try XCTUnwrap(LocalROIFingerprint(imageData: distantChanged, center: roiCenter))
        let fpLocal = try XCTUnwrap(LocalROIFingerprint(imageData: localChanged, center: roiCenter))

        XCTAssertFalse(fpDistant.hasMeaningfulChange(comparedTo: fpBefore))
        XCTAssertTrue(fpLocal.hasMeaningfulChange(comparedTo: fpBefore))
    }

    func testDesktopActionTypeIntoAndInvokeMenuSummariesAndSafety() {
        let typeAction = DesktopAction.typeInto(
            targetText: "Search",
            nearPoint: CGPoint(x: 200, y: 100),
            text: "hello",
            submit: true
        )
        XCTAssertTrue(typeAction.humanSummary.contains("typeInto"))
        XCTAssertTrue(typeAction.humanSummary.contains("return"))
        XCTAssertTrue(SafetyGuardian.isMutatingAction(typeAction))

        let menuAction = DesktopAction.invokeMenu(path: ["File", "New"])
        XCTAssertTrue(menuAction.humanSummary.contains("menu("))
        XCTAssertTrue(SafetyGuardian.isMutatingAction(menuAction))
    }
}
