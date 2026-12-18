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
        } else {
            panel?.setFrame(targetScreen.frame, display: true)
            cursorView?.frame = CGRect(origin: .zero, size: targetScreen.frame.size)
        }
        panel?.orderFrontRegardless()
        cursorView?.setActive(true)
    }

    public func attach(to screen: NSScreen) {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayBounds = CGDisplayBounds(num.uint32Value)
        }
        panel?.setFrame(screen.frame, display: true)
        cursorView?.frame = CGRect(origin: .zero, size: screen.frame.size)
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

/// Spring-driven agent cursor kinematics mirroring `Skydive.SkydiveCursorMotion`:
/// critically damped position chase, velocity-derived heading tilt, speed stretch,
/// a fading comet trail, and a damped click press-compression squash.
struct SkydiveCursorMotion {
    struct TrailNode {
        let point: CGPoint
        let createdAt: CFTimeInterval
        let speed: CGFloat
    }

    // Tunables
    static let stiffness: CGFloat = 460
    static let damping: CGFloat = 38
    static let headingStiffness: CGFloat = 240
    static let headingDamping: CGFloat = 26
    static let maxTilt: CGFloat = 0.42
    static let maxStretch: CGFloat = 0.22
    static let trailLifetime: CFTimeInterval = 0.34
    static let trailSpacing: CGFloat = 3.5
    static let trailCapacity = 28
    static let pressDuration: CFTimeInterval = 0.42
    /// Resting orientation of the dart: its tip points up-left in flipped view space.
    static let restHeading: CGFloat = atan2(-1, -1)

    var target: CGPoint = .zero
    var position: CGPoint = .zero
    var velocity: CGVector = .zero
    /// Smoothed heading tilt in radians (positive = clockwise in flipped space).
    var angle: CGFloat = 0
    var angularVelocity: CGFloat = 0
    var trail: [TrailNode] = []
    var pressStartedAt: CFTimeInterval = -.infinity

    var speed: CGFloat { hypot(velocity.dx, velocity.dy) }

    /// Direction of travel (radians) — meaningful only while `speed` is non-trivial.
    var motionAngle: CGFloat { atan2(velocity.dy, velocity.dx) }

    /// 0…1 stretch amount along the direction of travel.
    var stretch: CGFloat { min(Self.maxStretch, speed / 3200) }

    mutating func reset(to point: CGPoint) {
        target = point
        position = point
        velocity = .zero
        angle = 0
        angularVelocity = 0
        trail.removeAll()
    }

    mutating func press(at now: CFTimeInterval) {
        pressStartedAt = now
    }

    /// Snaps the residual sub-point spring error to rest once `isSettled` holds.
    mutating func settle() {
        position = target
        velocity = .zero
        angle = 0
        angularVelocity = 0
    }

    /// Press envelope: snaps in over ~60ms, then rebounds with a damped overshoot.
    /// Returns a signed amount (positive = compressed, negative = rebound bulge).
    func pressAmount(at now: CFTimeInterval) -> CGFloat {
        let t = now - pressStartedAt
        guard t >= 0, t < Self.pressDuration else { return 0 }
        let attack: CFTimeInterval = 0.06
        if t < attack {
            let p = t / attack
            return CGFloat(1 - pow(1 - p, 2))
        }
        let r = t - attack
        return CGFloat(exp(-r * 11) * cos(r * 26))
    }

    mutating func step(dt: CGFloat, now: CFTimeInterval) {
        // 1. Critically damped spring chase towards the target.
        let dx = target.x - position.x
        let dy = target.y - position.y
        velocity.dx += (dx * Self.stiffness - velocity.dx * Self.damping) * dt
        velocity.dy += (dy * Self.stiffness - velocity.dy * Self.damping) * dt
        position.x += velocity.dx * dt
        position.y += velocity.dy * dt

        // 2. Heading tilt: lean the dart into lateral motion. `sin` of the offset from the
        //    rest heading is 0 when moving along the dart's axis and ±1 when moving across
        //    it, so the tilt never flips sign when travelling straight backwards.
        let speedFactor = min(1, speed / 1400)
        var desired: CGFloat = 0
        if speed > 8 {
            desired = sin(motionAngle - Self.restHeading) * Self.maxTilt * speedFactor
        }
        angularVelocity += ((desired - angle) * Self.headingStiffness - angularVelocity * Self.headingDamping) * dt
        angle += angularVelocity * dt

        // 3. Comet trail: drop luminous nodes behind the dart while it is travelling.
        trail.removeAll { now - $0.createdAt > Self.trailLifetime }
        if speed > 60 {
            let anchor = CGPoint(x: position.x + 6, y: position.y + 8)
            if let last = trail.last {
                let gap = hypot(anchor.x - last.point.x, anchor.y - last.point.y)
                if gap >= Self.trailSpacing {
                    trail.append(TrailNode(point: anchor, createdAt: now, speed: speed))
                }
            } else {
                trail.append(TrailNode(point: anchor, createdAt: now, speed: speed))
            }
            if trail.count > Self.trailCapacity {
                trail.removeFirst(trail.count - Self.trailCapacity)
            }
        }
    }

