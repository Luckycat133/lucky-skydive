import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import SkydiveSupport
import UniformTypeIdentifiers

public enum DesktopCodec: String, Codable, CaseIterable, Sendable, Identifiable {
    case jpeg
    case h264
    case hevc

    public var id: String { rawValue }
}

public struct ScreenCaptureSettings: Codable, Hashable, Sendable {
    public var preferredDisplayUUID: String?
    public var fps: Double
    public var maxDimension: Int
    public var jpegQuality: Double
    public var includeSkydiveUI: Bool
    public var compositeCursor: Bool
    public var includeMultiDisplayStrip: Bool
    public var codec: DesktopCodec

    public init(
        preferredDisplayUUID: String? = nil,
        fps: Double = 2.0,
        maxDimension: Int = 1440,
        jpegQuality: Double = 0.72,
        includeSkydiveUI: Bool = false,
        compositeCursor: Bool = true,
        includeMultiDisplayStrip: Bool = true,
        codec: DesktopCodec = .jpeg
    ) {
        self.preferredDisplayUUID = preferredDisplayUUID
        self.fps = fps
        self.maxDimension = maxDimension
        self.jpegQuality = jpegQuality
        self.includeSkydiveUI = includeSkydiveUI
        self.compositeCursor = compositeCursor
        self.includeMultiDisplayStrip = includeMultiDisplayStrip
        self.codec = codec
    }
}

public struct CapturedFrame: Sendable {
    public let jpegData: Data
    public let pictureSize: CGSize
    public let displayBounds: CGRect
    public let displayID: CGDirectDisplayID
    public let displayUUID: String
    public let cursorLocation: CGPoint
    public let timestamp: SessionTimestamp
    public let multiDisplayLayout: DisplayStripLayout?

    public init(
        jpegData: Data,
        pictureSize: CGSize,
        displayBounds: CGRect,
        displayID: CGDirectDisplayID,
        displayUUID: String,
        cursorLocation: CGPoint,
        timestamp: SessionTimestamp = SessionTimestamp(),
        multiDisplayLayout: DisplayStripLayout? = nil
    ) {
        self.jpegData = jpegData
        self.pictureSize = pictureSize
        self.displayBounds = displayBounds
        self.displayID = displayID
        self.displayUUID = displayUUID
        self.cursorLocation = cursorLocation
        self.timestamp = timestamp
        self.multiDisplayLayout = multiDisplayLayout
    }

    public var base64JPEG: String {
        jpegData.base64EncodedString()
    }

    /// The primary viewport size (excluding any bottom multi-display thumbnail strip).
    public var primaryViewportSize: CGSize {
        multiDisplayLayout?.primaryViewportSize ?? pictureSize
    }

    /// Maps a point in encoded picture pixel coordinates to macOS global desktop points.
    public func desktopPoint(fromPicturePoint point: CGPoint) -> CGPoint {
        let vp = primaryViewportSize
        guard vp.width > 0, vp.height > 0 else {
            return displayBounds.origin
        }
        let nx = point.x / vp.width
        let ny = point.y / vp.height
        return CGPoint(
            x: displayBounds.minX + nx * displayBounds.width,
            y: displayBounds.minY + ny * displayBounds.height
        )
    }
}

/// Real-time ScreenCaptureKit stream + frame encoder mirroring Skydive's `DesktopVideo`.
public final class ScreenCaptureEngine: NSObject, @unchecked Sendable {
    public var onFrame: ((CapturedFrame) -> Void)?
    public var onSampleBuffer: ((CMSampleBuffer) -> Void)?
    public var onError: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "com.skydive.capture.video", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()

    private var stream: SCStream?
    private var settings = ScreenCaptureSettings()
    private var activeDisplay: LocalDisplayInfo?
    private var latestFrame: CapturedFrame?
    private var lastEmitUptime: UInt64 = 0
    private var isRunning = false

    public override init() {
        super.init()
    }

    public var currentDisplay: LocalDisplayInfo? {
        lock.lock()
        defer { lock.unlock() }
        return activeDisplay
    }

    public var currentLatestFrame: CapturedFrame? {
        lock.lock()
        defer { lock.unlock() }
        return latestFrame
    }

