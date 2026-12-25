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
    private final class DisplayBoard {
        let displayUUID: String
        let panel: NSPanel
        let canvas: DrawingCanvasView
        var displayBounds: CGRect

        init(displayUUID: String, panel: NSPanel, canvas: DrawingCanvasView, displayBounds: CGRect) {
            self.displayUUID = displayUUID
            self.panel = panel
            self.canvas = canvas
            self.displayBounds = displayBounds
        }
    }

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

private final class GlassClosePanel: NSPanel {
    var onCloseClicked: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 26, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = false
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false

        let container = NSView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
        container.wantsLayer = true

        let bgView: NSView
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: container.bounds)
            glass.cornerRadius = 13
            glass.tintColor = NSColor(white: 0.12, alpha: 0.35)
            bgView = glass
        } else {
            let effect = NSVisualEffectView(frame: container.bounds)
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 13
            effect.layer?.masksToBounds = true
            effect.layer?.borderWidth = 0.8
            effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
            bgView = effect
        }
        #else
        let effect = NSVisualEffectView(frame: container.bounds)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 13
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.8
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        bgView = effect
        #endif
        bgView.autoresizingMask = [.width, .height]
        container.addSubview(bgView)

        let button = NSButton(frame: container.bounds)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.title = ""
        let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss annotation")?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .bold))
        button.image = img
        button.contentTintColor = .white
        button.target = self
        button.action = #selector(handleClick)
        container.addSubview(button)

        self.contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @objc private func handleClick() {
        onCloseClicked?()
    }
}

// MARK: - Canvas Renderer with Animated `InkMotion`, Selection Copy/Cut/Paste, & Hit-Testing

private final class DrawingCanvasView: NSView {
    struct AnimatedInkEntry {
        let id: String
        var stroke: InkStrokeCommand
        var mappedPoints: [CGPoint]
        var progress: CGFloat      // 0...1 animated playback progress
        var durationSeconds: Double
        var startedAt: CFTimeInterval
        var smoothed: Bool
    }

    private struct PlatterEntry {
        let container: NSView
        let label: NSTextField
    }

    private var drawings: [DesktopDrawing] = []
    private var inkStrokes: [AnimatedInkEntry] = []
    private var inkClipboard: [AnimatedInkEntry] = []
    private var platterViews: [String: PlatterEntry] = [:]
    private var animationTimer: Timer?

    override var isFlipped: Bool { true }

    var totalItemCount: Int {
        drawings.count + inkStrokes.count
    }

    deinit {
        MainActor.assumeIsolated {
            animationTimer?.invalidate()
            animationTimer = nil
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopAnimations()
        }
    }

    func stopAnimations() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    func addOrUpdateDrawing(_ drawing: DesktopDrawing, displayBounds: CGRect) {
        if let idx = drawings.firstIndex(where: { $0.id == drawing.id }) {
            drawings[idx] = drawing
        } else {
            drawings.append(drawing)
        }
        rebuildPlatters()
        needsDisplay = true
    }

    func containsItem(id: String) -> Bool {
        drawings.contains { $0.id == id } || inkStrokes.contains { $0.id == id }
    }

    func removeItem(id: String) {
        drawings.removeAll { $0.id == id }
        inkStrokes.removeAll { $0.id == id }
        platterViews[id]?.container.removeFromSuperview()
        platterViews.removeValue(forKey: id)
        needsDisplay = true
    }

    func addInkStroke(
        _ stroke: InkStrokeCommand,
        pictureSize: CGSize,
        smoothing: Bool,
        speedMultiplier: Double
    ) {
        let mapped = stroke.points.map { mapPoint($0, pictureSize: pictureSize) }

        if stroke.tool == .eraser {
            let eraserRadius = CGFloat(stroke.size ?? 24)
            inkStrokes.removeAll { entry in
                entry.mappedPoints.contains { pt in
                    mapped.contains { hypot($0.x - pt.x, $0.y - pt.y) <= eraserRadius }
                }
            }
            needsDisplay = true
            return
        }

        if stroke.tool == .selection {
            handleSelectionCommand(stroke, mapped: mapped, pictureSize: pictureSize)
            needsDisplay = true
            return
        }

        let pathLen = Self.polylineLength(mapped)
        let effectiveSpeed = max(0.5, (stroke.speed ?? 1.0) * speedMultiplier)
        // Natural pen playback speed ~420 pt/s * multiplier, clamped to [0.16s, 1.6s]
        let duration = stroke.instant || mapped.count <= 1
            ? 0.0
            : min(1.6, max(0.16, Double(pathLen) / (420.0 * effectiveSpeed)))

        let entry = AnimatedInkEntry(
            id: stroke.id,
            stroke: stroke,
            mappedPoints: mapped,
            progress: duration <= 0 ? 1.0 : 0.0,
            durationSeconds: duration,
            startedAt: CACurrentMediaTime(),
            smoothed: smoothing
        )
        inkStrokes.append(entry)
        if duration > 0 {
            ensureAnimationTimer()
        }
        needsDisplay = true
    }

