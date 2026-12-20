import AccessibilitySupport
import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport
import SkydiveTransceiver
import SkyPermissions
import XCTest

final class DiagnosticsPermissionsAndLogTests: XCTestCase {
    func testSecretRedactorRedactsQueryCredentials() {
        let queryScrubbed = SecretRedactor.redactURL("https://example.test/ws?api_key=secret_abc_999&room=1")
        XCTAssertFalse(queryScrubbed.contains("secret_abc_999"))
        XCTAssertTrue(queryScrubbed.contains("room=1"))
    }

    func testCaptureSettingsDecodingAndPermissionSnapshotInvariants() throws {
        let legacyJSON = """
        {"fps": 4.0, "maxDimension": 1024}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ScreenCaptureSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.fps, 4.0)
        XCTAssertEqual(decoded.maxDimension, 1024)
        XCTAssertEqual(decoded.codec, .jpeg)
        XCTAssertNil(decoded.pinnedWindowID)

        let missingBoth = PermissionSnapshot(screenRecording: false, accessibility: false, microphone: true)
        XCTAssertFalse(missingBoth.hasCorePermissions)
        XCTAssertFalse(missingBoth.hasAllPermissions)
        XCTAssertEqual(missingBoth.nextMissingCorePermission, .screenRecording)

        let missingAX = PermissionSnapshot(screenRecording: true, accessibility: false, microphone: true)
        XCTAssertFalse(missingAX.hasCorePermissions)
        XCTAssertEqual(missingAX.nextMissingCorePermission, .accessibility)

        let full = PermissionSnapshot(screenRecording: true, accessibility: true, microphone: true)
        XCTAssertTrue(full.hasCorePermissions)
        XCTAssertTrue(full.hasAllPermissions)
        XCTAssertNil(full.nextMissingCorePermission)
    }
}
