import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Full-screen click-through transparent annotation & raster ink overlay mirroring
/// `DesktopControl.DesktopDrawingOverlay`, `NativePlatterGlass`, `RasterInkView`,
/// `InkMotion` animated playback, ink selection copy/cut/paste, and per-annotation
/// hover-revealed `GlassCloseSurface` (`InkClosePanel`).
///
/// Annotations are kept on persistent per-display boards (keyed by display UUID), so
/// switching the active display never wipes drawings already placed on other displays.
@MainActor
public final class DesktopDrawingOverlay {
    public var onAnnotationsChanged: ((Int) -> Void)?
    public var rasterSpeedMultiplier: Double = 4.0
    public var smoothingEnabled: Bool = true

    /// One transparent overlay panel + canvas per physical display.

    private var boards: [String: DisplayBoard] = [:]
    private var activeBoardUUID: String?
    private var closePanel: GlassClosePanel?

    private var hoverGlobalMonitor: Any?
    private var hoverLocalMonitor: Any?
    private var hoveredAnnotation: (boardUUID: String, id: String)?

    public init() {}

    /// Total annotation items across every display board.
    public var annotationCount: Int {
        boards.values.reduce(0) { $0 + $1.canvas.totalItemCount }
    }

    /// UUID of the display board currently receiving new drawings, if any.
    public var activeDisplayUUID: String? {
        activeBoardUUID
    }

