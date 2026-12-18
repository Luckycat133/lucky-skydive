import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Full-screen click-through transparent annotation & raster ink overlay mirroring
/// `DesktopControl.DesktopDrawingOverlay` and `DesktopControl.RasterInkView`.
@MainActor
public final class DesktopDrawingOverlay {
    public var onAnnotationsChanged: ((Int) -> Void)?
    public var rasterSpeedMultiplier: Double = 4.0
    public var smoothingEnabled: Bool = true

    private var panel: NSPanel?
    private var canvasView: DrawingCanvasView?
    private var activeScreen: NSScreen?
    private var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())

    public init() {}

    public var annotationCount: Int {
        canvasView?.totalItemCount ?? 0
    }

    public func attach(to screen: NSScreen? = NSScreen.main) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }

        if panel != nil, activeScreen == targetScreen {
            return
        }

        detach()
        activeScreen = targetScreen
        if let num = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayBounds = CGDisplayBounds(num.uint32Value)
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

        self.panel = win
        self.canvasView = view
    }

    public func detach() {
        panel?.orderOut(nil)
        panel = nil
        canvasView = nil
        activeScreen = nil
    }

    public func addDrawing(_ drawing: DesktopDrawing) {
        if panel == nil { attach() }
        guard let view = canvasView else { return }
        view.addOrUpdateDrawing(drawing, displayBounds: displayBounds)
        onAnnotationsChanged?(view.totalItemCount)
    }

    public func addInkStroke(_ stroke: InkStrokeCommand, pictureSize: CGSize) {
        if panel == nil { attach() }
        guard let view = canvasView else { return }
        view.addInkStroke(stroke, pictureSize: pictureSize, smoothing: smoothingEnabled)
        onAnnotationsChanged?(view.totalItemCount)
    }

    public func clear(id: String? = nil) {
        guard let view = canvasView else { return }
        if let id {
            view.removeDrawing(id: id)
        } else {
            view.clearAll()
        }
        onAnnotationsChanged?(view.totalItemCount)
    }
}

private final class DrawingCanvasView: NSView {
    private var drawings: [DesktopDrawing] = []
    private var inkStrokes: [(stroke: InkStrokeCommand, mappedPoints: [CGPoint])] = []
    private var platterViews: [String: NSVisualEffectView] = [:]

    override var isFlipped: Bool { true }

