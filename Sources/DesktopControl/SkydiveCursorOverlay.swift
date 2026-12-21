import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import SkydiveSupport

/// Companion mode for the miniature 6-petal `BlossomCursor` badge attached to the agent cursor.
public enum BlossomCursorMode: String, Codable, CaseIterable, Sendable {
    case text
    case voice
    case stopped
}

/// Visual presentation style for the miniature 6-petal `BlossomCursor` companion.
public enum BlossomCursorAppearance: String, Codable, CaseIterable, Sendable {
    case ghost
    case docked
}

/// Balanced 0/1 guard around CoreGraphics `_CGDisplayHideCursor` / `_CGDisplayShowCursor`
/// (`Skydive.SystemCursor`) so the raw macOS pointer never stays hidden due to duplicate
/// hides, missed restores, or unbalanced reference counts.
public final class SystemCursorVisibilityGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var isSystemCursorHidden = false
    private let hideAction: @Sendable () -> Void
    private let showAction: @Sendable () -> Void

    public var isHidden: Bool {
        lock.withLock { isSystemCursorHidden }
    }

    public init(
        hideAction: @escaping @Sendable () -> Void = { _ = CGDisplayHideCursor(CGMainDisplayID()) },
        showAction: @escaping @Sendable () -> Void = { _ = CGDisplayShowCursor(CGMainDisplayID()) }
    ) {
        self.hideAction = hideAction
        self.showAction = showAction
    }

    deinit {
        restoreIfNeeded()
    }

    @discardableResult
    public func hideIfNeeded() -> Bool {
        let shouldHide = lock.withLock { () -> Bool in
            guard !isSystemCursorHidden else { return false }
            isSystemCursorHidden = true
            return true
        }
        if shouldHide {
            hideAction()
        }
        return shouldHide
    }

    @discardableResult
    public func restoreIfNeeded() -> Bool {
        let shouldShow = lock.withLock { () -> Bool in
            guard isSystemCursorHidden else { return false }
            isSystemCursorHidden = false
            return true
        }
        if shouldShow {
            showAction()
        }
        return shouldShow
    }
}

/// Animated AI agent cursor overlay & concentric Liquid-Glass click ripples mirroring
/// `Skydive.SkydiveCursorView` and `Skydive.SkydiveCursorMotion`, including the 6-petal
/// `BlossomCursor` companion mode.
@MainActor
public final class SkydiveCursorOverlay {
    public var treatment: CursorTreatment = .skydive {
        didSet {
            cursorView?.treatment = treatment
            if !Self.shouldHideSystemCursor(for: treatment) {
                restoreSystemCursorIfNeeded()
            } else if panel?.isVisible == true {
                hideSystemCursorIfNeeded()
            }
        }
    }

    public var blossomMode: BlossomCursorMode = .text {
        didSet { cursorView?.blossomMode = blossomMode }
    }

    public var blossomAppearance: BlossomCursorAppearance = .ghost {
        didSet { cursorView?.blossomAppearance = blossomAppearance }
    }

    public var showsBlossomCompanion: Bool = true {
        didSet { cursorView?.showsBlossomCompanion = showsBlossomCompanion }
    }

    public var isSystemCursorHidden: Bool {
        systemCursorGuard.isHidden
    }

    public nonisolated static func shouldHideSystemCursor(for treatment: CursorTreatment) -> Bool {
        treatment != .system && treatment != .clickEffects
    }

