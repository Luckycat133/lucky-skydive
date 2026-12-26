import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import SkydiveSupport

extension ScreenCaptureEngine {
    struct ResolvedCaptureTarget {
        let filter: SCContentFilter
        let captureBounds: CGRect
        let pinnedWindowID: CGWindowID?
        let pinnedWindowTitle: String?

        var isWindowPinned: Bool {
            pinnedWindowID != nil
        }
    }

    // MARK: - Shareable-content snapshot & filter builders

    /// Captures a shareable-content snapshot for stream setup, reconciliation, or fallback screenshots.
    static func fetchShareableContentSnapshot() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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

    // MARK: - Fallback screenshot & auxiliary refresh

    /// Captures a single fresh screenshot immediately (used both standalone and as a fresh picture after actions).
    public func captureSingleFrame(settings: ScreenCaptureSettings) async throws -> CapturedFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw SkydiveError.permissionDenied("Allow Screen Recording in System Settings → Privacy & Security.")
        }

        let content = try await Self.fetchShareableContentSnapshot()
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
            let thumbnails = await captureSecondaryThumbnails(
                content: content,
                primaryDisplayID: targetInfo.id,
                displays: allDisplays,
                settings: settings
            )
            var imagesByID: [CGDirectDisplayID: CGImage] = [targetInfo.id: cgImage]
            for (displayID, thumbImage) in thumbnails {
                imagesByID[displayID] = thumbImage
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

    private func captureSecondaryThumbnails(
        content: SCShareableContent,
        primaryDisplayID: CGDirectDisplayID,
        displays: [LocalDisplayInfo],
        settings: ScreenCaptureSettings
    ) async -> [CGDirectDisplayID: CGImage] {
        var thumbs: [CGDirectDisplayID: CGImage] = [:]
        for other in displays where other.id != primaryDisplayID {
            guard let scOther = content.displays.first(where: { $0.displayID == other.id }) else { continue }
            let thumbCfg = SCStreamConfiguration()
            let thumbSize = Self.scaledDimensions(source: other.bounds.size, maxDimension: 360)
            thumbCfg.width = Int(thumbSize.width)
            thumbCfg.height = Int(thumbSize.height)
            thumbCfg.showsCursor = false
            let otherFilter = Self.makeFilter(content: content, display: scOther, settings: settings)
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: otherFilter, configuration: thumbCfg) {
                thumbs[other.id] = img
            }
        }
        return thumbs
    }

    /// Periodically refreshes the display list, other-display thumbnails for the voice-mode
    /// strip, and the excepted-window filter (cheap: at most once every 3 s).
    func scheduleAuxiliaryRefreshIfNeeded(now: UInt64) {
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
           let content = try? await Self.fetchShareableContentSnapshot() {
            thumbs = await captureSecondaryThumbnails(
                content: content,
                primaryDisplayID: primary.id,
                displays: displays,
                settings: cfg
            )
        }

        lock.withLock {
            guard isRunning, activeDisplay?.id == primary.id else { return }
            cachedDisplays = displays
            thumbnailCache = thumbs
        }
    }
}
