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

final class DisplayLayoutAndSessionTests: XCTestCase {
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

    private func decodedImageDimensions(_ data: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }
        return CGSize(width: w, height: h)
    }

    func testLiveMacOSDisplaysAndScaling() {
        let displays = DisplaySelection.currentDisplays()
        XCTAssertFalse(displays.isEmpty, "Expected at least one active macOS display on this host")
        XCTAssertGreaterThan(displays[0].bounds.width, 0)
        XCTAssertFalse(displays[0].uuid.isEmpty)

        let scaled = ScreenCaptureEngine.scaledDimensions(source: CGSize(width: 3024, height: 1964), maxDimension: 1440)
        XCTAssertEqual(Int(scaled.width), 1440)
        XCTAssertEqual(Int(scaled.width) % 2, 0)
        XCTAssertEqual(Int(scaled.height) % 2, 0)
    }

    func testMultiDisplayComposerLayoutAndHitTest() {
        let d1 = LocalDisplayInfo(id: 1, uuid: "UUID-1", name: "Built-in Retina", bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), pixelSize: CGSize(width: 3024, height: 1964), scaleFactor: 2, isMain: true)
        let d2 = LocalDisplayInfo(id: 2, uuid: "UUID-2", name: "Studio Display", bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), pixelSize: CGSize(width: 5120, height: 2880), scaleFactor: 2, isMain: false)

        let layout = MultiDisplayComposer.computeLayout(
            primarySize: CGSize(width: 1440, height: 936),
            displays: [d1, d2],
            primaryDisplayID: 1,
            pointerDisplayID: 2
        )
        XCTAssertEqual(layout.slots.count, 2)
        XCTAssertGreaterThan(layout.stripHeight, 100)
        XCTAssertEqual(layout.compositeSize.height, 936 + layout.stripHeight)
        XCTAssertTrue(layout.slots[0].isActivePrimary)
        XCTAssertTrue(layout.slots[1].hasMousePointer)

        let centerOfSecond = CGPoint(x: layout.slots[1].thumbnailRect.midX, y: layout.slots[1].thumbnailRect.midY)
        XCTAssertEqual(layout.hitTestThumbnail(atPicturePoint: centerOfSecond)?.displayUUID, "UUID-2")
        XCTAssertNil(layout.hitTestThumbnail(atPicturePoint: CGPoint(x: 200, y: 200)))
    }

    func testScreenCaptureSettingsExceptingWindowTitlesAndLegacyDecode() throws {
        let defaults = ScreenCaptureSettings()
        XCTAssertTrue(defaults.exceptingWindowTitles.contains("Skydive Practice Lab"))
        XCTAssertTrue(defaults.exceptingWindowTitles.contains("Welcome to Skydive"))
        XCTAssertEqual(defaults.exceptingWindowTitles, ScreenCaptureSettings.defaultExceptingWindowTitles)

        let legacy = Data(#"""
        {"preferredDisplayUUID":"ABC-123","fps":4,"maxDimension":1920,"jpegQuality":0.5,
         "includeSkydiveUI":true,"compositeCursor":false,"includeMultiDisplayStrip":false,"codec":"hevc"}
        """#.utf8)
        let decoded = try JSONDecoder().decode(ScreenCaptureSettings.self, from: legacy)
        XCTAssertEqual(decoded.preferredDisplayUUID, "ABC-123")
        XCTAssertEqual(decoded.fps, 4)
        XCTAssertEqual(decoded.maxDimension, 1920)
        XCTAssertEqual(decoded.jpegQuality, 0.5)
        XCTAssertTrue(decoded.includeSkydiveUI)
        XCTAssertFalse(decoded.compositeCursor)
        XCTAssertFalse(decoded.includeMultiDisplayStrip)
        XCTAssertEqual(decoded.codec, .hevc)
        XCTAssertEqual(decoded.exceptingWindowTitles, ScreenCaptureSettings.defaultExceptingWindowTitles)

        let empty = try JSONDecoder().decode(ScreenCaptureSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, defaults)

        // An explicit list (including an empty opt-out) round-trips unchanged.
        for titles in [["Custom Window"], []] {
            let custom = ScreenCaptureSettings(exceptingWindowTitles: titles)
            let roundTripped = try JSONDecoder().decode(ScreenCaptureSettings.self, from: JSONEncoder().encode(custom))
            XCTAssertEqual(roundTripped.exceptingWindowTitles, titles)
            XCTAssertEqual(roundTripped, custom)
        }
    }
}

/// Deterministic, manually advanced clock for `PeriodSubstitutionGuard` tests.
final class ManualTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0

    var now: TimeInterval {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Iteration 2 audit coverage: OpenAI Realtime GA protocol, Gemini Live batched tool responses,
/// and extracted `SessionOrchestration` primitives.
final class SkydiveAuditIteration2Tests: XCTestCase {
    private func makeToolCall(id: String, name: String = "move_mouse") -> ProposedToolCall {
        ProposedToolCall(
            id: id,
            name: name,
            action: .move(point: CGPoint(x: 100, y: 200), speed: nil),
            rawArgumentsJSON: #"{"x":100,"y":200}"#
        )
    }

    // MARK: - TaskVFSScopeResolver

    func testCGWindowBoundsToAppKitCoordinateConversion() {
        let primaryHeight: CGFloat = 900

        // Window 100pt from top of primary display, height 500pt -> AppKit y = 900 - 100 - 500 = 300
        let cgBounds = CGRect(x: 220, y: 100, width: 715, height: 500)
        let appKit = SystemSettingsApp.cgWindowBoundsToAppKit(cgBounds, primaryScreenHeight: primaryHeight)
        XCTAssertEqual(appKit, CGRect(x: 220, y: 300, width: 715, height: 500))

        // Top-flush CG window (y = 0, height = 250) -> AppKit maxY == primaryHeight (y = 650)
        let topFlush = SystemSettingsApp.cgWindowBoundsToAppKit(
            CGRect(x: 0, y: 0, width: 400, height: 250),
            primaryScreenHeight: primaryHeight
        )
        XCTAssertEqual(topFlush.minY, 650)
        XCTAssertEqual(topFlush.maxY, 900)
    }

    func testDockedAccessoryFrameRightDockLeftFlipAndClamping() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835) // Dock + menu bar excluded
        let accessorySize = CGSize(width: 304, height: 420)
        let gap: CGFloat = 14

        // 1. Standard centered Settings window -> docks on the right, top-aligned
        let centeredSettings = CGRect(x: 200, y: 260, width: 715, height: 520) // maxX=915, maxY=780
        let rightLayout = SystemSettingsApp.dockedLayout(
            settingsFrame: centeredSettings,
            accessorySize: accessorySize,
            visibleScreenFrame: visible,
            gap: gap
        )
        XCTAssertEqual(rightLayout.dockSide, .right)
        XCTAssertEqual(rightLayout.accessoryFrame.minX, 915 + 14)
        XCTAssertEqual(rightLayout.accessoryFrame.maxY, centeredSettings.maxY)
        XCTAssertEqual(rightLayout.accessoryFrame.size, accessorySize)
        XCTAssertLessThan(rightLayout.arrowFrame.midX, rightLayout.accessoryFrame.minX)

        // 2. Settings window pushed near right edge -> flips smoothly to the left
        let rightEdgeSettings = CGRect(x: 700, y: 240, width: 715, height: 520) // maxX=1415, no room on right
        let leftLayout = SystemSettingsApp.dockedLayout(
            settingsFrame: rightEdgeSettings,
            accessorySize: accessorySize,
            visibleScreenFrame: visible,
            gap: gap
        )
        XCTAssertEqual(leftLayout.dockSide, .left)
        XCTAssertEqual(leftLayout.accessoryFrame.minX, 700 - 14 - 304)
        XCTAssertEqual(leftLayout.accessoryFrame.maxY, rightEdgeSettings.maxY)
        XCTAssertGreaterThan(leftLayout.arrowFrame.midX, leftLayout.accessoryFrame.maxX - 8)

        // 3. Settings window extending above/below visible screen -> clamped inside visibleScreenFrame
        let highSettings = CGRect(x: 150, y: 500, width: 715, height: 500) // maxY=1000 > visible.maxY(875)
        let clampedHigh = SystemSettingsApp.dockedAccessoryFrame(
            settingsFrame: highSettings,
            accessorySize: accessorySize,
            visibleScreenFrame: visible,
            gap: gap
        )
        XCTAssertEqual(clampedHigh.maxY, visible.maxY)
        XCTAssertGreaterThanOrEqual(clampedHigh.minY, visible.minY)

        let lowSettings = CGRect(x: 150, y: -50, width: 715, height: 300) // maxY=250 -> minY would be -170
        let clampedLow = SystemSettingsApp.dockedAccessoryFrame(
            settingsFrame: lowSettings,
            accessorySize: accessorySize,
            visibleScreenFrame: visible,
            gap: gap
        )
        XCTAssertEqual(clampedLow.minY, visible.minY)
        XCTAssertLessThanOrEqual(clampedLow.maxY, visible.maxY)
    }

    func testPermissionSidebarGuideStageTransitionsTouchIDAndRecoveryCopy() {
        var guide = PermissionSidebarGuide(
            permission: .screenRecording,
            stage: .openingSettings,
            offersTouchID: true
        )
        XCTAssertEqual(guide.stage, .openingSettings)
        XCTAssertEqual(guide.headlineTitle, "Allow Screen Recording")
        XCTAssertEqual(guide.authenticationTitle, "Confirm with Touch ID")
        XCTAssertTrue(guide.steps[0].isActive)
        XCTAssertFalse(guide.steps[1].isActive)
        XCTAssertFalse(guide.steps[2].isActive)

        // Settings window appears -> awaitingDragOrToggle
        guide.update(isGranted: false, settingsWindowVisible: true, hasAuthenticationWindow: false)
        XCTAssertEqual(guide.stage, .awaitingDragOrToggle)
        XCTAssertTrue(guide.steps[0].isActive)
        XCTAssertFalse(guide.steps[0].isCompleted)

        // SecurityAgent / LocalAuthentication prompt appears -> authentication
        guide.update(isGranted: false, settingsWindowVisible: true, hasAuthenticationWindow: true)
        XCTAssertEqual(guide.stage, .authentication)
        XCTAssertTrue(guide.steps[0].isCompleted)
        XCTAssertTrue(guide.steps[1].isActive)
        XCTAssertTrue(guide.statusSummary.contains("Touch ID"))

        // User cancels auth prompt without granting -> returns cleanly to awaitingDragOrToggle
        guide.update(isGranted: false, settingsWindowVisible: true, hasAuthenticationWindow: false)
        XCTAssertEqual(guide.stage, .awaitingDragOrToggle)

        // Permission granted -> granted
        guide.update(isGranted: true, settingsWindowVisible: true, hasAuthenticationWindow: false)
        XCTAssertEqual(guide.stage, .granted)
        XCTAssertTrue(guide.steps.allSatisfy(\.isCompleted))
        XCTAssertTrue(guide.steps[2].isActive)

        // Non-Touch-ID Mac falls back to password copy
        let passwordGuide = PermissionSidebarGuide(
            permission: .accessibility,
            stage: .authentication,
            offersTouchID: false
        )
        XCTAssertEqual(passwordGuide.headlineTitle, "Allow Accessibility")
        XCTAssertEqual(passwordGuide.authenticationTitle, "Enter your Mac password")
        XCTAssertTrue(passwordGuide.statusSummary.contains("Mac password"))

        // Stale signature recovery instructions reference `–` removal and re-dragging
        XCTAssertEqual(passwordGuide.existingEntryRecoveryTitle, "Already listed but still blocked?")
        XCTAssertTrue(passwordGuide.existingEntryRecoveryMessage.contains("–"))
        XCTAssertTrue(passwordGuide.existingEntryRecoveryMessage.contains("drag Skydive in again"))
    }

    func testCorePermissionNextMissingAndAutoAdvanceLogic() {
        let noneGranted = PermissionSnapshot(screenRecording: false, accessibility: false, microphone: false)
        XCTAssertEqual(noneGranted.nextMissingCorePermission, .screenRecording)
        XCTAssertEqual(
            PermissionSidebarGuide.nextCorePermission(after: .screenRecording, snapshot: noneGranted),
            .accessibility
        )

        let screenOnly = PermissionSnapshot(screenRecording: true, accessibility: false, microphone: false)
        XCTAssertEqual(screenOnly.nextMissingCorePermission, .accessibility)
        XCTAssertEqual(
            PermissionSidebarGuide.nextCorePermission(after: .screenRecording, snapshot: screenOnly),
            .accessibility
        )
        XCTAssertNil(
            PermissionSidebarGuide.nextCorePermission(after: .accessibility, snapshot: screenOnly)
        )

        let axOnly = PermissionSnapshot(screenRecording: false, accessibility: true, microphone: false)
        XCTAssertEqual(axOnly.nextMissingCorePermission, .screenRecording)
        XCTAssertEqual(
            PermissionSidebarGuide.nextCorePermission(after: .accessibility, snapshot: axOnly),
            .screenRecording
        )

        let bothCore = PermissionSnapshot(screenRecording: true, accessibility: true, microphone: false)
        XCTAssertNil(bothCore.nextMissingCorePermission)
        XCTAssertNil(PermissionSidebarGuide.nextCorePermission(after: .screenRecording, snapshot: bothCore))
        XCTAssertNil(PermissionSidebarGuide.nextCorePermission(after: .accessibility, snapshot: bothCore))
    }
}

/// Coverage for 7-level `ReasoningEffort` transport plumbing, `SystemCursorVisibilityGuard`,
/// `SessionTeardownGuard` generation protection, and all 5 Metal shaders.
final class SkydiveWorker4CTests: XCTestCase {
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

    private func decodedImageDimensions(_ data: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }
        return CGSize(width: w, height: h)
    }

    func testSystemCursorVisibilityGuardBalancedHideShowAndDeinitRestoration() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var hides = 0
            var shows = 0
            func recordHide() { lock.withLock { hides += 1 } }
            func recordShow() { lock.withLock { shows += 1 } }
        }

        let counter = Counter()
        do {
            let guardObj = SystemCursorVisibilityGuard(
                hideAction: { counter.recordHide() },
                showAction: { counter.recordShow() }
            )

            XCTAssertFalse(guardObj.isHidden)
            // Show when already visible is a strict no-op
            XCTAssertFalse(guardObj.restoreIfNeeded())
            XCTAssertEqual(counter.shows, 0)

            // Calling hide twice only triggers CoreGraphics hide once (0 -> 1)
            XCTAssertTrue(guardObj.hideIfNeeded())
            XCTAssertFalse(guardObj.hideIfNeeded())
            XCTAssertTrue(guardObj.isHidden)
            XCTAssertEqual(counter.hides, 1)

            // Calling show once restores cleanly (1 -> 0); second show is a no-op
            XCTAssertTrue(guardObj.restoreIfNeeded())
            XCTAssertFalse(guardObj.restoreIfNeeded())
            XCTAssertFalse(guardObj.isHidden)
            XCTAssertEqual(counter.shows, 1)

            // Leave hidden when going out of scope -> deinit must auto-restore
            XCTAssertTrue(guardObj.hideIfNeeded())
            XCTAssertEqual(counter.hides, 2)
        }
        XCTAssertEqual(counter.shows, 2, "deinit must restore hidden system cursor")

        // Treatment policy check
        XCTAssertTrue(SkydiveCursorOverlay.shouldHideSystemCursor(for: .skydive))
        XCTAssertTrue(SkydiveCursorOverlay.shouldHideSystemCursor(for: .cua))
        XCTAssertTrue(SkydiveCursorOverlay.shouldHideSystemCursor(for: .black))
        XCTAssertFalse(SkydiveCursorOverlay.shouldHideSystemCursor(for: .clickEffects))
        XCTAssertFalse(SkydiveCursorOverlay.shouldHideSystemCursor(for: .system))
    }

    func testSessionTeardownGuardSkipsStaleTeardownAfterRestart() {
        var guardState = SessionTeardownGuard()
        XCTAssertEqual(guardState.currentGeneration, 0)

        // Start session 1 -> generation 1
        let run1 = guardState.advance()
        XCTAssertEqual(run1, 1)
        XCTAssertTrue(guardState.shouldExecuteTeardown(forCapturedGeneration: run1))

        // Stop session 1 -> captures generation 2
        let stop1 = guardState.advance()
        XCTAssertEqual(stop1, 2)
        XCTAssertTrue(guardState.shouldExecuteTeardown(forCapturedGeneration: stop1))
        XCTAssertFalse(guardState.shouldExecuteTeardown(forCapturedGeneration: run1))

        // Immediately start session 2 before stop1 async teardown executes -> generation 3
        let run2 = guardState.advance()
        XCTAssertEqual(run2, 3)

        // Stale stop1 teardown MUST NOT stop session 2's newly started capture
        XCTAssertFalse(guardState.shouldExecuteTeardown(forCapturedGeneration: stop1))
        XCTAssertTrue(guardState.shouldExecuteTeardown(forCapturedGeneration: run2))
    }

    func testComposerAttachmentImageDownscalingTextTruncationAndClassification() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skydive-attachments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1a. Oversized RGBA PNG (2000x1000) -> downscaled max 1280px JPEG with flattened alpha
        let bigPNG = try makeSyntheticPNG(width: 2000, height: 1000, hasAlpha: true)
        let imgURL = tempDir.appendingPathComponent("hero.png")
        try bigPNG.write(to: imgURL)

        let imgAttachment = try XCTUnwrap(ComposerAttachment.fromFileURL(imgURL))
        XCTAssertEqual(imgAttachment.kind, .image)
        XCTAssertTrue(imgAttachment.isImage)
        XCTAssertEqual(imgAttachment.mimeType, "image/jpeg")
        XCTAssertEqual(imgAttachment.displayName, "hero.png")
        let jpegData = try XCTUnwrap(imgAttachment.imageJPEGData)
        XCTAssertEqual(imgAttachment.byteCount, jpegData.count)
        XCTAssertNotNil(imgAttachment.base64JPEG)
        let dims = try XCTUnwrap(decodedImageDimensions(jpegData))
        XCTAssertEqual(Int(dims.width), 1280)
        XCTAssertEqual(Int(dims.height), 640)

        // 1b. In-memory image attachment with fallback name
        let memImg = try XCTUnwrap(ComposerAttachment.fromImageData(bigPNG, name: "   "))
        XCTAssertEqual(memImg.displayName, "Image.jpg")
        XCTAssertEqual(memImg.kind, .image)
        XCTAssertNil(memImg.fileURL)

        // 1c. Large multi-byte UTF-8 text file (> 16 KB) -> boundary-safe truncation <= 16 KB
        let bigText = String(repeating: "空降Skydive🚀\n", count: 2200)
        let textURL = tempDir.appendingPathComponent("notes.md")
        try bigText.write(to: textURL, atomically: true, encoding: .utf8)

        let textAttachment = try XCTUnwrap(ComposerAttachment.fromFileURL(textURL))
        XCTAssertEqual(textAttachment.kind, .textFile)
        XCTAssertTrue(textAttachment.isText)
        let preview = try XCTUnwrap(textAttachment.textPreview)
        XCTAssertLessThanOrEqual(preview.utf8.count, ComposerAttachment.maxTextPreviewBytes)
        XCTAssertGreaterThan(preview.utf8.count, 15_000)
        XCTAssertGreaterThan(textAttachment.byteCount, preview.utf8.count)

        // 1d. Binary file with NUL bytes -> classified as `.file` with nil textPreview
        let binURL = tempDir.appendingPathComponent("archive.bin")
        try Data([0x00, 0x01, 0x02, 0xFF, 0x00, 0x42]).write(to: binURL)
        let binAttachment = try XCTUnwrap(ComposerAttachment.fromFileURL(binURL))
        XCTAssertEqual(binAttachment.kind, .file)
        XCTAssertNil(binAttachment.textPreview)
        XCTAssertNil(binAttachment.imageJPEGData)
        XCTAssertEqual(binAttachment.byteCount, 6)

        // 1e. Directory URL is rejected; empty text snippet is rejected
        XCTAssertNil(ComposerAttachment.fromFileURL(tempDir))
        XCTAssertNil(ComposerAttachment.fromTextSnippet("   \n\t "))

        let snippet = try XCTUnwrap(ComposerAttachment.fromTextSnippet("let x = 42", name: "code.swift"))
        XCTAssertEqual(snippet.kind, .textFile)
        XCTAssertEqual(snippet.displayName, "code.swift")
        XCTAssertEqual(snippet.textPreview, "let x = 42")
    }

    func testComposerAttachmentQueueLimitsDedupRemoveAndDrain() {
        var queue = ComposerAttachmentQueue(maxCount: 3, maxTotalBytes: 1_000)
        let urlA = URL(fileURLWithPath: "/tmp/skydive-a.txt")
        let urlB = URL(fileURLWithPath: "/tmp/skydive-b.txt")
        let urlC = URL(fileURLWithPath: "/tmp/skydive-c.txt")
        let urlD = URL(fileURLWithPath: "/tmp/skydive-d.txt")

        let a1 = ComposerAttachment(kind: .textFile, displayName: "a.txt", mimeType: "text/plain", byteCount: 300, fileURL: urlA, textPreview: "a")
        let aDupURL = ComposerAttachment(kind: .textFile, displayName: "a.txt", mimeType: "text/plain", byteCount: 300, fileURL: urlA, textPreview: "a2")
        let b = ComposerAttachment(kind: .textFile, displayName: "b.txt", mimeType: "text/plain", byteCount: 300, fileURL: urlB, textPreview: "b")
        let tooBig = ComposerAttachment(kind: .file, displayName: "huge.bin", mimeType: "application/octet-stream", byteCount: 500, fileURL: urlC)
        let c = ComposerAttachment(kind: .textFile, displayName: "c.txt", mimeType: "text/plain", byteCount: 300, fileURL: urlC, textPreview: "c")
        let d = ComposerAttachment(kind: .textFile, displayName: "d.txt", mimeType: "text/plain", byteCount: 50, fileURL: urlD, textPreview: "d")

        XCTAssertEqual(queue.add(a1), .added)
        XCTAssertEqual(queue.add(a1), .duplicate)
        XCTAssertEqual(queue.add(aDupURL), .duplicate)
        XCTAssertEqual(queue.add(b), .added)
        XCTAssertEqual(queue.add(tooBig), .maxTotalBytesReached(maxTotalBytes: 1_000))
        XCTAssertEqual(queue.add(c), .added)
        XCTAssertEqual(queue.add(d), .maxCountReached(maxCount: 3))
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.totalByteCount, 900)

        queue.remove(id: b.id)
        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(queue.totalByteCount, 600)

        let drained = queue.drain()
        XCTAssertEqual(drained.map(\.id), [a1.id, c.id])
        XCTAssertTrue(queue.isEmpty)

        // Default constants match spec (max 6 attachments, max 12 MB total)
        XCTAssertEqual(ComposerAttachmentQueue.defaultMaxCount, 6)
        XCTAssertEqual(ComposerAttachmentQueue.defaultMaxTotalBytes, 12 * 1024 * 1024)
    }

    func testAXTreeCacheTTLHitMissFocusChangeAndInvalidation() {
        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval = 100.0
            var now: TimeInterval {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }

        let clock = FakeClock()
        let cache = AXTreeCache(ttlSeconds: 0.22, clock: { clock.now })
        let keyA = AXTreeCacheKey(pid: 42, windowTitle: "Document A")
        let keyB = AXTreeCacheKey(pid: 42, windowTitle: "Document B")
        let presA = AccessibilityTreePresentation(text: "Tree A", focus: nil, nodeCount: 12)

        // Pure AXTreeCacheEntry boundary checks
        let entry = AXTreeCacheEntry(key: keyA, presentation: presA, capturedAt: 100.0)
        XCTAssertTrue(entry.isValid(for: keyA, at: 100.20, ttlSeconds: 0.22))
        XCTAssertFalse(entry.isValid(for: keyA, at: 100.25, ttlSeconds: 0.22))
        XCTAssertFalse(entry.isValid(for: keyB, at: 100.05, ttlSeconds: 0.22))
        XCTAssertFalse(entry.isValid(for: keyA, at: 99.9, ttlSeconds: 0.22))

        // Cold lookup -> miss
        XCTAssertNil(cache.lookup(for: keyA))
        XCTAssertEqual(cache.stats, AXTreeCacheStats(hits: 0, misses: 1))

        // Store and hit within TTL
        cache.store(presA, for: keyA)
        clock.now = 100.18
        XCTAssertEqual(cache.lookup(for: keyA), presA)
        XCTAssertEqual(cache.hits, 1)
        XCTAssertEqual(cache.misses, 1)

        // Focus/window change invalidates automatically -> miss
        XCTAssertNil(cache.lookup(for: keyB))
        XCTAssertNil(cache.currentEntry)
        XCTAssertEqual(cache.misses, 2)

        // Re-store and expire past TTL -> miss
        cache.store(presA, for: keyA)
        clock.now = 100.45 // 0.27s > 0.22s
        XCTAssertNil(cache.lookup(for: keyA))
        XCTAssertEqual(cache.misses, 3)

        // Explicit invalidate + resetStats
        cache.store(presA, for: keyA)
        cache.invalidate(resetStats: false)
        XCTAssertNil(cache.currentEntry)
        XCTAssertEqual(cache.hits, 1)
        cache.invalidate(resetStats: true)
        XCTAssertEqual(cache.stats, AXTreeCacheStats(hits: 0, misses: 0))
    }

    func testSkydiveWindowPinResolverCaptureSettingsAndCoordinateMapper() throws {
        let pin = SkydiveWindowPin(
            windowID: 888,
            ownerPID: 501,
            ownerName: "Safari",
            ownerBundleIdentifier: "com.apple.Safari",
            windowTitle: "Apple",
            bounds: CGRect(x: 100, y: 120, width: 1000, height: 700),
            pinnedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let moved = pin.updating(bounds: CGRect(x: 200, y: 150, width: 1000, height: 700), windowTitle: "Apple - Home")
        XCTAssertEqual(moved.windowID, 888)
        XCTAssertEqual(moved.windowTitle, "Apple - Home")
        XCTAssertEqual(moved.bounds.origin, CGPoint(x: 200, y: 150))

        // Codable round-trip
        let encodedPin = try JSONEncoder().encode(moved)
        let decodedPin = try JSONDecoder().decode(SkydiveWindowPin.self, from: encodedPin)
        XCTAssertEqual(decodedPin, moved)

        // WindowPinResolver pure dictionary parsing (filters own PID, offscreen, tiny, transparent, non-layer-0)
        let boundsDictA = CGRect(x: 120, y: 80, width: 900, height: 600).dictionaryRepresentation
        let boundsDictOwn = CGRect(x: 0, y: 0, width: 400, height: 200).dictionaryRepresentation
        let boundsDictTiny = CGRect(x: 10, y: 10, width: 30, height: 20).dictionaryRepresentation
        let rawList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: 101 as UInt32),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowOwnerPID as String: NSNumber(value: 999 as Int32),
                kCGWindowOwnerName as String: "Skydive",
                kCGWindowName as String: "HUD",
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowIsOnscreen as String: NSNumber(value: true),
                kCGWindowBounds as String: boundsDictOwn
            ],
            [
                kCGWindowNumber as String: NSNumber(value: 202 as UInt32),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowOwnerPID as String: NSNumber(value: 501 as Int32),
                kCGWindowOwnerName as String: "Safari",
                kCGWindowName as String: "Docs",
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowIsOnscreen as String: NSNumber(value: true),
                kCGWindowBounds as String: boundsDictA
            ],
            [
                kCGWindowNumber as String: NSNumber(value: 303 as UInt32),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowOwnerPID as String: NSNumber(value: 502 as Int32),
                kCGWindowOwnerName as String: "Tiny",
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: boundsDictTiny
            ],
            [
                kCGWindowNumber as String: NSNumber(value: 404 as UInt32),
                kCGWindowLayer as String: NSNumber(value: 25),
                kCGWindowOwnerPID as String: NSNumber(value: 503 as Int32),
                kCGWindowOwnerName as String: "Overlay",
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: boundsDictA
            ]
        ]

        let pinnable = WindowPinResolver.parsePinnableWindows(from: rawList, excludingOwnProcess: true, ownPID: 999)
        XCTAssertEqual(pinnable.count, 1)
        XCTAssertEqual(pinnable[0].windowID, 202)
        XCTAssertEqual(pinnable[0].ownerName, "Safari")
        XCTAssertEqual(pinnable[0].windowTitle, "Docs")
        XCTAssertEqual(WindowPinResolver.parseBounds(from: rawList, matchingWindowID: 202), CGRect(x: 120, y: 80, width: 900, height: 600))
        XCTAssertNil(WindowPinResolver.parseBounds(from: rawList, matchingWindowID: 99999))

        // Backward-compatible ScreenCaptureSettings Codable (legacy JSON without pinnedWindowID decodes cleanly)
        let legacyJSON = Data(#"{"fps":3.0,"maxDimension":1280}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(ScreenCaptureSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.fps, 3.0)
        XCTAssertEqual(decodedLegacy.maxDimension, 1280)
        XCTAssertNil(decodedLegacy.pinnedWindowID)
        XCTAssertNil(decodedLegacy.pinnedWindowTitle)

        // CapturedFrame window-pinned flag & WindowPinCoordinateMapper
        let pinnedFrame = CapturedFrame(
            jpegData: Data([0xFF, 0xD8]),
            pictureSize: CGSize(width: 900, height: 600),
            displayBounds: CGRect(x: 120, y: 80, width: 900, height: 600),
            displayID: 1,
            displayUUID: "MAIN",
            cursorLocation: CGPoint(x: 450, y: 300),
            pinnedWindowID: 202,
            pinnedWindowTitle: "Docs"
        )
        XCTAssertTrue(pinnedFrame.isWindowPinned)

        let mapper = WindowPinCoordinateMapper(
            windowID: 202,
            windowTitle: "Docs",
            windowBounds: CGRect(x: 120, y: 80, width: 900, height: 600),
            pictureSize: CGSize(width: 450, height: 300)
        )
        XCTAssertEqual(mapper.desktopPoint(fromPicturePoint: CGPoint(x: 225, y: 150)), CGPoint(x: 570, y: 380))
        XCTAssertEqual(mapper.desktopPoint(fromPicturePoint: CGPoint(x: 999, y: -50), clampToWindow: true), CGPoint(x: 1020, y: 80))
        XCTAssertTrue(mapper.contains(desktopPoint: CGPoint(x: 570, y: 380)))
        XCTAssertFalse(mapper.contains(desktopPoint: CGPoint(x: 10, y: 10)))
    }

    // MARK: - 3. SkyPermissions Morph Geometry, FolderGuideInstruction & SystemSettingsApp

    @MainActor
    func testPermissionRowTransitionGeometryRegistryAndReduceMotion() {
        let src = CGRect(x: 100, y: 200, width: 320, height: 72)
        let dst = CGRect(x: 740, y: 260, width: 304, height: 420)

        // Endpoints exact, midpoint lifts vertically by exact arcHeight
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedFrame(from: src, to: dst, progress: 0, arcHeight: 40), src)
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedFrame(from: src, to: dst, progress: 1, arcHeight: 40), dst)
        let mid = PermissionRowTransitionGeometry.interpolatedFrame(from: src, to: dst, progress: 0.5, arcHeight: 40)
        XCTAssertEqual(mid.origin.x, 420, accuracy: 1e-6)
        XCTAssertEqual(mid.origin.y, 230 + 40, accuracy: 1e-6)
        XCTAssertEqual(mid.size.width, 312, accuracy: 1e-6)
        XCTAssertEqual(mid.size.height, 246, accuracy: 1e-6)

        // Out-of-bounds progress clamps cleanly
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedFrame(from: src, to: dst, progress: -0.5, arcHeight: 40), src)
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedFrame(from: src, to: dst, progress: 1.8, arcHeight: 40), dst)

        // Corner radius interpolation 16 -> 24 forward, 24 -> 16 reverse
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedCornerRadius(progress: 0), 16, accuracy: 1e-6)
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedCornerRadius(progress: 0.5), 20, accuracy: 1e-6)
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedCornerRadius(progress: 1), 24, accuracy: 1e-6)
        XCTAssertEqual(PermissionRowTransitionGeometry.interpolatedCornerRadius(from: 24, to: 16, progress: 0.25), 22, accuracy: 1e-6)

        // Spring ease monotonic from 0 -> 1
        var prev: CGFloat = -0.01
        for step in 0...10 {
            let v = PermissionRowTransitionGeometry.springEase(CGFloat(step) / 10.0)
            XCTAssertGreaterThanOrEqual(v, prev)
            prev = v
        }
        XCTAssertEqual(PermissionRowTransitionGeometry.springEase(0), 0, accuracy: 1e-9)
        XCTAssertEqual(PermissionRowTransitionGeometry.springEase(1), 1, accuracy: 1e-9)

        // Cross-fade opacities & recommended arc height clamping
        XCTAssertEqual(PermissionRowTransitionGeometry.sourceContentOpacity(progress: 0), 1.0, accuracy: 1e-6)
        XCTAssertEqual(PermissionRowTransitionGeometry.sourceContentOpacity(progress: 0.6), 0.0, accuracy: 1e-6)
        XCTAssertEqual(PermissionRowTransitionGeometry.destinationContentOpacity(progress: 0.25), 0.0, accuracy: 1e-6)
        XCTAssertEqual(PermissionRowTransitionGeometry.destinationContentOpacity(progress: 1.0), 1.0, accuracy: 1e-6)
        let arc = PermissionRowTransitionGeometry.recommendedArcHeight(from: src, to: dst)
        XCTAssertGreaterThanOrEqual(arc, 22)
        XCTAssertLessThanOrEqual(arc, 64)

        // Registry rejects degenerate frames, stores valid frames
        let registry = PermissionRowSourceRegistry()
        registry.register(frame: CGRect(x: 0, y: 0, width: 5, height: 5), for: .screenRecording)
        XCTAssertNil(registry.frame(for: .screenRecording))
        registry.register(frame: src, for: .screenRecording)
        XCTAssertEqual(registry.frame(for: .screenRecording), src)
        registry.unregister(for: .screenRecording)
        XCTAssertNil(registry.frame(for: .screenRecording))

        // Transition controller skips animation immediately under Reduce Motion
        let controller = SystemSettingsAccessoryTransitionController(reduceMotionProvider: { true })
        var didComplete = false
        controller.animateForward(for: .screenRecording, from: src, to: dst) {
            didComplete = true
        }
        XCTAssertTrue(didComplete)
        XCTAssertFalse(controller.isAnimating)
    }

    func testFolderGuideInstructionAndSystemSettingsAppHeuristics() {
        // FolderGuideInstruction scopes & deep-links
        let docs = FolderGuideInstruction(scope: .documents)
        XCTAssertFalse(docs.requiresFullDiskAccess)
        XCTAssertEqual(docs.privacyURL?.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
        XCTAssertEqual(docs.settingsPaneTitle, "Files & Folders")
        XCTAssertEqual(docs.headlineTitle, "Allow Access to Documents")
        XCTAssertEqual(docs.steps.count, 3)

        let library = FolderGuideInstruction(scope: .library, showsRecovery: true)
        XCTAssertTrue(library.requiresFullDiskAccess)
        XCTAssertTrue(library.showsRecovery)
        XCTAssertEqual(library.privacyURL?.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        XCTAssertEqual(library.settingsPaneTitle, "Full Disk Access")

        let fullDisk = FolderGuideInstruction(scope: .fullDisk)
        XCTAssertEqual(fullDisk.headlineTitle, "Allow Full Disk Access")
        XCTAssertTrue(fullDisk.requiresFullDiskAccess)

        let inferredMail = FolderGuideInstruction(folderName: "Mail")
        XCTAssertTrue(inferredMail.requiresFullDiskAccess)
        XCTAssertEqual(inferredMail.privacyURL, FolderGuideInstruction.fullDiskAccessURL)

        // SystemSettingsApp.isSettingsContextActive
        XCTAssertTrue(SystemSettingsApp.isSettingsContextActive(frontmostBundleID: "com.apple.systempreferences", skydiveBundleID: "com.skydive.app", hasAuthWindow: false))
        XCTAssertTrue(SystemSettingsApp.isSettingsContextActive(frontmostBundleID: "com.skydive.app", skydiveBundleID: "com.skydive.app", hasAuthWindow: false))
        XCTAssertTrue(SystemSettingsApp.isSettingsContextActive(frontmostBundleID: "com.apple.SecurityAgent", skydiveBundleID: "com.skydive.app", hasAuthWindow: false))
        XCTAssertTrue(SystemSettingsApp.isSettingsContextActive(frontmostBundleID: "com.apple.Safari", skydiveBundleID: "com.skydive.app", hasAuthWindow: true))
        XCTAssertFalse(SystemSettingsApp.isSettingsContextActive(frontmostBundleID: "com.apple.Safari", skydiveBundleID: "com.skydive.app", hasAuthWindow: false))
        XCTAssertFalse(SystemSettingsApp.isSettingsContextActive(frontmostBundleID: nil, skydiveBundleID: "com.skydive.app", hasAuthWindow: false))

        // SystemSettingsApp.isAuthenticationWindowCandidate
        let normalAuthBounds = CGRect(x: 400, y: 260, width: 420, height: 240)
        XCTAssertTrue(SystemSettingsApp.isAuthenticationWindowCandidate(
            ownerName: "SecurityAgent",
            layer: 1000,
            bounds: normalAuthBounds,
            alpha: 1.0,
            isSystemSettingsRunning: true
        ))
        XCTAssertTrue(SystemSettingsApp.isAuthenticationWindowCandidate(
            ownerName: "LocalAuthentication",
            layer: 25,
            bounds: normalAuthBounds,
            alpha: 0.95,
            isSystemSettingsRunning: true
        ))
        XCTAssertFalse(SystemSettingsApp.isAuthenticationWindowCandidate(
            ownerName: "SecurityAgent",
            layer: 1000,
            bounds: normalAuthBounds,
            alpha: 1.0,
            isSystemSettingsRunning: false
        ))
        XCTAssertFalse(SystemSettingsApp.isAuthenticationWindowCandidate(
            ownerName: "Safari",
            layer: 0,
            bounds: normalAuthBounds,
            alpha: 1.0,
            isSystemSettingsRunning: true
        ))
        XCTAssertFalse(SystemSettingsApp.isAuthenticationWindowCandidate(
            ownerName: "SecurityAgent",
            layer: 1000,
            bounds: CGRect(x: 0, y: 0, width: 40, height: 40),
            alpha: 1.0,
            isSystemSettingsRunning: true
        ))
    }

    // MARK: - 4. All 5 Metal Shaders Compile + Build Render Pipelines on Real Apple Silicon GPU

    func testDesktopInputDesktopPointDoesNotDeadlockAndAppliesGuardRails() {
        let settings = DesktopInputSettings(keepMouseBelowMenuBar: true, avoidDock: true)
        let input = DesktopInput(
            settings: settings,
            displayBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            pictureSize: CGSize(width: 1280, height: 720)
        )
        // Regression guard for NSLock self-deadlock when reading settings inside `desktopPoint(from:)`
        let center = input.desktopPoint(from: CGPoint(x: 640, y: 360))
        XCTAssertEqual(center.x, 960, accuracy: 0.5)
        XCTAssertEqual(center.y, 540, accuracy: 0.5)

        let topClamped = input.desktopPoint(from: CGPoint(x: 100, y: 0))
        XCTAssertEqual(topClamped.y, 26, accuracy: 0.5)

        let bottomClamped = input.desktopPoint(from: CGPoint(x: 100, y: 720))
        XCTAssertEqual(bottomClamped.y, 1070, accuracy: 0.5)
    }
}