    func isSettled(at now: CFTimeInterval) -> Bool {
        abs(target.x - position.x) <= 0.2
            && abs(target.y - position.y) <= 0.2
            && speed <= 2
            && abs(angle) <= 0.002
            && abs(angularVelocity) <= 0.01
            && trail.isEmpty
            && pressAmount(at: now) == 0
    }
}

private final class AgentCursorCanvasView: NSView {
    struct Ripple {
        let point: CGPoint
        let startedAt: CFTimeInterval
        let isSecondary: Bool
    }

    var treatment: CursorTreatment = .skydive
    private var motion = SkydiveCursorMotion()
    private var hasInitializedPosition = false
    private var ripples: [Ripple] = []
    private var isActive = false
    private var timer: Timer?
    private var lastTick: CFTimeInterval = CACurrentMediaTime()

    private static let rippleDuration: CFTimeInterval = 0.68

    override var isFlipped: Bool { true }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            startTimerIfNeeded()
        } else {
            stopTimer()
            hasInitializedPosition = false
            motion.trail.removeAll()
            ripples.removeAll()
            needsDisplay = true
        }
    }

    func updatePosition(_ pt: CGPoint) {
        if !hasInitializedPosition {
            motion.reset(to: pt)
            hasInitializedPosition = true
        } else {
            motion.target = pt
        }
        needsDisplay = true
        startTimerIfNeeded()
    }

    func triggerRipple(at pt: CGPoint, isSecondary: Bool) {
        let now = CACurrentMediaTime()
        ripples.append(Ripple(point: pt, startedAt: now, isSecondary: isSecondary))
        motion.press(at: now)
        needsDisplay = true
        startTimerIfNeeded()
    }

    /// Runs the 60fps animation clock only while something is moving; registered in
    /// `.common` mode so it keeps ticking during menu tracking and live resize.
    private func startTimerIfNeeded() {
        guard isActive, timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let newTimer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            // Scheduled on `RunLoop.main`, so the callback always fires on the main thread.
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isActive else {
            stopTimer()
            return
        }
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.05, max(0.001, now - lastTick)))
        lastTick = now

        motion.step(dt: dt, now: now)
        ripples.removeAll { now - $0.startedAt > Self.rippleDuration }

        if motion.isSettled(at: now) && ripples.isEmpty {
            // Land exactly on the target, draw one clean resting frame, then idle.
            motion.settle()
            needsDisplay = true
            stopTimer()
        } else {
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isActive, treatment != .system, let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let now = CACurrentMediaTime()

        drawRipples(in: ctx, now: now)

        guard treatment != .clickEffects else { return }

        let (fillColor, strokeColor, glowColor) = palette()

        drawCometTrail(in: ctx, now: now, glow: glowColor)

        let pointerPath = makeRoundedSkydivePointerPath()
        let press = motion.pressAmount(at: now)
        let stretch = motion.stretch
        let travel = motion.motionAngle

        // Motion smear: faint ghost darts trailing along the velocity vector at speed.
        if stretch > 0.06 {
            let smear = (stretch - 0.06) / (SkydiveCursorMotion.maxStretch - 0.06)
            for i in 1...2 {
                let back = CGFloat(i) * 5.5 * smear
                ctx.saveGState()
                ctx.translateBy(x: motion.position.x - cos(travel) * back, y: motion.position.y - sin(travel) * back)
                applyPointerTransform(ctx, press: press, stretch: stretch, travel: travel)
                ctx.addPath(pointerPath)
                ctx.setFillColor(glowColor.withAlphaComponent(0.16 * smear / CGFloat(i)).cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // Sculpted rounded-corner Skydive pointer dart (matching SkydiveMark & welcome_extra_0/2)
        ctx.saveGState()
        ctx.translateBy(x: motion.position.x, y: motion.position.y)
        applyPointerTransform(ctx, press: press, stretch: stretch, travel: travel)

        // Elevated shadow (tightens while pressed, as the dart "touches down")
        let pressedDepth = max(0, press)
        ctx.setShadow(
            offset: CGSize(width: 0, height: 3 - 2 * pressedDepth),
            blur: 8 - 4 * pressedDepth,
            color: NSColor.black.withAlphaComponent(0.38).cgColor
        )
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

    /// Heading tilt + velocity-aligned stretch + press squash, all pivoting on the hotspot.
    private func applyPointerTransform(_ ctx: CGContext, press: CGFloat, stretch: CGFloat, travel: CGFloat) {
        // Speed stretch along the direction of travel (area-preserving).
        if stretch > 0.001 {
            ctx.rotate(by: travel)
            ctx.scaleBy(x: 1 + stretch, y: 1 / sqrt(1 + stretch))
            ctx.rotate(by: -travel)
        }
        // Directional heading tilt.
        ctx.rotate(by: motion.angle)
        // Tactile press compression: squash vertically, bulge slightly sideways, then rebound.
        ctx.scaleBy(x: 1 + 0.07 * press, y: 1 - 0.17 * press)
    }

    private func palette() -> (fill: NSColor, stroke: NSColor, glow: NSColor) {
        switch treatment {
        case .skydive, .black:
            return (
                NSColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 0.96),
                NSColor.white,
                NSColor(red: 0.55, green: 0.74, blue: 1.0, alpha: 1)
            )
        case .cua:
            return (
                NSColor(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.98),
                NSColor.white,
                NSColor(red: 0.36, green: 0.58, blue: 1.0, alpha: 1)
            )
        case .clickEffects, .system:
            return (.clear, .clear, .clear)
        }
    }

    /// Luminous fading comet trail: a tapered glowing ribbon plus soft nodes that shrink and fade with age.
    private func drawCometTrail(in ctx: CGContext, now: CFTimeInterval, glow: NSColor) {
        let nodes = motion.trail
        guard nodes.count >= 2 else { return }
        let lifetime = SkydiveCursorMotion.trailLifetime

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setBlendMode(.screen)

        // Tapered ribbon segments (older = thinner + dimmer).
        for i in 1..<nodes.count {
            let a = nodes[i - 1]
            let b = nodes[i]
            let life = CGFloat(max(0, 1 - (now - b.createdAt) / lifetime))
            let order = CGFloat(i) / CGFloat(nodes.count)
            let intensity = life * order
            guard intensity > 0.01 else { continue }
            let speedBoost = min(1, b.speed / 1800)
            ctx.setShadow(offset: .zero, blur: 6 * intensity, color: glow.withAlphaComponent(0.8 * intensity).cgColor)
            ctx.setStrokeColor(glow.withAlphaComponent((0.30 + 0.25 * speedBoost) * intensity).cgColor)
            ctx.setLineWidth(1 + 5 * intensity)
            ctx.move(to: a.point)
            ctx.addLine(to: b.point)
            ctx.strokePath()
        }

        // Soft luminous nodes with white-hot cores near the head.
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        for (index, node) in nodes.enumerated() {
            let life = CGFloat(max(0, 1 - (now - node.createdAt) / lifetime))
            let order = CGFloat(index + 1) / CGFloat(nodes.count)
            let intensity = life * order
            guard intensity > 0.04 else { continue }
            let r = 0.8 + 2.6 * intensity
            ctx.setFillColor(glow.withAlphaComponent(0.22 * intensity).cgColor)
            ctx.fillEllipse(in: CGRect(x: node.point.x - r * 1.8, y: node.point.y - r * 1.8, width: r * 3.6, height: r * 3.6))
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.55 * intensity * intensity).cgColor)
            ctx.fillEllipse(in: CGRect(x: node.point.x - r * 0.5, y: node.point.y - r * 0.5, width: r, height: r))
        }
        ctx.restoreGState()
    }

    /// Authentic double-concentric frosted glass click ripple rings (matching Skydive welcome_extra_2).
    private func drawRipples(in ctx: CGContext, now: CFTimeInterval) {
        for ripple in ripples {
            let p = CGFloat((now - ripple.startedAt) / Self.rippleDuration)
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
