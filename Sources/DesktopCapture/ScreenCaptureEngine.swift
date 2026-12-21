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
    /// Titles of Skydive's own windows that stay visible to the agent even when
    /// Skydive's UI is excluded from capture (so it can see and drive Practice Lab).
    public var exceptingWindowTitles: [String]
    /// Optional `CGWindowID` to pin capture to a specific target window. When `nil`
    /// (or if the pinned window closes), capture falls back gracefully to the full display.
    public var pinnedWindowID: CGWindowID?
    /// Optional display title metadata for the currently pinned target window.
    public var pinnedWindowTitle: String?
    /// Composites Set-of-Marks `[N]` badges onto the screenshot sent to the vision model
    /// (never drawn onto the user's real screen) to boost click accuracy on dense UIs.
    public var enableSetOfMarks: Bool
    /// Automatically blacks out password / macOS Secure Input fields in screenshots before
    /// sending frames to any model (inspired by Freefall's SecureFieldMask).
    public var maskSecureFields: Bool

    public static let defaultExceptingWindowTitles = ["Skydive Practice Lab", "Welcome to Skydive"]

    public init(
        preferredDisplayUUID: String? = nil,
        fps: Double = 2.0,
        maxDimension: Int = 1280,
        jpegQuality: Double = 0.68,
        includeSkydiveUI: Bool = false,
        compositeCursor: Bool = true,
        includeMultiDisplayStrip: Bool = true,
        codec: DesktopCodec = .jpeg,
        exceptingWindowTitles: [String] = ScreenCaptureSettings.defaultExceptingWindowTitles,
        pinnedWindowID: CGWindowID? = nil,
        pinnedWindowTitle: String? = nil,
        enableSetOfMarks: Bool = true,
        maskSecureFields: Bool = true
    ) {
        self.preferredDisplayUUID = preferredDisplayUUID
        self.fps = fps
        self.maxDimension = maxDimension
        self.jpegQuality = jpegQuality
        self.includeSkydiveUI = includeSkydiveUI
        self.compositeCursor = compositeCursor
        self.includeMultiDisplayStrip = includeMultiDisplayStrip
        self.codec = codec
        self.exceptingWindowTitles = exceptingWindowTitles
        self.pinnedWindowID = pinnedWindowID
        self.pinnedWindowTitle = pinnedWindowTitle
        self.enableSetOfMarks = enableSetOfMarks
        self.maskSecureFields = maskSecureFields
    }

    private enum CodingKeys: String, CodingKey {
        case preferredDisplayUUID
        case fps
        case maxDimension
        case jpegQuality
        case includeSkydiveUI
        case compositeCursor
        case includeMultiDisplayStrip
        case codec
        case exceptingWindowTitles
        case pinnedWindowID
        case pinnedWindowTitle
        case enableSetOfMarks
        case maskSecureFields
    }

    /// Tolerant decoding so previously persisted settings (missing newer keys) keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ScreenCaptureSettings()
        preferredDisplayUUID = try c.decodeIfPresent(String.self, forKey: .preferredDisplayUUID)
        fps = try c.decodeIfPresent(Double.self, forKey: .fps) ?? defaults.fps
        maxDimension = try c.decodeIfPresent(Int.self, forKey: .maxDimension) ?? defaults.maxDimension
        jpegQuality = try c.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? defaults.jpegQuality
        includeSkydiveUI = try c.decodeIfPresent(Bool.self, forKey: .includeSkydiveUI) ?? defaults.includeSkydiveUI
        compositeCursor = try c.decodeIfPresent(Bool.self, forKey: .compositeCursor) ?? defaults.compositeCursor
        includeMultiDisplayStrip = try c.decodeIfPresent(Bool.self, forKey: .includeMultiDisplayStrip) ?? defaults.includeMultiDisplayStrip
        codec = try c.decodeIfPresent(DesktopCodec.self, forKey: .codec) ?? defaults.codec
        exceptingWindowTitles = try c.decodeIfPresent([String].self, forKey: .exceptingWindowTitles) ?? defaults.exceptingWindowTitles
        pinnedWindowID = try c.decodeIfPresent(CGWindowID.self, forKey: .pinnedWindowID)
        pinnedWindowTitle = try c.decodeIfPresent(String.self, forKey: .pinnedWindowTitle)
        enableSetOfMarks = try c.decodeIfPresent(Bool.self, forKey: .enableSetOfMarks) ?? defaults.enableSetOfMarks
        maskSecureFields = try c.decodeIfPresent(Bool.self, forKey: .maskSecureFields) ?? defaults.maskSecureFields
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
    /// Non-nil when this frame was captured from a pinned target window rather than a full display.
    public let pinnedWindowID: CGWindowID?
    /// Title metadata of the pinned window when `pinnedWindowID` is set.
    public let pinnedWindowTitle: String?

    public init(
        jpegData: Data,
        pictureSize: CGSize,
        displayBounds: CGRect,
        displayID: CGDirectDisplayID,
        displayUUID: String,
        cursorLocation: CGPoint,
        timestamp: SessionTimestamp = SessionTimestamp(),
        multiDisplayLayout: DisplayStripLayout? = nil,
        pinnedWindowID: CGWindowID? = nil,
        pinnedWindowTitle: String? = nil
    ) {
        self.jpegData = jpegData
        self.pictureSize = pictureSize
        self.displayBounds = displayBounds
        self.displayID = displayID
        self.displayUUID = displayUUID
        self.cursorLocation = cursorLocation
        self.timestamp = timestamp
        self.multiDisplayLayout = multiDisplayLayout
        self.pinnedWindowID = pinnedWindowID
        self.pinnedWindowTitle = pinnedWindowTitle
    }

    public var isWindowPinned: Bool {
        pinnedWindowID != nil
    }

    public var base64JPEG: String {
        jpegData.base64EncodedString()
    }

    /// Returns a copy of this frame with updated JPEG bytes (e.g. after Set-of-Marks visual annotation).
    public func replacingJPEG(_ newJPEG: Data) -> CapturedFrame {
        CapturedFrame(
            jpegData: newJPEG,
            pictureSize: pictureSize,
            displayBounds: displayBounds,
            displayID: displayID,
            displayUUID: displayUUID,
            cursorLocation: cursorLocation,
            timestamp: timestamp,
            multiDisplayLayout: multiDisplayLayout,
            pinnedWindowID: pinnedWindowID,
            pinnedWindowTitle: pinnedWindowTitle
        )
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

    // Temporary multi-display peek (overrides the captured display without touching preferredDisplayUUID).
    private var peekDisplayUUID: String?
    private var peekExpiryUptime: UInt64?
    private var peekOriginPointerDisplayID: CGDirectDisplayID?
    private var peekGeneration: UInt64 = 0

    // Serialized SCStream filter reconciliation + voice-mode auxiliary caches.
    private var filterReconcileTask: Task<Void, Never>?
    private var isRetargeting = false
    private var exceptedWindowIDs: Set<CGWindowID> = []
    private var activePinnedWindowID: CGWindowID?
    private var activePinnedWindowTitle: String?
    private var activePinnedBounds: CGRect?
    private var cachedDisplays: [LocalDisplayInfo] = []
    private var thumbnailCache: [CGDirectDisplayID: CGImage] = [:]
    private var lastAuxRefreshUptime: UInt64 = 0
    private var auxRefreshInFlight = false

    private static let auxRefreshIntervalNs: UInt64 = 3_000_000_000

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

    /// Currently active pinned window ID, or `nil` when capturing a full display.
    public var currentPinnedWindowID: CGWindowID? {
        lock.withLock { activePinnedWindowID }
    }

    /// Dynamically updates or clears the pinned target window on a running capture stream,
    /// reconciling the live `SCStream` filter (with automatic full-display fallback if closed).
    public func setPinnedWindow(id: CGWindowID?, title: String? = nil) {
        lock.withLock {
            settings.pinnedWindowID = id
            settings.pinnedWindowTitle = id == nil ? nil : title
        }
        reconcileStreamFilter(retargetDisplay: true)
    }

    /// Display UUID currently being peeked at, or nil when following the permanent
    /// `preferredDisplayUUID` / mouse pointer. Setting it starts a 15 s peek.
    public var activePeekDisplayUUID: String? {
        get {
            _ = clearPeekIfPointerMovedDisplay()
            return lock.withLock { currentPeekLocked() }
        }
        set { setTemporaryPeek(displayUUID: newValue) }
    }

    /// Temporarily captures `displayUUID` (e.g. after the agent clicks a strip thumbnail)
    /// without overwriting the permanent `preferredDisplayUUID`. Passing nil, letting the
    /// peek expire, or moving the pointer onto a different display returns capture to the
    /// preferred display (follow-mouse when unset).
    public func setTemporaryPeek(displayUUID: String?, durationSeconds: TimeInterval = 15) {
        let trimmed = displayUUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uuid = (trimmed?.isEmpty ?? true) ? nil : trimmed
        let duration = max(0, durationSeconds)
        let now = DispatchTime.now().uptimeNanoseconds
        let originPointerDisplayID: CGDirectDisplayID? = (uuid != nil && duration > 0)
            ? DisplaySelection.displayContainingPointer()?.id
            : nil

        let generation: UInt64 = lock.withLock {
            peekGeneration &+= 1
            if let uuid, duration > 0 {
                peekDisplayUUID = uuid
                peekExpiryUptime = now + UInt64(duration * 1_000_000_000)
                peekOriginPointerDisplayID = originPointerDisplayID
            } else {
                peekDisplayUUID = nil
                peekExpiryUptime = nil
                peekOriginPointerDisplayID = nil
            }
            return peekGeneration
        }

        if uuid != nil, duration > 0 {
            queue.asyncAfter(deadline: .now() + duration) { [weak self] in
                self?.expirePeek(generation: generation)
            }
        }
        reconcileStreamFilter(retargetDisplay: true)
    }

    private func expirePeek(generation: UInt64) {
        let expired: Bool = lock.withLock {
            guard peekGeneration == generation, peekDisplayUUID != nil else { return false }
            peekDisplayUUID = nil
            peekExpiryUptime = nil
            peekOriginPointerDisplayID = nil
            return true
        }
        if expired {
            reconcileStreamFilter(retargetDisplay: true)
        }
    }

    /// Auto-clears the temporary peek when the physical mouse pointer moves onto a
    /// different display than the one it occupied when the peek started.
    @discardableResult
    private func clearPeekIfPointerMovedDisplay() -> Bool {
        let originID: CGDirectDisplayID? = lock.withLock {
            guard currentPeekLocked() != nil else { return nil }
            return peekOriginPointerDisplayID
        }
        guard let originID else { return false }
        guard let currentPointerDisplayID = DisplaySelection.displayContainingPointer()?.id,
              currentPointerDisplayID != originID else {
            return false
        }
        return lock.withLock {
            guard peekDisplayUUID != nil, peekOriginPointerDisplayID == originID else { return false }
            peekDisplayUUID = nil
            peekExpiryUptime = nil
            peekOriginPointerDisplayID = nil
            return true
        }
    }

    /// Must be called with `lock` held.
    private func currentPeekLocked() -> String? {
        if let expiry = peekExpiryUptime, DispatchTime.now().uptimeNanoseconds >= expiry {
            peekDisplayUUID = nil
            peekExpiryUptime = nil
            peekOriginPointerDisplayID = nil
        }
        return peekDisplayUUID
    }

    private func effectiveDisplayUUID(preferred: String?) -> String? {
        _ = clearPeekIfPointerMovedDisplay()
        return lock.withLock { currentPeekLocked() } ?? preferred
    }

    public func start(settings: ScreenCaptureSettings) async throws {
        await stop()

        guard CGPreflightScreenCaptureAccess() else {
            throw SkydiveError.permissionDenied("Allow Screen Recording in System Settings → Privacy & Security, then return to Skydive.")
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let targetUUID = effectiveDisplayUUID(preferred: settings.preferredDisplayUUID)
        guard let targetInfo = DisplaySelection.resolveDisplay(preferredUUID: targetUUID) else {
            throw SkydiveError.displayUnavailable("No local display is available.")
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetInfo.id }) ?? content.displays.first else {
            throw SkydiveError.displayUnavailable("The selected local display is unavailable.")
        }

        let target = Self.resolveCaptureTarget(
            content: content,
            display: scDisplay,
            displayInfo: targetInfo,
            settings: settings
        )
        let config = Self.makeStreamConfiguration(forBounds: target.captureBounds, settings: settings)

        let scStream = SCStream(filter: target.filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)

        let excepted = Set(Self.exceptedWindows(content: content, settings: settings).map(\.windowID))
        let displays = DisplaySelection.currentDisplays()
        lock.withLock {
            self.settings = settings
            self.activeDisplay = targetInfo
            self.stream = scStream
            self.isRunning = true
            self.isRetargeting = false
            self.lastEmitUptime = 0
            self.exceptedWindowIDs = excepted
            self.activePinnedWindowID = target.pinnedWindowID
            self.activePinnedWindowTitle = target.pinnedWindowTitle
            self.activePinnedBounds = target.isWindowPinned ? target.captureBounds : nil
            self.cachedDisplays = displays
            self.thumbnailCache = [:]
            self.lastAuxRefreshUptime = 0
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
            self.activePinnedWindowID = nil
            self.activePinnedWindowTitle = nil
            self.activePinnedBounds = nil
            self.thumbnailCache = [:]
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
        let targetUUID = effectiveDisplayUUID(preferred: settings.preferredDisplayUUID)
        guard let targetInfo = DisplaySelection.resolveDisplay(preferredUUID: targetUUID) else {
            throw SkydiveError.displayUnavailable("No local display is available.")
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetInfo.id }) ?? content.displays.first else {
            throw SkydiveError.displayUnavailable("The selected local display is unavailable.")
        }

        let resolvedTarget = Self.resolveCaptureTarget(
            content: content,
            display: scDisplay,
            displayInfo: targetInfo,
            settings: settings
        )
        let config = SCStreamConfiguration()
        let scaled = Self.scaledDimensions(source: resolvedTarget.captureBounds.size, maxDimension: settings.maxDimension)
        config.width = Int(scaled.width)
        config.height = Int(scaled.height)
        config.showsCursor = settings.compositeCursor

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: resolvedTarget.filter, configuration: config)
        var finalImage = cgImage
        var stripLayout: DisplayStripLayout?

        let allDisplays = DisplaySelection.currentDisplays()
        if !resolvedTarget.isWindowPinned && settings.includeMultiDisplayStrip && allDisplays.count > 1 {
            var imagesByID: [CGDirectDisplayID: CGImage] = [targetInfo.id: cgImage]
            for other in allDisplays where other.id != targetInfo.id {
                if let scOther = content.displays.first(where: { $0.displayID == other.id }) {
                    let otherFilter = Self.makeFilter(content: content, display: scOther, settings: settings)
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
            displayBounds: resolvedTarget.captureBounds,
            displayID: targetInfo.id,
            displayUUID: targetInfo.uuid,
            cursorLocation: cursor,
            multiDisplayLayout: stripLayout,
            pinnedWindowID: resolvedTarget.pinnedWindowID,
            pinnedWindowTitle: resolvedTarget.pinnedWindowTitle
        )
        lock.withLock {
            self.activeDisplay = targetInfo
            self.activePinnedWindowID = resolvedTarget.pinnedWindowID
            self.activePinnedWindowTitle = resolvedTarget.pinnedWindowTitle
            self.activePinnedBounds = resolvedTarget.isWindowPinned ? resolvedTarget.captureBounds : nil
            self.latestFrame = frame
        }
        return frame
    }

    // MARK: - Filter / configuration builders

    struct ResolvedCaptureTarget {
        let filter: SCContentFilter
        let captureBounds: CGRect
        let pinnedWindowID: CGWindowID?
        let pinnedWindowTitle: String?

        var isWindowPinned: Bool {
            pinnedWindowID != nil
        }
    }

    /// Resolves the live `SCWindow` matching `settings.pinnedWindowID` if it is still open and on-screen.
    /// Excludes Skydive's own HUD windows unless `includeSkydiveUI` is enabled or explicitly excepted.
    static func resolvePinnedWindow(
        content: SCShareableContent,
        settings: ScreenCaptureSettings
    ) -> SCWindow? {
        guard let pinnedID = settings.pinnedWindowID, pinnedID != kCGNullWindowID else {
            return nil
        }
        guard let window = content.windows.first(where: { $0.windowID == pinnedID }),
              window.isOnScreen,
              window.frame.width > 1,
              window.frame.height > 1 else {
            return nil
        }
        if !settings.includeSkydiveUI {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            if window.owningApplication?.processID == ownPID {
                let excepted = exceptedWindows(content: content, settings: settings)
                guard excepted.contains(where: { $0.windowID == pinnedID }) else {
                    return nil
                }
            }
        }
        return window
    }

    /// Selects a desktop-independent window filter when `settings.pinnedWindowID` resolves to a live
    /// on-screen window, or gracefully falls back to the full display filter when unset or closed.
    static func resolveCaptureTarget(
        content: SCShareableContent,
        display: SCDisplay,
        displayInfo: LocalDisplayInfo,
        settings: ScreenCaptureSettings
    ) -> ResolvedCaptureTarget {
        if let pinned = resolvePinnedWindow(content: content, settings: settings) {
            let title = (pinned.title?.isEmpty == false ? pinned.title : nil) ?? settings.pinnedWindowTitle
            return ResolvedCaptureTarget(
                filter: SCContentFilter(desktopIndependentWindow: pinned),
                captureBounds: pinned.frame,
                pinnedWindowID: pinned.windowID,
                pinnedWindowTitle: title
            )
        }
        return ResolvedCaptureTarget(
            filter: makeFilter(content: content, display: display, settings: settings),
            captureBounds: displayInfo.bounds,
            pinnedWindowID: nil,
            pinnedWindowTitle: nil
        )
    }

    /// Lightweight live bounds lookup for a pinned window via `CGWindowListCopyWindowInfo`.
    /// Returns `nil` when the pinned window has closed or moved off-screen.
    static func liveWindowBounds(windowID: CGWindowID) -> CGRect? {
        guard windowID != kCGNullWindowID,
              let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] else {
            return nil
        }
        for entry in infoList {
            guard let num = entry[kCGWindowNumber as String] as? NSNumber,
                  CGWindowID(num.uint32Value) == windowID else { continue }
            if let onScreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !onScreen {
                return nil
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width > 1, rect.height > 1 else {
                return nil
            }
            return rect
        }
        return nil
    }

    /// Skydive's own windows that remain capturable despite the app being excluded.
    static func exceptedWindows(content: SCShareableContent, settings: ScreenCaptureSettings) -> [SCWindow] {
        guard !settings.includeSkydiveUI else { return [] }
        let titles = settings.exceptingWindowTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !titles.isEmpty else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter { window in
            guard window.owningApplication?.processID == ownPID,
                  let title = window.title, !title.isEmpty else { return false }
            return titles.contains { title.caseInsensitiveCompare($0) == .orderedSame }
        }
    }

    static func makeFilter(content: SCShareableContent, display: SCDisplay, settings: ScreenCaptureSettings) -> SCContentFilter {
        guard !settings.includeSkydiveUI else {
            return SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == ownPID }
        let excepted = exceptedWindows(content: content, settings: settings)
        return SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: excepted)
    }

    static func makeStreamConfiguration(for display: LocalDisplayInfo, settings: ScreenCaptureSettings) -> SCStreamConfiguration {
        makeStreamConfiguration(forBounds: display.bounds, settings: settings)
    }

    static func makeStreamConfiguration(forBounds bounds: CGRect, settings: ScreenCaptureSettings) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scaled = scaledDimensions(source: bounds.size, maxDimension: settings.maxDimension)
        config.width = Int(scaled.width)
        config.height = Int(scaled.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, Int32(settings.fps.rounded()))))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = settings.compositeCursor
        config.queueDepth = 3
        if #available(macOS 14.0, *) {
            config.ignoreShadowsSingleWindow = true
            config.scalesToFit = true
        }
        return config
    }

    // MARK: - Live stream reconciliation (peek retargeting + excepted window refresh)

    /// Serially reconciles the running stream's filter with the desired state. When
    /// `retargetDisplay` is true the captured display is re-resolved from peek/preferred;
    /// otherwise only the excepted-window set (e.g. Practice Lab opening later) is refreshed.
    private func reconcileStreamFilter(retargetDisplay: Bool) {
        lock.lock()
        let previous = filterReconcileTask
        let task = Task { [weak self] in
            await previous?.value
            await self?.performFilterReconcile(retargetDisplay: retargetDisplay)
        }
        filterReconcileTask = task
        lock.unlock()
    }

    private func performFilterReconcile(retargetDisplay: Bool) async {
        let snapshot: (SCStream, ScreenCaptureSettings, LocalDisplayInfo)? = lock.withLock {
            guard isRunning, let activeStream = self.stream, let display = self.activeDisplay else { return nil }
            return (activeStream, settings, display)
        }
        guard let snapshot else { return }
        let (stream, cfg, current) = snapshot

        let target: LocalDisplayInfo
        if retargetDisplay {
            let uuid = effectiveDisplayUUID(preferred: cfg.preferredDisplayUUID)
            guard let resolved = DisplaySelection.resolveDisplay(preferredUUID: uuid) else { return }
            target = resolved
        } else {
            target = current
        }

        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let scDisplay = content.displays.first(where: { $0.displayID == target.id }) else {
            return
        }
        let excepted = Set(Self.exceptedWindows(content: content, settings: cfg).map(\.windowID))
        let resolvedTarget = Self.resolveCaptureTarget(
            content: content,
            display: scDisplay,
            displayInfo: target,
            settings: cfg
        )
        let (prevPinnedID, prevPinnedBounds, prevExcepted) = lock.withLock {
            (activePinnedWindowID, activePinnedBounds, exceptedWindowIDs)
        }
        let displayChanged = target.id != current.id
        let exceptionsChanged = excepted != prevExcepted
        let pinnedChanged = resolvedTarget.pinnedWindowID != prevPinnedID
        let pinnedSizeChanged: Bool = {
            guard resolvedTarget.isWindowPinned, let prevBounds = prevPinnedBounds else { return false }
            return abs(prevBounds.width - resolvedTarget.captureBounds.width) > 4
                || abs(prevBounds.height - resolvedTarget.captureBounds.height) > 4
        }()
        if !displayChanged && !exceptionsChanged && !pinnedChanged && !pinnedSizeChanged {
            if resolvedTarget.isWindowPinned {
                lock.withLock {
                    self.activePinnedBounds = resolvedTarget.captureBounds
                    self.activePinnedWindowTitle = resolvedTarget.pinnedWindowTitle
                }
            }
            return
        }

        let needsConfigUpdate = displayChanged || pinnedChanged || pinnedSizeChanged
        if displayChanged || pinnedChanged {
            // Suppress frames while the stream switches so no frame is tagged with the wrong bounds/window.
            lock.withLock { isRetargeting = true }
        }
        do {
            if needsConfigUpdate {
                try await stream.updateConfiguration(Self.makeStreamConfiguration(forBounds: resolvedTarget.captureBounds, settings: cfg))
            }
            try await stream.updateContentFilter(resolvedTarget.filter)
            lock.withLock {
                self.isRetargeting = false
                guard self.stream === stream else { return }
                self.exceptedWindowIDs = excepted
                self.activePinnedWindowID = resolvedTarget.pinnedWindowID
                self.activePinnedWindowTitle = resolvedTarget.pinnedWindowTitle
                self.activePinnedBounds = resolvedTarget.isWindowPinned ? resolvedTarget.captureBounds : nil
                if displayChanged || pinnedChanged {
                    self.activeDisplay = target
                    self.thumbnailCache = [:]
                    self.lastAuxRefreshUptime = 0
                    self.lastEmitUptime = 0
                }
            }
        } catch {
            lock.withLock { isRetargeting = false }
            onError?(error)
        }
    }

    /// Periodically refreshes the display list, other-display thumbnails for the voice-mode
    /// strip, and the excepted-window filter (cheap: at most once every 3 s).
    private func scheduleAuxiliaryRefreshIfNeeded(now: UInt64) {
        let shouldRefresh: Bool = lock.withLock {
            guard isRunning, !auxRefreshInFlight else { return false }
            guard lastAuxRefreshUptime == 0 || now >= lastAuxRefreshUptime + Self.auxRefreshIntervalNs else { return false }
            auxRefreshInFlight = true
            lastAuxRefreshUptime = now
            return true
        }
        guard shouldRefresh else { return }
        Task { [weak self] in
            await self?.refreshAuxiliaryState()
        }
    }

    private func refreshAuxiliaryState() async {
        defer { lock.withLock { auxRefreshInFlight = false } }

        let snapshot: (ScreenCaptureSettings, LocalDisplayInfo)? = lock.withLock {
            guard isRunning, let activeDisplay else { return nil }
            return (settings, activeDisplay)
        }
        guard let snapshot else { return }
        let (cfg, primary) = snapshot

        if !cfg.includeSkydiveUI || cfg.pinnedWindowID != nil {
            reconcileStreamFilter(retargetDisplay: false)
        }

        let displays = DisplaySelection.currentDisplays()
        var thumbs: [CGDirectDisplayID: CGImage] = [:]
        if cfg.includeMultiDisplayStrip, displays.count > 1,
           let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
            for other in displays where other.id != primary.id {
                guard let scOther = content.displays.first(where: { $0.displayID == other.id }) else { continue }
                let thumbCfg = SCStreamConfiguration()
                let thumbSize = Self.scaledDimensions(source: other.bounds.size, maxDimension: 360)
                thumbCfg.width = Int(thumbSize.width)
                thumbCfg.height = Int(thumbSize.height)
                thumbCfg.showsCursor = false
                let otherFilter = Self.makeFilter(content: content, display: scOther, settings: cfg)
                if let img = try? await SCScreenshotManager.captureImage(contentFilter: otherFilter, configuration: thumbCfg) {
                    thumbs[other.id] = img
                }
            }
        }

        lock.withLock {
            guard isRunning, activeDisplay?.id == primary.id else { return }
            cachedDisplays = displays
            thumbnailCache = thumbs
        }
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

    private func makeCGImage(pixelBuffer: CVPixelBuffer) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(ciImage, from: ciImage.extent)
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
        let shouldEmit = running && !isRetargeting && (now >= lastEmitUptime + minDeltaNs || lastEmitUptime == 0)
        if shouldEmit { lastEmitUptime = now }
        let displays = cachedDisplays
        let thumbnails = thumbnailCache
        let hasActivePeek = currentPeekLocked() != nil
        let pinnedID = activePinnedWindowID
        let pinnedTitle = activePinnedWindowTitle
        let pinnedBounds = activePinnedBounds
        lock.unlock()

        guard shouldEmit, let display, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if clearPeekIfPointerMovedDisplay() {
            reconcileStreamFilter(retargetDisplay: true)
            return
        }
        let cursor = CGEvent(source: nil)?.location ?? .zero
        if pinnedID == nil,
           !hasActivePeek,
           cfg.preferredDisplayUUID == nil,
           displays.count > 1,
           let pointerDisplay = displays.first(where: { $0.bounds.contains(cursor) }),
           pointerDisplay.id != display.id {
            reconcileStreamFilter(retargetDisplay: true)
            return
        }
        var effectiveBounds = display.bounds
        if let pinnedID {
            if let liveBounds = Self.liveWindowBounds(windowID: pinnedID) {
                effectiveBounds = liveBounds
                lock.withLock {
                    if self.activePinnedWindowID == pinnedID {
                        self.activePinnedBounds = liveBounds
                    }
                }
            } else {
                // Pinned window closed or left the screen — fall back to full display immediately.
                reconcileStreamFilter(retargetDisplay: true)
                return
            }
        } else if let pinnedBounds {
            effectiveBounds = pinnedBounds
        }
        scheduleAuxiliaryRefreshIfNeeded(now: now)
        guard let cgImage = makeCGImage(pixelBuffer: pixelBuffer) else { return }

        var finalImage = cgImage
        var stripLayout: DisplayStripLayout?

        // Voice-mode multi-display strip, composed from cached thumbnails of the other displays.
        if pinnedID == nil, cfg.includeMultiDisplayStrip, displays.count > 1, displays.contains(where: { $0.id == display.id }) {
            var imagesByID = thumbnails
            imagesByID[display.id] = cgImage
            let pointerDisplayID = displays.first(where: { $0.bounds.contains(cursor) })?.id ?? display.id
            if let composed = MultiDisplayComposer.compose(
                primaryImage: cgImage,
                primaryDisplay: display,
                allDisplays: displays,
                imagesByDisplayID: imagesByID,
                pointerDisplayID: pointerDisplayID
            ) {
                finalImage = composed.image
                stripLayout = composed.layout
            }
        }

        guard let jpeg = encodeJPEG(cgImage: finalImage, quality: cfg.jpegQuality) else { return }
        let frame = CapturedFrame(
            jpegData: jpeg,
            pictureSize: CGSize(width: finalImage.width, height: finalImage.height),
            displayBounds: effectiveBounds,
            displayID: display.id,
            displayUUID: display.uuid,
            cursorLocation: cursor,
            multiDisplayLayout: stripLayout,
            pinnedWindowID: pinnedID,
            pinnedWindowTitle: pinnedTitle
        )

        lock.lock()
        latestFrame = frame
        lock.unlock()

        onFrame?(frame)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let fallbackSettings: ScreenCaptureSettings? = lock.withLock {
            guard self.stream === stream else { return nil }
            let wasPinned = self.activePinnedWindowID != nil
            let wasRunning = self.isRunning
            self.isRunning = false
            self.activePinnedWindowID = nil
            self.activePinnedWindowTitle = nil
            self.activePinnedBounds = nil
            if wasPinned && wasRunning && CGPreflightScreenCaptureAccess() {
                var fallback = self.settings
                fallback.pinnedWindowID = nil
                fallback.pinnedWindowTitle = nil
                return fallback
            }
            return nil
        }

        if let fallbackSettings {
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.start(settings: fallbackSettings)
                } catch {
                    self.onError?(error)
                }
            }
            return
        }
        onError?(error)
    }
}