    var totalItemCount: Int {
        drawings.count + inkStrokes.count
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

    func removeDrawing(id: String) {
        drawings.removeAll { $0.id == id }
        platterViews[id]?.removeFromSuperview()
        platterViews.removeValue(forKey: id)
        needsDisplay = true
    }

    func addInkStroke(_ stroke: InkStrokeCommand, pictureSize: CGSize, smoothing: Bool) {
        let mapped = stroke.points.map { mapPoint($0, pictureSize: pictureSize) }
        if stroke.tool == .eraser {
            // Erase strokes that intersect the eraser radius
            let eraserRadius = CGFloat(stroke.size ?? 24)
            inkStrokes.removeAll { entry in
                entry.mappedPoints.contains { pt in
                    mapped.contains { hypot($0.x - pt.x, $0.y - pt.y) <= eraserRadius }
                }
            }
        } else {
            inkStrokes.append((stroke, mapped))
        }
        needsDisplay = true
    }

    func clearAll() {
        drawings.removeAll()
        inkStrokes.removeAll()
        for view in platterViews.values {
            view.removeFromSuperview()
        }
        platterViews.removeAll()
        needsDisplay = true
    }

    private func mapPoint(_ pt: CGPoint, pictureSize: CGSize?) -> CGPoint {
        guard let pic = pictureSize, pic.width > 0, pic.height > 0 else {
            return pt
        }
        let sx = bounds.width / pic.width
        let sy = bounds.height / pic.height
        return CGPoint(x: pt.x * sx, y: pt.y * sy)
    }

    private func rebuildPlatters() {
        let activePlatterIDs = Set(drawings.filter { $0.kind == .platter }.map(\.id))
        for (id, view) in platterViews where !activePlatterIDs.contains(id) {
            view.removeFromSuperview()
            platterViews.removeValue(forKey: id)
        }

        for drawing in drawings where drawing.kind == .platter && drawing.points.count >= 2 {
            let p1 = mapPoint(drawing.points[0], pictureSize: drawing.pictureSize)
            let p2 = mapPoint(drawing.points[1], pictureSize: drawing.pictureSize)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: max(20, abs(p2.x - p1.x)),
                height: max(20, abs(p2.y - p1.y))
            )
            let radius = CGFloat(drawing.radius ?? 16)
            let effectView: NSVisualEffectView
            if let existing = platterViews[drawing.id] {
                effectView = existing
            } else {
                effectView = NSVisualEffectView(frame: rect)
                effectView.material = .hudWindow
                effectView.blendingMode = .behindWindow
                effectView.state = .active
                effectView.wantsLayer = true
                addSubview(effectView)
                platterViews[drawing.id] = effectView
            }
            effectView.frame = rect
            effectView.layer?.cornerRadius = radius
            effectView.layer?.masksToBounds = true
            let tint = SkydiveColorParser.parse(drawing.fillColor ?? drawing.color, fallback: NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 0.16))
            effectView.layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
            effectView.layer?.borderWidth = 1.25
            effectView.layer?.borderColor = tint.withAlphaComponent(0.55).cgColor
        }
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
            drawInk(entry.stroke, points: entry.mappedPoints, in: ctx)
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
            let radius = CGFloat(drawing.radius ?? 8.0)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            if drawing.kind == .fill || fillColor != nil {
                let fc = fillColor ?? strokeColor.withAlphaComponent(0.22)
                ctx.setFillColor(fc.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }
            if drawing.kind != .fill || drawing.strokeColor != nil {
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
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect)

        case .arc:
            guard let first = drawing.points.first else { return }
            let center = mapPoint(first, pictureSize: drawing.pictureSize)
            let r = CGFloat(drawing.radius ?? 32.0)
            let start = CGFloat((drawing.startAngle ?? 0) * .pi / 180.0)
            let end = start + CGFloat((drawing.sweep ?? 180) * .pi / 180.0)
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()

        case .line, .polyline:
            guard drawing.points.count >= 2 else { return }
            let mapped = drawing.points.map { mapPoint($0, pictureSize: drawing.pictureSize) }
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
            let padding = CGSize(width: 12, height: 6)
            let pillRect = CGRect(
                x: origin.x,
                y: origin.y,
                width: textSize.width + padding.width * 2,
                height: textSize.height + padding.height * 2
            )
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
            let bgColor = fillColor ?? NSColor.black.withAlphaComponent(0.76)
            ctx.setFillColor(bgColor.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(pillPath)
            ctx.strokePath()

            attrStr.draw(at: CGPoint(x: pillRect.minX + padding.width, y: pillRect.minY + padding.height))

        case .platter:
            // Rendered via frosted NSVisualEffectView subview above; optionally draw text inside if present.
            if let text = drawing.text, !text.isEmpty, drawing.points.count >= 2 {
                let p1 = mapPoint(drawing.points[0], pictureSize: drawing.pictureSize)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor
                ]
                NSAttributedString(string: text, attributes: attrs).draw(at: CGPoint(x: p1.x + 14, y: p1.y + 12))
            }
        }
    }

    private func drawInk(_ stroke: InkStrokeCommand, points: [CGPoint], in ctx: CGContext) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let color = SkydiveColorParser.parse(stroke.color, fallback: NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 0.92))
        let width = CGFloat(stroke.size ?? 5.0)

        if stroke.tool == .text1, let text = stroke.text, !text.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(13, width * 2.5), weight: .semibold),
                .foregroundColor: color
            ]
            NSAttributedString(string: text, attributes: attrs).draw(at: points[0])
            return
        }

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
        if points.count == 2 {
            ctx.addLine(to: points[1])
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
    }
}
