import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import SkydiveSupport

/// Animated AI agent cursor overlay & concentric Liquid-Glass click ripples mirroring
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
    private var targetPosition: CGPoint = .zero
    private var renderedPosition: CGPoint = .zero
    private var velocity: CGVector = .zero
    private var hasInitializedPosition = false
    private var pressAmount: CGFloat = 0
    private var pressTimestamp: CFTimeInterval = 0
    private var ripples: [Ripple] = []
    private var isActive = false
    private var timer: Timer?
    private var lastTick: CFTimeInterval = CACurrentMediaTime()

    override var isFlipped: Bool { true }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            lastTick = CACurrentMediaTime()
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
            hasInitializedPosition = false
            ripples.removeAll()
            needsDisplay = true
        }
    }

    func updatePosition(_ pt: CGPoint) {
        targetPosition = pt
        if !hasInitializedPosition {
            renderedPosition = pt
            hasInitializedPosition = true
        }
        needsDisplay = true
    }

    func triggerRipple(at pt: CGPoint, isSecondary: Bool) {
        let now = CACurrentMediaTime()
        ripples.append(Ripple(point: pt, startedAt: now, isSecondary: isSecondary))
        pressTimestamp = now
        pressAmount = 1.0
        needsDisplay = true
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.05, max(0.001, now - lastTick)))
        lastTick = now

        // Critically damped spring chase (`SkydiveCursorMotion`)
        let stiffness: CGFloat = 460
        let damping: CGFloat = 38
        let dx = targetPosition.x - renderedPosition.x
        let dy = targetPosition.y - renderedPosition.y
        let ax = dx * stiffness - velocity.dx * damping
        let ay = dy * stiffness - velocity.dy * damping
        velocity.dx += ax * dt
        velocity.dy += ay * dt
        renderedPosition.x += velocity.dx * dt
        renderedPosition.y += velocity.dy * dt

        // Click press recoil decay
        let pressElapsed = now - pressTimestamp
        pressAmount = pressElapsed < 0.22 ? CGFloat(max(0, 1.0 - pressElapsed / 0.22)) : 0

        ripples.removeAll { now - $0.startedAt > 0.68 }

        let isMoving = abs(dx) > 0.2 || abs(dy) > 0.2 || hypot(velocity.dx, velocity.dy) > 2.0
        if isMoving || !ripples.isEmpty || pressAmount > 0.01 {
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isActive, treatment != .system, let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let now = CACurrentMediaTime()

        // 1. Authentic double-concentric frosted glass click ripple rings (matching Skydive welcome_extra_2)
        for ripple in ripples {
            let p = CGFloat((now - ripple.startedAt) / 0.68)
            guard p >= 0 && p <= 1 else { continue }
            let eased = 1.0 - pow(1.0 - p, 3.0)
            let fade = pow(1.0 - p, 1.45)

            let outerR = 14.0 + eased * 34.0
            let innerR = 9.0 + eased * 18.0
            let baseTint = ripple.isSecondary
                ? NSColor(red: 0.56, green: 0.44, blue: 0.98, alpha: 1)
                : NSColor(red: 0.48, green: 0.72, blue: 1.0, alpha: 1)

            // Soft translucent glass halo fill between rings
            let outerRect = CGRect(x: ripple.point.x - outerR, y: ripple.point.y - outerR, width: outerR * 2, height: outerR * 2)
            ctx.setFillColor(baseTint.withAlphaComponent(0.14 * fade).cgColor)
            ctx.fillEllipse(in: outerRect)

            // Outer frosted glass ring
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.65 * fade).cgColor)
            ctx.setLineWidth(1.8 * (1.0 - 0.35 * p))
            ctx.strokeEllipse(in: outerRect)

            // Inner crisp bright ring
            let innerRect = CGRect(x: ripple.point.x - innerR, y: ripple.point.y - innerR, width: innerR * 2, height: innerR * 2)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.88 * fade).cgColor)
            ctx.setLineWidth(1.35)
            ctx.strokeEllipse(in: innerRect)
        }

        guard treatment != .clickEffects else { return }

        // 2. Sculpted rounded-corner Skydive pointer dart (matching SkydiveMark & welcome_extra_0/2)
        ctx.saveGState()
        ctx.translateBy(x: renderedPosition.x, y: renderedPosition.y)

        // Subtle dynamic tilt & press compression from spring velocity
        let speed = hypot(velocity.dx, velocity.dy)
        let tilt = max(-0.18, min(0.18, velocity.dx / 2400.0))
        let pressScale = 1.0 - 0.12 * pressAmount
        let stretch = 1.0 + min(0.08, speed / 4500.0)
        ctx.rotate(by: tilt)
        ctx.scaleBy(x: pressScale * stretch, y: pressScale / sqrt(stretch))

        let pointerPath = makeRoundedSkydivePointerPath()

        let fillColor: NSColor
        let strokeColor: NSColor
        switch treatment {
        case .skydive, .black:
            fillColor = NSColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 0.96)
            strokeColor = NSColor.white
        case .cua:
            fillColor = NSColor(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.98)
            strokeColor = NSColor.white
        case .clickEffects, .system:
            fillColor = .clear
            strokeColor = .clear
        }

        // Elevated shadow
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.addPath(pointerPath)
        ctx.setFillColor(fillColor.cgColor)
        ctx.fillPath()

        // Crisp 2.2pt white silhouette rim
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(pointerPath)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(2.2)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.restoreGState()
    }

    /// Bold, friendly, rounded-corner Skydive cursor silhouette (hotspot at 0,0).
    private func makeRoundedSkydivePointerPath() -> CGPath {
        let path = CGMutablePath()
        // Vertices in top-left flipped coordinates matching Skydive's rounded dart arrow
        let tip = CGPoint(x: 1.5, y: 1.5)
        let bottom = CGPoint(x: 7.5, y: 23.5)
        let notch = CGPoint(x: 12.6, y: 16.2)
        let right = CGPoint(x: 22.8, y: 12.2)

        let midTipBottom = CGPoint(x: (tip.x + bottom.x) * 0.5, y: (tip.y + bottom.y) * 0.5)
        path.move(to: midTipBottom)
        path.addArc(tangent1End: bottom, tangent2End: notch, radius: 3.4)
        path.addArc(tangent1End: notch, tangent2End: right, radius: 2.2)
        path.addArc(tangent1End: right, tangent2End: tip, radius: 3.4)
        path.addArc(tangent1End: tip, tangent2End: bottom, radius: 2.4)
        path.closeSubpath()
        return path
    }
}