    private func handleSelectionCommand(_ stroke: InkStrokeCommand, mapped: [CGPoint], pictureSize: CGSize) {
        let op = stroke.selectionOperation ?? .copy
        switch op {
        case .copy, .cut:
            guard let selRect = Self.boundingRect(of: mapped, padding: 8) else { return }
            let matched = inkStrokes.filter { entry in
                entry.mappedPoints.contains { selRect.contains($0) }
            }
            inkClipboard = matched
            if op == .cut {
                let ids = Set(matched.map(\.id))
                inkStrokes.removeAll { ids.contains($0.id) }
            }

        case .paste:
            guard !inkClipboard.isEmpty else { return }
            let targetAnchor: CGPoint
            if let off = stroke.pasteOffset {
                targetAnchor = mapPoint(off, pictureSize: pictureSize)
            } else if let first = mapped.first {
                targetAnchor = first
            } else {
                targetAnchor = CGPoint(x: 32, y: 32)
            }

            let allPts = inkClipboard.flatMap(\.mappedPoints)
            let sourceOrigin = Self.boundingRect(of: allPts, padding: 0)?.origin ?? .zero
            let dx = targetAnchor.x - sourceOrigin.x
            let dy = targetAnchor.y - sourceOrigin.y

            for var item in inkClipboard {
                let newID = UUID().uuidString
                item.stroke.id = newID
                let shifted = item.mappedPoints.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                inkStrokes.append(AnimatedInkEntry(
                    id: newID,
                    stroke: item.stroke,
                    mappedPoints: shifted,
                    progress: 1.0,
                    durationSeconds: 0,
                    startedAt: CACurrentMediaTime(),
                    smoothed: item.smoothed
                ))
            }
        }
    }

    private func ensureAnimationTimer() {
        guard animationTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stepInkAnimations()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stepInkAnimations() {
        let now = CACurrentMediaTime()
        var anyActive = false
        for i in inkStrokes.indices {
            guard inkStrokes[i].progress < 1.0, inkStrokes[i].durationSeconds > 0 else { continue }
            let elapsed = now - inkStrokes[i].startedAt
            let rawT = min(1.0, max(0.0, elapsed / inkStrokes[i].durationSeconds))
            // Smooth ease-out cubic for natural pen deceleration
            let eased = 1.0 - pow(1.0 - rawT, 2.4)
            inkStrokes[i].progress = CGFloat(eased)
            if rawT < 1.0 { anyActive = true }
        }
        needsDisplay = true
        if !anyActive {
            stopAnimations()
        }
    }

    func clearAll() {
        stopAnimations()
        drawings.removeAll()
        inkStrokes.removeAll()
        for entry in platterViews.values {
            entry.container.removeFromSuperview()
        }
        platterViews.removeAll()
        needsDisplay = true
    }

    func hitTestAnnotation(at pt: CGPoint) -> (id: String, bounds: CGRect)? {
        // Check topmost ink strokes first, then drawings
        for entry in inkStrokes.reversed() {
            if let rect = Self.boundingRect(of: entry.mappedPoints, padding: 14), rect.contains(pt) {
                return (entry.id, rect)
            }
        }
        for drawing in drawings.reversed() {
            if let rect = boundingRect(for: drawing), rect.insetBy(dx: -10, dy: -10).contains(pt) {
                return (drawing.id, rect)
            }
        }
        return nil
    }

    private func boundingRect(for drawing: DesktopDrawing) -> CGRect? {
        let mapped = drawing.points.map { mapPoint($0, pictureSize: drawing.pictureSize) }
        switch drawing.kind {
        case .circle, .arc:
            guard let center = mapped.first else { return nil }
            let scaleX = (drawing.pictureSize?.width ?? bounds.width) > 0
                ? bounds.width / (drawing.pictureSize?.width ?? bounds.width) : 1.0
            let r = CGFloat(drawing.radius ?? 28.0) * scaleX
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        case .label:
            guard let origin = mapped.first, let text = drawing.text else { return nil }
            let style = drawing.textStyle ?? .headline
            let fontSize = CGFloat(drawing.fontSize ?? Double(style.fontSize))
            let sz = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
            return CGRect(x: origin.x, y: origin.y, width: sz.width + 28, height: sz.height + 14)
        case .platter:
            return platterRect(for: drawing)
        default:
            return Self.boundingRect(of: mapped, padding: 6)
        }
    }

    private static func boundingRect(of points: [CGPoint], padding: CGFloat) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(
            x: minX - padding,
            y: minY - padding,
            width: max(20, maxX - minX + padding * 2),
            height: max(20, maxY - minY + padding * 2)
        )
    }