    /// Activates (creating on demand) the annotation board for `screen` without
    /// detaching or wiping any other display's board.
    public func attach(to screen: NSScreen? = NSScreen.main, displayUUID: String? = nil) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }

        let displayID = Self.displayID(for: targetScreen)
        let uuid = displayUUID ?? displayID.map(Self.displayUUID(for:)) ?? "screen-\(targetScreen.localizedName)"
        let bounds = displayID.map { CGDisplayBounds($0) } ?? CGDisplayBounds(CGMainDisplayID())

        if let existing = boards[uuid] {
            // Follow display reconfiguration (resolution / arrangement changes).
            if existing.panel.frame != targetScreen.frame {
                existing.panel.setFrame(targetScreen.frame, display: true)
            }
            existing.displayBounds = bounds
            if !existing.panel.isVisible {
                existing.panel.orderFrontRegardless()
            }
            activeBoardUUID = uuid
            return
        }

        let win = NSPanel(
            contentRect: targetScreen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false

        let view = DrawingCanvasView(frame: CGRect(origin: .zero, size: targetScreen.frame.size))
        view.autoresizingMask = [.width, .height]
        win.contentView = view
        win.orderFrontRegardless()

        boards[uuid] = DisplayBoard(displayUUID: uuid, panel: win, canvas: view, displayBounds: bounds)
        activeBoardUUID = uuid
        ensureClosePanel()
    }

    /// Tears down every display board and its annotations.
    public func detach() {
        stopHoverMonitoring()
        closePanel?.orderOut(nil)
        closePanel = nil
        hoveredAnnotation = nil
        for board in boards.values {
            board.canvas.stopAnimations()
            board.panel.orderOut(nil)
        }
        boards.removeAll()
        activeBoardUUID = nil
        onAnnotationsChanged?(annotationCount)
    }

    public func addDrawing(_ drawing: DesktopDrawing) {
        guard let board = activeBoardAttachingIfNeeded() else {
            onAnnotationsChanged?(annotationCount)
            return
        }
        board.canvas.addOrUpdateDrawing(drawing, displayBounds: board.displayBounds)
        syncMonitoringAndNotify()
    }

    public func addInkStroke(_ stroke: InkStrokeCommand, pictureSize: CGSize) {
        guard let board = activeBoardAttachingIfNeeded() else {
            onAnnotationsChanged?(annotationCount)
            return
        }
        board.canvas.addInkStroke(
            stroke,
            pictureSize: pictureSize,
            smoothing: smoothingEnabled,
            speedMultiplier: rasterSpeedMultiplier
        )
        syncMonitoringAndNotify()
    }

    /// Removes the annotation with `id` from whichever display board holds it,
    /// or clears every board when `id` is nil.
    public func clear(id: String? = nil) {
        if let id {
            for board in boards.values where board.canvas.containsItem(id: id) {
                board.canvas.removeItem(id: id)
            }
            if hoveredAnnotation?.id == id {
                hideHoverClose()
            }
        } else {
            for board in boards.values {
                board.canvas.clearAll()
            }
            hideHoverClose()
        }
        syncMonitoringAndNotify()
    }

    private func activeBoardAttachingIfNeeded() -> DisplayBoard? {
        if let uuid = activeBoardUUID, let board = boards[uuid] {
            return board
        }
        attach()
        guard let uuid = activeBoardUUID else { return nil }
        return boards[uuid]
    }

    private func ensureClosePanel() {
        guard closePanel == nil else { return }
        let closer = GlassClosePanel()
        closer.onCloseClicked = { [weak self] in
            guard let self, let target = self.hoveredAnnotation else { return }
            self.boards[target.boardUUID]?.canvas.removeItem(id: target.id)
            self.hideHoverClose()
            self.syncMonitoringAndNotify()
        }
        closePanel = closer
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Matches `DisplaySelection` UUID formatting so callers can pass capture display UUIDs.
    private static func displayUUID(for displayID: CGDirectDisplayID) -> String {
        if let uuidRef = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
           let str = CFUUIDCreateString(nil, uuidRef) as String? {
            return str
        }
        return "display-\(displayID)"
    }

    // MARK: - Per-Annotation Hover Close (`GlassCloseSurface`)

    private func syncMonitoringAndNotify() {
        let count = annotationCount
        if count > 0 {
            startHoverMonitoringIfNeeded()
        } else {
            stopHoverMonitoring()
            hideHoverClose()
        }
        onAnnotationsChanged?(count)
    }

    private func startHoverMonitoringIfNeeded() {
        guard hoverGlobalMonitor == nil else { return }
        hoverGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor in
                self?.evaluateHoverAtCurrentPointer()
            }
        }
        hoverLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.evaluateHoverAtCurrentPointer()
            return event
        }
    }

    private func stopHoverMonitoring() {
        if let m = hoverGlobalMonitor {
            NSEvent.removeMonitor(m)
            hoverGlobalMonitor = nil
        }
        if let m = hoverLocalMonitor {
            NSEvent.removeMonitor(m)
            hoverLocalMonitor = nil
        }
    }

    private func evaluateHoverAtCurrentPointer() {
        guard let closer = closePanel else {
            hideHoverClose()
            return
        }

        let mouseScreen = NSEvent.mouseLocation
        // Keep close button visible while pointer is over the close button itself
        if closer.isVisible, closer.frame.insetBy(dx: -8, dy: -8).contains(mouseScreen) {
            return
        }

        // Track whichever display board currently contains the pointer.
        guard let board = boards.values.first(where: { $0.panel.frame.contains(mouseScreen) }),
              board.canvas.totalItemCount > 0 else {
            hideHoverClose()
            return
        }
        let frame = board.panel.frame

        // Convert AppKit bottom-left screen coordinate into flipped canvas top-left coordinate
        let localPt = CGPoint(x: mouseScreen.x - frame.minX, y: frame.maxY - mouseScreen.y)

        if let hit = board.canvas.hitTestAnnotation(at: localPt) {
            hoveredAnnotation = (board.displayUUID, hit.id)
            // Place 26x26 glass close button near top-right of the annotation bounds
            let btnSize: CGFloat = 26
            let screenX = min(frame.maxX - btnSize - 6, max(frame.minX + 6, frame.minX + hit.bounds.maxX - btnSize * 0.45))
            let screenY = min(frame.maxY - btnSize - 6, max(frame.minY + 6, frame.maxY - hit.bounds.minY - btnSize * 0.55))
            closer.setFrame(CGRect(x: screenX, y: screenY, width: btnSize, height: btnSize), display: true)
            if !closer.isVisible {
                closer.orderFrontRegardless()
            }
        } else {
            hideHoverClose()
        }
    }

    private func hideHoverClose() {
        hoveredAnnotation = nil
        closePanel?.orderOut(nil)
    }
}

// MARK: - Clickable Floating Glass Close Button (`GlassCloseSurface` / `InkClosePanel`)

