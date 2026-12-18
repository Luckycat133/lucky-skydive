import AppKit
import CoreGraphics
import Foundation
import SkydiveSupport

/// Animated AI agent cursor overlay & click ripple effects mirroring
/// `Skydive.SkydiveCursorView` and `Skydive.SkydiveCursorMotion`.
@MainActor
public final class SkydiveCursorOverlay {
    public var treatment: CursorTreatment = .skydive {
        didSet { cursorView?.treatment = treatment }
    }

    private var panel: NSPanel?
    private var cursorView: AgentCursorCanvasView?
    private var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())

    public init() {}

    public func show(on screen: NSScreen? = NSScreen.main) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }

        if let num = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayBounds = CGDisplayBounds(num.uint32Value)
        }

        if panel == nil {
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
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.isReleasedWhenClosed = false

            let view = AgentCursorCanvasView(frame: CGRect(origin: .zero, size: targetScreen.frame.size))
            view.treatment = treatment
            view.autoresizingMask = [.width, .height]
            win.contentView = view
            self.panel = win
            self.cursorView = view
        }
        panel?.orderFrontRegardless()
        cursorView?.setActive(true)
    }

    public func hide() {
        cursorView?.setActive(false)
        panel?.orderOut(nil)
    }

    public func updatePosition(_ globalPoint: CGPoint) {
        guard treatment != .system else { return }
        if panel == nil { show() }
        let local = CGPoint(x: globalPoint.x - displayBounds.minX, y: globalPoint.y - displayBounds.minY)
        cursorView?.updatePosition(local)
    }

    public func triggerClickRipple(at globalPoint: CGPoint, button: MouseButtonKind) {
        guard treatment != .system else { return }
        if panel == nil { show() }
        let local = CGPoint(x: globalPoint.x - displayBounds.minX, y: globalPoint.y - displayBounds.minY)
        cursorView?.triggerRipple(at: local, isSecondary: button == .right)
    }
}

private final class AgentCursorCanvasView: NSView {
    struct Ripple {
        let point: CGPoint
        let startedAt: CFTimeInterval
        let isSecondary: Bool
    }

    var treatment: CursorTreatment = .skydive
    private var position: CGPoint = .zero
    private var trail: [CGPoint] = []
    private var ripples: [Ripple] = []
    private var isActive = false
    private var timer: Timer?

    override var isFlipped: Bool { true }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.tick()
                    }
                }
            }
        } else {
            timer?.invalidate()
            timer = nil
            trail.removeAll()
            ripples.removeAll()
            needsDisplay = true
        }
    }

    func updatePosition(_ pt: CGPoint) {
        position = pt
        trail.append(pt)
        if trail.count > 10 {
            trail.removeFirst(trail.count - 10)
        }
        needsDisplay = true
    }

    func triggerRipple(at pt: CGPoint, isSecondary: Bool) {
        ripples.append(Ripple(point: pt, startedAt: CACurrentMediaTime(), isSecondary: isSecondary))
        needsDisplay = true
    }

    private func tick() {
        let now = CACurrentMediaTime()
        ripples.removeAll { now - $0.startedAt > 0.55 }
        if !ripples.isEmpty || !trail.isEmpty {
            if trail.count > 1 {
                trail.removeFirst()
            }
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isActive, treatment != .system, let ctx = NSGraphicsContext.current?.cgContext else { return }

        let accent = NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 1)
        let now = CACurrentMediaTime()

        // 1. Click ripple rings
        for ripple in ripples {
            let progress = CGFloat((now - ripple.startedAt) / 0.55)
            guard progress >= 0 && progress <= 1 else { continue }
            let eased = 1 - pow(1 - progress, 3)
            let radius = 8 + eased * 34
            let alpha = (1 - progress) * 0.85
            let ringColor = ripple.isSecondary ? NSColor.systemPurple : accent
            let rect = CGRect(x: ripple.point.x - radius, y: ripple.point.y - radius, width: radius * 2, height: radius * 2)
            ctx.setStrokeColor(ringColor.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(2.4 * (1 - progress * 0.5))
            ctx.strokeEllipse(in: rect)
        }

        guard treatment != .clickEffects else { return }

        // 2. Soft motion smear trail for Skydive Blossom treatment
        if treatment == .skydive && trail.count > 2 {
            for (idx, pt) in trail.enumerated() {
                let t = CGFloat(idx) / CGFloat(trail.count)
                let r = 3.0 + t * 5.0
                ctx.setFillColor(accent.withAlphaComponent(t * 0.22).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            }
        }

        // 3. Pointer glyph
        ctx.saveGState()
        ctx.translateBy(x: position.x, y: position.y)

        let arrow = CGMutablePath()
        arrow.move(to: .zero)
        arrow.addLine(to: CGPoint(x: 0, y: 20))
        arrow.addLine(to: CGPoint(x: 5.5, y: 15.5))
        arrow.addLine(to: CGPoint(x: 10.5, y: 23))
        arrow.addLine(to: CGPoint(x: 13.5, y: 21.2))
        arrow.addLine(to: CGPoint(x: 8.8, y: 13.8))
        arrow.addLine(to: CGPoint(x: 15.5, y: 13.2))
        arrow.closeSubpath()

        let fillColor: NSColor
        let strokeColor: NSColor
        switch treatment {
        case .skydive:
            fillColor = accent
            strokeColor = .white
        case .cua:
            fillColor = NSColor(red: 0.12, green: 0.55, blue: 0.98, alpha: 0.95)
            strokeColor = .white
        case .black:
            fillColor = .black
            strokeColor = .white
        case .clickEffects, .system:
            fillColor = .clear
            strokeColor = .clear
        }

        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addPath(arrow)
        ctx.setFillColor(fillColor.cgColor)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(arrow)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(1.6)
        ctx.strokePath()

        ctx.restoreGState()
    }
}