    public func start(settings: ScreenCaptureSettings) async throws {
        await stop()

        guard CGPreflightScreenCaptureAccess() else {
            throw SkydiveError.permissionDenied("Allow Screen Recording in System Settings → Privacy & Security, then return to Skydive.")
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let targetInfo = DisplaySelection.resolveDisplay(preferredUUID: settings.preferredDisplayUUID) else {
            throw SkydiveError.displayUnavailable("No local display is available.")
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetInfo.id }) ?? content.displays.first else {
            throw SkydiveError.displayUnavailable("The selected local display is unavailable.")
        }

        let excludedApps: [SCRunningApplication]
        if settings.includeSkydiveUI {
            excludedApps = []
        } else {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            excludedApps = content.applications.filter { $0.processID == ownPID }
        }

        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scaled = Self.scaledDimensions(
            source: targetInfo.bounds.size,
            maxDimension: settings.maxDimension
        )
        config.width = Int(scaled.width)
        config.height = Int(scaled.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, Int32(settings.fps.rounded()))))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = settings.compositeCursor
        config.queueDepth = 3

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)

        lock.withLock {
            self.settings = settings
            self.activeDisplay = targetInfo
            self.stream = scStream
            self.isRunning = true
            self.lastEmitUptime = 0
        }

        try await scStream.startCapture()
    }

    public func stop() async {
        let activeStream: SCStream? = {
            lock.lock()
            defer { lock.unlock() }
            self.isRunning = false
            let s = self.stream
            self.stream = nil
            return s
        }()

        if let activeStream {
            try? await activeStream.stopCapture()
        }
    }

    /// Captures a single fresh screenshot immediately (used both standalone and as a fresh picture after actions).
    public func captureSingleFrame(settings: ScreenCaptureSettings) async throws -> CapturedFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw SkydiveError.permissionDenied("Allow Screen Recording in System Settings → Privacy & Security.")
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let targetInfo = DisplaySelection.resolveDisplay(preferredUUID: settings.preferredDisplayUUID) else {
            throw SkydiveError.displayUnavailable("No local display is available.")
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetInfo.id }) ?? content.displays.first else {
            throw SkydiveError.displayUnavailable("The selected local display is unavailable.")
        }

        let excludedApps: [SCRunningApplication] = settings.includeSkydiveUI
            ? []
            : content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }

        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scaled = Self.scaledDimensions(source: targetInfo.bounds.size, maxDimension: settings.maxDimension)
        config.width = Int(scaled.width)
        config.height = Int(scaled.height)
        config.showsCursor = settings.compositeCursor

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        var finalImage = cgImage
        var stripLayout: DisplayStripLayout?

        let allDisplays = DisplaySelection.currentDisplays()
        if settings.includeMultiDisplayStrip && allDisplays.count > 1 {
            var imagesByID: [CGDirectDisplayID: CGImage] = [targetInfo.id: cgImage]
            for other in allDisplays where other.id != targetInfo.id {
                if let scOther = content.displays.first(where: { $0.displayID == other.id }) {
                    let otherFilter = SCContentFilter(display: scOther, excludingApplications: excludedApps, exceptingWindows: [])
                    let thumbCfg = SCStreamConfiguration()
                    let thumbSize = Self.scaledDimensions(source: other.bounds.size, maxDimension: 360)
                    thumbCfg.width = Int(thumbSize.width)
                    thumbCfg.height = Int(thumbSize.height)
                    thumbCfg.showsCursor = false
                    if let otherImg = try? await SCScreenshotManager.captureImage(contentFilter: otherFilter, configuration: thumbCfg) {
                        imagesByID[other.id] = otherImg
                    }
                }
            }
            let pointerDisplayID = DisplaySelection.displayContainingPointer()?.id ?? targetInfo.id
            if let composed = MultiDisplayComposer.compose(
                primaryImage: cgImage,
                primaryDisplay: targetInfo,
                allDisplays: allDisplays,
                imagesByDisplayID: imagesByID,
                pointerDisplayID: pointerDisplayID
            ) {
                finalImage = composed.image
                stripLayout = composed.layout
            }
        }

        guard let jpeg = encodeJPEG(cgImage: finalImage, quality: settings.jpegQuality) else {
            throw SkydiveError.apple("JPEG encoder could not encode the screen.")
        }

        let cursor = CGEvent(source: nil)?.location ?? .zero
        let frame = CapturedFrame(
            jpegData: jpeg,
            pictureSize: CGSize(width: finalImage.width, height: finalImage.height),
            displayBounds: targetInfo.bounds,
            displayID: targetInfo.id,
            displayUUID: targetInfo.uuid,
            cursorLocation: cursor,
            multiDisplayLayout: stripLayout
        )
        lock.withLock {
            self.activeDisplay = targetInfo
            self.latestFrame = frame
        }
        return frame
    }

    public static func scaledDimensions(source: CGSize, maxDimension: Int) -> CGSize {
        let maxD = CGFloat(max(320, maxDimension))
        guard source.width > 0, source.height > 0 else { return CGSize(width: 1280, height: 720) }
        let longest = max(source.width, source.height)
        let ratio = min(1.0, maxD / longest)
        let w = max(2, Int((source.width * ratio).rounded()) & ~1)
        let h = max(2, Int((source.height * ratio).rounded()) & ~1)
        return CGSize(width: w, height: h)
    }

    private func encodeJPEG(pixelBuffer: CVPixelBuffer, quality: Double) -> (Data, CGSize)? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard let cgImage = ciContext.createCGImage(ciImage, from: extent),
              let data = encodeJPEG(cgImage: cgImage, quality: quality) else {
            return nil
        }
        return (data, CGSize(width: cgImage.width, height: cgImage.height))
    }

    private func encodeJPEG(cgImage: CGImage, quality: Double) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: max(0.2, min(0.95, quality))
        ]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}

extension ScreenCaptureEngine: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }

        onSampleBuffer?(sampleBuffer)

        lock.lock()
        let running = isRunning
        let cfg = settings
        let display = activeDisplay
        let now = DispatchTime.now().uptimeNanoseconds
        let minDeltaNs = UInt64((1.0 / max(0.25, cfg.fps)) * 1_000_000_000.0)
        let shouldEmit = running && (now >= lastEmitUptime + minDeltaNs || lastEmitUptime == 0)
        if shouldEmit { lastEmitUptime = now }
        lock.unlock()

        guard shouldEmit, let display, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let (jpeg, size) = encodeJPEG(pixelBuffer: pixelBuffer, quality: cfg.jpegQuality) else { return }

        let cursor = CGEvent(source: nil)?.location ?? .zero
        let frame = CapturedFrame(
            jpegData: jpeg,
            pictureSize: size,
            displayBounds: display.bounds,
            displayID: display.id,
            displayUUID: display.uuid,
            cursorLocation: cursor
        )

        lock.lock()
        latestFrame = frame
        lock.unlock()

        onFrame?(frame)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        isRunning = false
        lock.unlock()
        onError?(error)
    }
}