    private static func polylineLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total
    }

    private func partialPoints(_ points: [CGPoint], progress: CGFloat) -> [CGPoint] {
        guard progress < 0.999, points.count >= 2 else { return points }
        let total = Self.polylineLength(points)
        guard total > 0 else { return points }
        let target = total * max(0, min(1, progress))
        var out: [CGPoint] = [points[0]]
        var accum: CGFloat = 0
        for i in 1..<points.count {
            let seg = hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            if accum + seg >= target {
                let frac = seg > 0 ? (target - accum) / seg : 0
                let interp = CGPoint(
                    x: points[i - 1].x + (points[i].x - points[i - 1].x) * frac,
                    y: points[i - 1].y + (points[i].y - points[i - 1].y) * frac
                )
                out.append(interp)
                break
            } else {
                out.append(points[i])
                accum += seg
            }
        }
        return out
    }

    private func mapPoint(_ pt: CGPoint, pictureSize: CGSize?) -> CGPoint {
        guard let pic = pictureSize, pic.width > 0, pic.height > 0 else {
            return pt
        }
        let sx = bounds.width / pic.width
        let sy = bounds.height / pic.height
        return CGPoint(x: pt.x * sx, y: pt.y * sy)
    }

    private func platterFont(for drawing: DesktopDrawing) -> NSFont {
        let style = drawing.textStyle ?? .body
        let defaultSize: Double = drawing.textStyle == nil ? 13.5 : Double(style.fontSize)
        let fontSize = CGFloat(drawing.fontSize ?? defaultSize)
        let weight: NSFont.Weight = drawing.emphasized ? .semibold : (drawing.textStyle == nil ? .medium : style.fontWeight)
        return NSFont.systemFont(ofSize: fontSize, weight: weight)
    }

    private func platterRect(for drawing: DesktopDrawing) -> CGRect? {
        guard let first = drawing.points.first else { return nil }
        let p1 = mapPoint(first, pictureSize: drawing.pictureSize)
        if drawing.points.count >= 2 {
            let p2 = mapPoint(drawing.points[1], pictureSize: drawing.pictureSize)
            return CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: max(24, abs(p2.x - p1.x)),
                height: max(24, abs(p2.y - p1.y))
            )
        }
        // Single-point platter: auto-size around the anchor point to fit its text cleanly.
        let text = drawing.text ?? ""
        let font = platterFont(for: drawing)
        let maxTextWidth: CGFloat = 320
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxTextWidth, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let width = max(140, min(maxTextWidth + 32, ceil(measured.width) + 34))
        let height = max(46, ceil(measured.height) + 26)
        return CGRect(x: p1.x, y: p1.y, width: width, height: height)
    }

    private func rebuildPlatters() {
        let activePlatterIDs = Set(drawings.filter { $0.kind == .platter }.map(\.id))
        for (id, entry) in platterViews where !activePlatterIDs.contains(id) {
            entry.container.removeFromSuperview()
            platterViews.removeValue(forKey: id)
        }

        for drawing in drawings where drawing.kind == .platter {
            guard let rect = platterRect(for: drawing) else { continue }
            let radius = CGFloat(drawing.radius ?? 20)
            let tint = SkydiveColorParser.parse(
                drawing.fillColor ?? drawing.color,
                fallback: NSColor(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.22)
            )
            let font = platterFont(for: drawing)

            let entry: PlatterEntry
            if let existing = platterViews[drawing.id] {
                entry = existing
            } else {
                entry = makeNativePlatterEntry(frame: rect, cornerRadius: radius, tint: tint)
                entry.container.alphaValue = 0
                addSubview(entry.container)
                platterViews[drawing.id] = entry
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.24
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    entry.container.animator().alphaValue = 1
                }
            }
            entry.container.frame = rect
            entry.label.stringValue = drawing.text ?? ""
            entry.label.font = font
            entry.label.textColor = NSColor.labelColor
            entry.label.isHidden = (drawing.text ?? "").isEmpty

            #if compiler(>=6.2)
            if #available(macOS 26.0, *), let nativeGlass = entry.container as? NSGlassEffectView {
                nativeGlass.cornerRadius = radius
                nativeGlass.tintColor = tint.withAlphaComponent(0.20)
            } else {
                entry.container.layer?.cornerRadius = radius
                entry.container.layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
                entry.container.layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
            }
            #else
            entry.container.layer?.cornerRadius = radius
            entry.container.layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
            entry.container.layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
            #endif
        }
    }

    private func makeNativePlatterEntry(frame: CGRect, cornerRadius: CGFloat, tint: NSColor) -> PlatterEntry {
        let label = NSTextField(wrappingLabelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isEditable = false
        label.isSelectable = false
        label.isBezeled = false
        label.drawsBackground = false
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.textColor = NSColor.labelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint.withAlphaComponent(0.20)
            // Host text inside `contentView` so macOS 26 Liquid Glass renders glyphs
            // razor-sharp above the refractive surface instead of frosting them behind it.
            let contentHost = NSView(frame: CGRect(origin: .zero, size: frame.size))
            contentHost.autoresizingMask = [.width, .height]
            contentHost.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(lessThanOrEqualTo: contentHost.trailingAnchor, constant: -16),
                label.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 12),
                label.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor, constant: -12),
            ])
            glass.contentView = contentHost
            return PlatterEntry(container: glass, label: label)
        }
        #endif
        let effect = NSVisualEffectView(frame: frame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.30).cgColor
        effect.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: effect.topAnchor, constant: 12),
            label.bottomAnchor.constraint(lessThanOrEqualTo: effect.bottomAnchor, constant: -12),
        ])
        return PlatterEntry(container: effect, label: label)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        for drawing in drawings {
            drawPrimitive(drawing, in: ctx)
        }
        for entry in inkStrokes {
            let pts = partialPoints(entry.mappedPoints, progress: entry.progress)
            drawInk(entry.stroke, points: pts, smoothed: entry.smoothed, showAnimatedNib: entry.progress < 0.999, in: ctx)
        }
    }

    private func drawPrimitive(_ drawing: DesktopDrawing, in ctx: CGContext) {
        let strokeColor = SkydiveColorParser.parse(drawing.strokeColor ?? drawing.color)
        let fillColor = drawing.fillColor.map { SkydiveColorParser.parse($0) }
        let lineWidth = CGFloat(drawing.width ?? 3.0)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch drawing.kind {
        case .box, .rect, .fill:
            guard drawing.points.count >= 2 else { return }
            let p1 = mapPoint(drawing.points[0], pictureSize: drawing.pictureSize)
            let p2 = mapPoint(drawing.points[1], pictureSize: drawing.pictureSize)
            let rect = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            let radius = CGFloat(drawing.radius ?? 12.0)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            if drawing.kind == .fill || fillColor != nil {
                let fc = fillColor ?? strokeColor.withAlphaComponent(0.20)
                ctx.setFillColor(fc.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }
            if drawing.kind != .fill || drawing.strokeColor != nil {
                ctx.setShadow(offset: .zero, blur: 10, color: strokeColor.withAlphaComponent(0.55).cgColor)
                ctx.setStrokeColor(strokeColor.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.addPath(path)
                ctx.strokePath()
            }

        case .circle:
            guard let first = drawing.points.first else { return }
            let center = mapPoint(first, pictureSize: drawing.pictureSize)
            let scaleX = (drawing.pictureSize?.width ?? bounds.width) > 0
                ? bounds.width / (drawing.pictureSize?.width ?? bounds.width) : 1.0
            let r = CGFloat(drawing.radius ?? 28.0) * scaleX
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            if let fc = fillColor {
                ctx.setFillColor(fc.cgColor)
                ctx.fillEllipse(in: rect)
            }
            ctx.setShadow(offset: .zero, blur: 12, color: strokeColor.withAlphaComponent(0.55).cgColor)
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect)

        case .arc:
            guard let first = drawing.points.first else { return }
            let center = mapPoint(first, pictureSize: drawing.pictureSize)
            let scaleX = (drawing.pictureSize?.width ?? bounds.width) > 0
                ? bounds.width / (drawing.pictureSize?.width ?? bounds.width) : 1.0
            let r = CGFloat(drawing.radius ?? 32.0) * scaleX
            let start = CGFloat((drawing.startAngle ?? 0) * .pi / 180.0)
            let end = start + CGFloat((drawing.sweep ?? 180) * .pi / 180.0)
            ctx.setShadow(offset: .zero, blur: 10, color: strokeColor.withAlphaComponent(0.5).cgColor)
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()

        case .line, .polyline:
            guard drawing.points.count >= 2 else { return }
            let mapped = drawing.points.map { mapPoint($0, pictureSize: drawing.pictureSize) }
            ctx.setShadow(offset: .zero, blur: 8, color: strokeColor.withAlphaComponent(0.5).cgColor)
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: mapped[0])
            for pt in mapped.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.strokePath()

        case .label:
            guard let first = drawing.points.first, let text = drawing.text, !text.isEmpty else { return }
            let origin = mapPoint(first, pictureSize: drawing.pictureSize)
            let style = drawing.textStyle ?? .headline
            let fontSize = CGFloat(drawing.fontSize ?? Double(style.fontSize))
            let weight: NSFont.Weight = drawing.emphasized ? .bold : style.fontWeight
            let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
            let fgColor = SkydiveColorParser.parse(drawing.color, fallback: .white)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: fgColor
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let textSize = attrStr.size()
            let padding = CGSize(width: 14, height: 7)
            let pillRect = CGRect(
                x: origin.x,
                y: origin.y,
                width: textSize.width + padding.width * 2,
                height: textSize.height + padding.height * 2
            )
            let radius = pillRect.height * 0.5
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 14, color: NSColor.black.withAlphaComponent(0.32).cgColor)
            let bgColor = fillColor ?? NSColor(red: 0.08, green: 0.11, blue: 0.22, alpha: 0.82)
            ctx.setFillColor(bgColor.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()

            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(pillPath)
            ctx.strokePath()

            attrStr.draw(at: CGPoint(x: pillRect.minX + padding.width, y: pillRect.minY + padding.height))

        case .platter:
            // Platter glass and foreground text are rendered natively inside
            // `rebuildPlatters()` (`NSGlassEffectView.contentView`) so the text
            // never gets frosted behind the refractive glass layer.
            break
        }
    }

    private func drawInk(
        _ stroke: InkStrokeCommand,
        points: [CGPoint],
        smoothed: Bool,
        showAnimatedNib: Bool,
        in ctx: CGContext
    ) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let color = SkydiveColorParser.parse(stroke.color, fallback: NSColor(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.94))
        let width = CGFloat(stroke.size ?? 5.0)

        if stroke.tool == .text1, let text = stroke.text, !text.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(13, width * 2.5), weight: .semibold),
                .foregroundColor: color
            ]
            NSAttributedString(string: text, attributes: attrs).draw(at: points[0])
            return
        }

        ctx.setShadow(offset: .zero, blur: 5, color: color.withAlphaComponent(0.32).cgColor)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if points.count == 1 {
            let p = points[0]
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - width / 2, y: p.y - width / 2, width: width, height: width))
            return
        }

        ctx.beginPath()
        ctx.move(to: points[0])
        if !smoothed || points.count == 2 {
            for pt in points.dropFirst() {
                ctx.addLine(to: pt)
            }
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(x: (points[i].x + points[i + 1].x) * 0.5, y: (points[i].y + points[i + 1].y) * 0.5)
                ctx.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                ctx.addLine(to: last)
            }
        }
        ctx.strokePath()

        // Glowing InkCursor nib moving along the stroke tip during animated InkMotion playback
        if showAnimatedNib, let tip = points.last {
            let nibRadius = max(5.5, width * 1.15)
            ctx.setShadow(offset: .zero, blur: 10, color: color.cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: tip.x - nibRadius, y: tip.y - nibRadius, width: nibRadius * 2, height: nibRadius * 2))
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2.2)
            ctx.strokeEllipse(in: CGRect(x: tip.x - nibRadius, y: tip.y - nibRadius, width: nibRadius * 2, height: nibRadius * 2))
        }
    }
}