    private var panel: NSPanel?
    private var cursorView: AgentCursorCanvasView?
    private var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())
    private let systemCursorGuard = SystemCursorVisibilityGuard()
    private nonisolated(unsafe) var terminationObserver: NSObjectProtocol?

    public init() {
        let cursorGuard = systemCursorGuard
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            cursorGuard.restoreIfNeeded()
        }
    }

    deinit {
        if let observer = terminationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        systemCursorGuard.restoreIfNeeded()
    }

    public func hideSystemCursorIfNeeded() {
        systemCursorGuard.hideIfNeeded()
    }

    public func restoreSystemCursorIfNeeded() {
        systemCursorGuard.restoreIfNeeded()
    }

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
            view.blossomMode = blossomMode
            view.blossomAppearance = blossomAppearance
            view.showsBlossomCompanion = showsBlossomCompanion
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
        if Self.shouldHideSystemCursor(for: treatment) {
            hideSystemCursorIfNeeded()
        } else {
            restoreSystemCursorIfNeeded()
        }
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
        restoreSystemCursorIfNeeded()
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

    /// Displays a crisp, non-blocking Liquid-Glass highlight pulse around a target control's live bounding box.
    /// When `isBackground == true`, reveals the highlight overlay WITHOUT hiding or moving the user's cursor.
    public func triggerElementHighlight(rect globalRect: CGRect, label: String? = nil, isBackground: Bool = false) {
        guard globalRect.width >= 2, globalRect.height >= 2 else { return }
        if panel == nil {
            if isBackground {
                showHighlightOnly()
            } else {
                show()
            }
        } else if panel?.isVisible == false {
            panel?.orderFrontRegardless()
            cursorView?.setActive(true)
        }
        let localRect = CGRect(
            x: globalRect.minX - displayBounds.minX,
            y: globalRect.minY - displayBounds.minY,
            width: globalRect.width,
            height: globalRect.height
        )
        cursorView?.triggerElementHighlight(rect: localRect, label: label, isBackground: isBackground)
    }

    /// Brings up the transparent overlay canvas for background highlight pulses without hiding the system cursor.
    private func showHighlightOnly(on screen: NSScreen? = NSScreen.main) {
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
            view.blossomMode = blossomMode
            view.blossomAppearance = blossomAppearance
            view.showsBlossomCompanion = showsBlossomCompanion
            view.autoresizingMask = [.width, .height]
            win.contentView = view
            self.panel = win
            self.cursorView = view
        }
        panel?.orderFrontRegardless()
        cursorView?.setActive(true)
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

    struct ElementHighlight {
        let rect: CGRect
        let label: String?
        let startedAt: CFTimeInterval
        let isBackground: Bool
    }

    var treatment: CursorTreatment = .skydive {
        didSet { needsDisplay = true }
    }
    var blossomMode: BlossomCursorMode = .text {
        didSet {
            needsDisplay = true
            if isActive && blossomMode == .voice && treatment == .skydive && showsBlossomCompanion {
                startTimerIfNeeded()
            }
        }
    }
    var blossomAppearance: BlossomCursorAppearance = .ghost {
        didSet { needsDisplay = true }
    }
    var showsBlossomCompanion: Bool = true {
        didSet { needsDisplay = true }
    }
    private var motion = SkydiveCursorMotion()
    private var hasInitializedPosition = false
    private var ripples: [Ripple] = []
    private var highlights: [ElementHighlight] = []
    private var isActive = false
    private var timer: Timer?
    private var lastTick: CFTimeInterval = CACurrentMediaTime()

    private static let rippleDuration: CFTimeInterval = 0.68
    private static let highlightDuration: CFTimeInterval = 0.72

    private var shouldPulseBlossomVoice: Bool {
        isActive
            && treatment == .skydive
            && showsBlossomCompanion
            && blossomMode == .voice
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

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
            highlights.removeAll()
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

    func triggerElementHighlight(rect: CGRect, label: String?, isBackground: Bool) {
        let now = CACurrentMediaTime()
        highlights.append(ElementHighlight(rect: rect, label: label, startedAt: now, isBackground: isBackground))
        if highlights.count > 6 {
            highlights.removeFirst(highlights.count - 6)
        }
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
        highlights.removeAll { now - $0.startedAt > Self.highlightDuration }

        if motion.isSettled(at: now) && ripples.isEmpty && highlights.isEmpty && !shouldPulseBlossomVoice {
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

        drawElementHighlights(in: ctx, now: now)
        drawRipples(in: ctx, now: now)

        guard treatment != .clickEffects, hasInitializedPosition else { return }

        let (fillColor, strokeColor, glowColor, strokeWidth) = palette()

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

        // Miniature 6-petal frosted-glass icy-cyan BlossomCursor companion when in `.skydive` mode.
        if treatment == .skydive && showsBlossomCompanion {
            drawBlossomCompanion(in: ctx, now: now, press: press, stretch: stretch, travel: travel)
        }

        // Sculpted bold rounded-corner black dart cursor with crisp bright white border
        // (matching welcome_extra_0.png & welcome_extra_2.png).
        ctx.saveGState()
        ctx.translateBy(x: motion.position.x, y: motion.position.y)
        applyPointerTransform(ctx, press: press, stretch: stretch, travel: travel)

        // Elevated shadow (tightens while pressed, as the dart "touches down")
        let pressedDepth = max(0, press)
        ctx.setShadow(
            offset: CGSize(width: 0, height: 3 - 2 * pressedDepth),
            blur: 8 - 4 * pressedDepth,
            color: NSColor.black.withAlphaComponent(0.42).cgColor
        )
        ctx.addPath(pointerPath)
        ctx.setFillColor(fillColor.cgColor)
        ctx.fillPath()

        // Crisp bright white silhouette border
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(pointerPath)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.restoreGState()
    }

    /// Renders the miniature 6-petal frosted-glass icy-cyan Blossom badge trailing beside the dart
    /// with velocity-coupled tilt, stretch, and mode/appearance styling (`BlossomCursor`).
    private func drawBlossomCompanion(
        in ctx: CGContext,
        now: CFTimeInterval,
        press: CGFloat,
        stretch: CGFloat,
        travel: CGFloat
    ) {
        // Trailing lag behind the dart tip so the Blossom feels buoyant.
        let lagX = max(-6.5, min(6.5, -motion.velocity.dx * 0.006))
        let lagY = max(-6.5, min(6.5, -motion.velocity.dy * 0.006))
        let center = CGPoint(x: motion.position.x + 22 + lagX, y: motion.position.y + 22 + lagY)

        let baseAlpha: CGFloat
        switch (blossomAppearance, blossomMode) {
        case (_, .stopped):
            baseAlpha = 0.50
        case (.ghost, _):
            baseAlpha = 0.82
        case (.docked, _):
            baseAlpha = 0.96
        }

        let pulse: CGFloat = blossomMode == .voice
            ? CGFloat(0.5 + 0.5 * sin(now * 4.4))
            : 0.0
        let radius: CGFloat = 9.4 + (blossomMode == .voice ? 0.6 * pulse : 0.0)

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        applyPointerTransform(ctx, press: press * 0.7, stretch: stretch * 0.85, travel: travel)
        ctx.setAlpha(baseAlpha)

        // Voice-mode breathing cyan aura ring
        if blossomMode == .voice {
            let haloR = radius * (1.28 + 0.16 * pulse)
            let haloRect = CGRect(x: -haloR, y: -haloR, width: haloR * 2, height: haloR * 2)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(red: 0.35, green: 0.86, blue: 1.0, alpha: 0.55 * (1 - 0.4 * pulse)).cgColor)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: haloRect)
            ctx.restoreGState()
        }

        // 6-petal scalloped cloud silhouette (in flipped coordinates, +y down)
        let ringR = radius * 0.48
        let lobeR = radius * 0.44
        let cloud = CGMutablePath()
        let coreR = radius * 0.62
        cloud.addEllipse(in: CGRect(x: -coreR, y: -coreR, width: coreR * 2, height: coreR * 2))
        var lobeCenters: [CGPoint] = []
        for i in 0..<6 {
            let theta = CGFloat(i) * (.pi / 3.0) + .pi * 0.08
            let c = CGPoint(x: cos(theta) * ringR, y: sin(theta) * ringR)
            lobeCenters.append(c)
            cloud.addEllipse(in: CGRect(x: c.x - lobeR, y: c.y - lobeR, width: lobeR * 2, height: lobeR * 2))
        }

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 2),
            blur: 5,
            color: NSColor(red: 0.16, green: 0.56, blue: 1.0, alpha: blossomMode == .stopped ? 0.22 : 0.45).cgColor
        )
        ctx.addPath(cloud)
        let fillTint = blossomMode == .stopped
            ? NSColor(red: 0.52, green: 0.66, blue: 0.82, alpha: 0.90)
            : NSColor(red: 0.26, green: 0.72, blue: 1.0, alpha: 0.94)
        ctx.setFillColor(fillTint.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        if let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) {
            ctx.saveGState()
            ctx.addPath(cloud)
            ctx.clip()
            let topCol: CGColor
            let botCol: CGColor
            switch blossomMode {
            case .text:
                topCol = CGColor(srgbRed: 0.72, green: 0.93, blue: 1.0, alpha: 0.96)
                botCol = CGColor(srgbRed: 0.09, green: 0.42, blue: 0.94, alpha: 0.98)
            case .voice:
                topCol = CGColor(srgbRed: 0.80, green: 0.97, blue: 1.0, alpha: 0.98)
                botCol = CGColor(srgbRed: 0.12, green: 0.56, blue: 1.0, alpha: 0.98)
            case .stopped:
                topCol = CGColor(srgbRed: 0.72, green: 0.82, blue: 0.92, alpha: 0.92)
                botCol = CGColor(srgbRed: 0.34, green: 0.46, blue: 0.62, alpha: 0.94)
            }
            if let grad = CGGradient(colorsSpace: colorSpace, colors: [topCol, botCol] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: -radius), end: CGPoint(x: 0, y: radius), options: [])
            }
            ctx.restoreGState()
        }

        // Frosted icy-white outer perimeter rim
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(blossomAppearance == .ghost ? 0.72 : 0.86).cgColor)
        ctx.setLineWidth(1.0)
        for c in lobeCenters {
            let theta = atan2(c.y, c.x)
            ctx.addArc(center: c, radius: lobeR - 0.5, startAngle: theta - 0.65, endAngle: theta + 0.65, clockwise: false)
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Miniature dark-navy rounded diving dart inside the Blossom badge
        let s = radius * 0.34
        let p0 = CGPoint(x: -0.58 * s, y: -0.72 * s)
        let p1 = CGPoint(x: 0.88 * s, y: 0.14 * s)
        let p2 = CGPoint(x: -0.44 * s, y: 0.76 * s)
        let dart = CGMutablePath()
        dart.move(to: CGPoint(x: (p0.x + p2.x) * 0.5, y: (p0.y + p2.y) * 0.5))
        dart.addArc(tangent1End: p0, tangent2End: p1, radius: s * 0.24)
        dart.addArc(tangent1End: p1, tangent2End: p2, radius: s * 0.20)
        dart.addArc(tangent1End: p2, tangent2End: p0, radius: s * 0.24)
        dart.closeSubpath()
        ctx.addPath(dart)
        ctx.setFillColor(NSColor(red: 0.03, green: 0.11, blue: 0.30, alpha: 0.94).cgColor)
        ctx.fillPath()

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

    private func palette() -> (fill: NSColor, stroke: NSColor, glow: NSColor, strokeWidth: CGFloat) {
        switch treatment {
        case .skydive:
            return (
                NSColor(red: 0.035, green: 0.04, blue: 0.055, alpha: 0.98),
                NSColor.white,
                NSColor(red: 0.48, green: 0.78, blue: 1.0, alpha: 1),
                2.4
            )
        case .black:
            return (
                NSColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 0.99),
                NSColor.white,
                NSColor(red: 0.55, green: 0.74, blue: 1.0, alpha: 1),
                2.6
            )
        case .cua:
            return (
                NSColor(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.98),
                NSColor.white,
                NSColor(red: 0.36, green: 0.58, blue: 1.0, alpha: 1),
                2.2
            )
        case .clickEffects, .system:
            return (.clear, .clear, .clear, 0)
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

    /// Translucent icy-cyan Liquid-Glass highlight pulse around a targeted UI control (foreground or background AX).
    private func drawElementHighlights(in ctx: CGContext, now: CFTimeInterval) {
        for hl in highlights {
            let p = CGFloat((now - hl.startedAt) / Self.highlightDuration)
            guard p >= 0 && p <= 1 else { continue }
            let attack = min(1.0, p / 0.14)
            let fade = pow(1.0 - p, 1.35)
            let alpha = attack * fade
            let expand = (1.0 - pow(1.0 - min(1.0, p * 1.4), 3.0)) * 3.5
            let box = hl.rect.insetBy(dx: -expand, dy: -expand)
            let radius = min(10.0, max(5.0, min(box.width, box.height) * 0.28))

            let tint = hl.isBackground
                ? NSColor(red: 0.24, green: 0.78, blue: 0.96, alpha: 1)
                : NSColor(red: 0.28, green: 0.56, blue: 1.0, alpha: 1)

            ctx.saveGState()
            let path = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.setFillColor(tint.withAlphaComponent(0.14 * alpha).cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            ctx.setShadow(offset: .zero, blur: 10 * alpha, color: tint.withAlphaComponent(0.65 * alpha).cgColor)
            ctx.setStrokeColor(NSColor(red: 0.85, green: 0.95, blue: 1.0, alpha: 0.92 * alpha).cgColor)
            ctx.setLineWidth(2.0)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// Authentic double-concentric frosted sky-blue & white click ripple rings (matching welcome_extra_2.png).
    private func drawRipples(in ctx: CGContext, now: CFTimeInterval) {
        for ripple in ripples {
            let p = CGFloat((now - ripple.startedAt) / Self.rippleDuration)
            guard p >= 0 && p <= 1 else { continue }
            let eased = 1.0 - pow(1.0 - p, 3.0)
            let fade = pow(1.0 - p, 1.45)

            let outerR = 14.0 + eased * 34.0
            let innerR = 8.5 + eased * 18.0
            let baseTint = ripple.isSecondary
                ? NSColor(red: 0.56, green: 0.44, blue: 0.98, alpha: 1)
                : NSColor(red: 0.42, green: 0.72, blue: 1.0, alpha: 1)

            // Outer translucent sky-blue glass halo
            let outerRect = CGRect(x: ripple.point.x - outerR, y: ripple.point.y - outerR, width: outerR * 2, height: outerR * 2)
            ctx.setFillColor(baseTint.withAlphaComponent(0.16 * fade).cgColor)
            ctx.fillEllipse(in: outerRect)

            // Outer frosted icy-white ring
            ctx.setStrokeColor(NSColor(red: 0.88, green: 0.95, blue: 1.0, alpha: 0.76 * fade).cgColor)
            ctx.setLineWidth(1.9 * (1.0 - 0.30 * p))
            ctx.strokeEllipse(in: outerRect)

            // Inner translucent sky-blue disk + crisp bright white ring
            let innerRect = CGRect(x: ripple.point.x - innerR, y: ripple.point.y - innerR, width: innerR * 2, height: innerR * 2)
            ctx.setFillColor(baseTint.withAlphaComponent(0.22 * fade).cgColor)
            ctx.fillEllipse(in: innerRect)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.94 * fade).cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: innerRect)
        }
    }

    /// Bold, friendly, rounded-corner Skydive cursor silhouette (hotspot at 0,0) matching welcome_extra_0/2.
    private func makeRoundedSkydivePointerPath() -> CGPath {
        let path = CGMutablePath()
        // Vertices in top-left flipped coordinates matching Skydive's bold rounded dart arrow
        let tip = CGPoint(x: 1.5, y: 1.5)
        let bottom = CGPoint(x: 7.2, y: 23.8)
        let notch = CGPoint(x: 12.5, y: 16.4)
        let right = CGPoint(x: 23.0, y: 12.4)

        let midTipBottom = CGPoint(x: (tip.x + bottom.x) * 0.5, y: (tip.y + bottom.y) * 0.5)
        path.move(to: midTipBottom)
        path.addArc(tangent1End: bottom, tangent2End: notch, radius: 3.6)
        path.addArc(tangent1End: notch, tangent2End: right, radius: 2.4)
        path.addArc(tangent1End: right, tangent2End: tip, radius: 3.6)
        path.addArc(tangent1End: tip, tangent2End: bottom, radius: 2.6)
        path.closeSubpath()
        return path
    }
}
