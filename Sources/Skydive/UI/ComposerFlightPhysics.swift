import AppKit
import Observation
import SwiftUI

// MARK: - Title Shimmer

/// Smooth metallic sheen that sweeps across an active task title, mirroring Skydive's
/// `TitleShimmer` activity-platter treatment. The sheen is masked to the glyphs, so it
/// never bleeds onto the glass capsule, and it is fully disabled under Reduce Motion.
struct TitleShimmer: ViewModifier {
    var isActive: Bool
    /// Full cycle length: sweep (≈70%) followed by a calm rest (≈30%).
    var period: Double = 2.6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let sheenCore = Color(red: 0.93, green: 0.97, blue: 1.0)
    private static let sheenCobalt = Color(red: 0.42, green: 0.66, blue: 1.0)

    func body(content: Content) -> some View {
        content.overlay {
            if isActive && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let phase = t.truncatingRemainder(dividingBy: period) / period
                    GeometryReader { geo in
                        let width = max(1, geo.size.width)
                        let band = max(34, width * 0.42)
                        let progress = Self.smoothstep(min(1, phase / 0.7))
                        let centerX = -band + (width + band * 2) * CGFloat(progress)

                        LinearGradient(
                            stops: [
                                .init(color: Self.sheenCobalt.opacity(0), location: 0.0),
                                .init(color: Self.sheenCobalt.opacity(0.55), location: 0.34),
                                .init(color: Self.sheenCore.opacity(0.95), location: 0.5),
                                .init(color: Self.sheenCobalt.opacity(0.55), location: 0.66),
                                .init(color: Self.sheenCobalt.opacity(0), location: 1.0),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: band, height: geo.size.height * 3)
                        .rotationEffect(.degrees(18))
                        .position(x: centerX, y: geo.size.height / 2)
                        .opacity(phase < 0.7 ? 1 : 0)
                    }
                }
                .mask(content)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    private static func smoothstep(_ x: Double) -> Double {
        let c = max(0, min(1, x))
        return c * c * (3 - 2 * c)
    }
}

/// Tactile press → recoil → settle pulse applied to the composer capsule on submit.
struct SubmitRecoilEffect: ViewModifier {
    var trigger: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Values {
        var scale: CGFloat = 1
        var lift: CGFloat = 0
    }

    func body(content: Content) -> some View {
        let staticMotion = reduceMotion
        return content.keyframeAnimator(initialValue: Values(), trigger: trigger) { view, value in
            view
                .scaleEffect(staticMotion ? 1 : value.scale)
                .offset(y: staticMotion ? 0 : value.lift)
        } keyframes: { _ in
            KeyframeTrack(\.scale) {
                CubicKeyframe(0.955, duration: 0.08)
                SpringKeyframe(1.018, duration: 0.17, spring: .bouncy)
                SpringKeyframe(1.0, duration: 0.26, spring: .smooth)
            }
            KeyframeTrack(\.lift) {
                CubicKeyframe(1.5, duration: 0.08)
                SpringKeyframe(-2.0, duration: 0.17, spring: .bouncy)
                SpringKeyframe(0, duration: 0.26, spring: .smooth)
            }
        }
    }
}

extension View {
    func titleShimmer(active: Bool = true) -> some View {
        modifier(TitleShimmer(isActive: active))
    }

    func submitRecoil(trigger: Int) -> some View {
        modifier(SubmitRecoilEffect(trigger: trigger))
    }
}

// MARK: - Magnetic Composer Placement

/// Horizontal magnetic snap anchors for the floating composer panel.
enum ComposerPlacementAnchor: String, CaseIterable, Sendable {
    case left
    case center
    case right

    /// Gap between the visible glass edge and the screen edge.
    static let edgeMargin: CGFloat = 14
    /// How far release velocity projects the panel before choosing the nearest anchor (seconds).
    static let momentumProjection: CGFloat = 0.2

    private static let defaultsKey = "skydive.composerPlacementAnchor"

    static var stored: ComposerPlacementAnchor {
        get {
            UserDefaults.standard.string(forKey: defaultsKey).flatMap(ComposerPlacementAnchor.init(rawValue:)) ?? .center
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    /// Panel origin X for this anchor. `contentInset` is the transparent horizontal padding
    /// around the visible glass so edge anchors align the *glass*, not the window bounds.
    func originX(panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> CGFloat {
        switch self {
        case .left:
            return visible.minX + Self.edgeMargin - contentInset
        case .center:
            return visible.midX - panelWidth / 2
        case .right:
            return visible.maxX - Self.edgeMargin + contentInset - panelWidth
        }
    }

    /// Nearest anchor to a panel whose centre sits at `midX`.
    static func nearest(toMidX midX: CGFloat, panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> ComposerPlacementAnchor {
        allCases.min { lhs, rhs in
            let l = abs(lhs.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset) + panelWidth / 2 - midX)
            let r = abs(rhs.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset) + panelWidth / 2 - midX)
            return l < r
        } ?? .center
    }

    /// Momentum-aware resolution: a quick flick carries the panel to the next anchor
    /// even when released short of the midpoint.
    static func resolve(releaseMidX: CGFloat, velocityX: CGFloat, panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> ComposerPlacementAnchor {
        let projected = releaseMidX + velocityX * momentumProjection
        return nearest(toMidX: projected, panelWidth: panelWidth, in: visible, contentInset: contentInset)
    }

    /// Origin X during an interactive drag: free between the edge anchors, rubber-banded beyond.
    static func rubberBandedOriginX(_ rawX: CGFloat, panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> CGFloat {
        let minX = ComposerPlacementAnchor.left.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset)
        let maxX = ComposerPlacementAnchor.right.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset)
        if rawX < minX { return minX - rubberBand(minX - rawX, limit: 56) }
        if rawX > maxX { return maxX + rubberBand(rawX - maxX, limit: 56) }
        return rawX
    }

    /// iOS-style asymptotic rubber band: tracks 1:1 at first, then resists towards `limit`.
    static func rubberBand(_ overshoot: CGFloat, limit: CGFloat) -> CGFloat {
        let sign: CGFloat = overshoot < 0 ? -1 : 1
        let x = abs(overshoot)
        return sign * limit * (1 - 1 / (x * 0.55 / limit + 1))
    }
}

// MARK: - Dynamic Liquid-Glass Dock Tile

/// Renders Skydive's dynamic Dock artwork (`NSApp.applicationIconImage`): a 7-petal cobalt
/// Liquid-Glass Blossom (Skydive's canonical 7-petal silhouette) on a deep navy glass
/// squircle, with a glowing cobalt ring while working and a cyan/cobalt breathing pulse while
/// voice mode is live. The 12fps voice pulse only runs while the Dock tile is actually visible
/// (`.regular` activation policy); in `.accessory` / `.prohibited` mode it is never scheduled.
@MainActor
public final class GlassDockTileController {
    public enum State: Hashable, Sendable {
        case idle
        case working
        case voice
    }

    public private(set) var state: State?

    private weak var session: DesktopSession?
    private let originalIcon: NSImage?
    private var staticCache: [State: NSImage] = [:]
    private var pulseTimer: Timer?
    private var pulseStart: CFTimeInterval = 0
    private var activationPolicyObservation: NSKeyValueObservation?

    nonisolated private static let iconSide: CGFloat = 512
    private static let pulsePeriod: Double = 1.5
    /// Canonical Skydive Blossom petal count (also used by `scripts/generate_app_icon.swift`).
    static let petalCount = 7

    public init() {
        originalIcon = NSApp?.applicationIconImage
        // Resume / pause the animated tile when the app moves in or out of Dock mode.
        activationPolicyObservation = NSRunningApplication.current.observe(\.activationPolicy, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshArtwork() }
        }
    }

    /// The Dock tile is only on screen for `.regular` apps; animating it otherwise wastes CPU.
    private var isDockTileVisible: Bool {
        NSApp.activationPolicy() == .regular
    }

    private var shouldAnimatePulse: Bool {
        state == .voice && isDockTileVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Observes `DesktopSession` run/voice state and keeps the Dock tile in sync.
    public func bind(to session: DesktopSession) {
        self.session = session
        trackSession()
    }

    public func apply(_ next: State) {
        guard next != state else { return }
        state = next
        refreshArtwork()
    }

    /// Re-evaluates the artwork for the current state and activation policy.
    private func refreshArtwork() {
        guard let state else { return }
        if shouldAnimatePulse {
            guard pulseTimer == nil else { return }
            pulseStart = CACurrentMediaTime()
            renderPulseFrame()
            let timer = Timer(timeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.renderPulseFrame() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pulseTimer = timer
        } else {
            stopPulse()
            let image = staticCache[state] ?? Self.renderIcon(state: state, pulse: 0.35)
            staticCache[state] = image
            NSApp.applicationIconImage = image
        }
    }

    /// Restores the bundle's original icon (e.g. on teardown).
    public func restoreOriginalIcon() {
        stopPulse()
        state = nil
        NSApp.applicationIconImage = originalIcon
    }

    static func state(for session: DesktopSession) -> State {
        if session.isVoiceActive { return .voice }
        switch session.runState {
        case .working, .connecting:
            return .working
        default:
            return .idle
        }
    }

    private func trackSession() {
        guard let session else { return }
        let next = withObservationTracking {
            Self.state(for: session)
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackSession() }
        }
        apply(next)
    }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
    }

    private func renderPulseFrame() {
        // Belt-and-braces: drop straight to the static frame if Dock mode ended mid-pulse.
        guard shouldAnimatePulse else {
            refreshArtwork()
            return
        }
        let elapsed = CACurrentMediaTime() - pulseStart
        let phase = CGFloat(elapsed.truncatingRemainder(dividingBy: Self.pulsePeriod) / Self.pulsePeriod)
        NSApp.applicationIconImage = Self.renderIcon(state: .voice, pulse: phase)
    }

    // MARK: Artwork

    static func renderIcon(state: State, pulse: CGFloat, side: CGFloat = iconSide) -> NSImage {
        let px = Int(side)
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil,
                width: px,
                height: px,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return NSImage(size: NSSize(width: side, height: side))
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        drawArtwork(in: ctx, side: side, state: state, pulse: pulse, colorSpace: colorSpace)

        guard let cgImage = ctx.makeImage() else {
            return NSImage(size: NSSize(width: side, height: side))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: side, height: side))
    }

    private static let cobalt = (r: 53.0 / 255.0, g: 102.0 / 255.0, b: 240.0 / 255.0)

    private static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func drawArtwork(in ctx: CGContext, side: CGFloat, state: State, pulse: CGFloat, colorSpace: CGColorSpace) {
        // macOS icon grid: 824/1024 body inside the canvas, continuous-corner squircle.
        let inset = side * 0.0977
        let body = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
        let bodySize = body.width
        let corner = bodySize * 0.225
        let squircle = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)
        let center = CGPoint(x: body.midX, y: body.midY)

        // 1. Elevated drop shadow + deep navy glass base.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.03, color: color(0, 0, 0, 0.38))
        ctx.addPath(squircle)
        ctx.setFillColor(color(0.03, 0.05, 0.13))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        if let base = CGGradient(
            colorsSpace: colorSpace,
            colors: [color(0.07, 0.11, 0.27), color(0.02, 0.03, 0.09)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(base, start: CGPoint(x: center.x, y: body.maxY), end: CGPoint(x: center.x, y: body.minY), options: [])
        }

        // Central cobalt / cyan bloom behind the Blossom.
        let bloomStrength: CGFloat
        let bloomColor: CGColor
        switch state {
        case .idle:
            bloomStrength = 0.38
            bloomColor = color(cobalt.r, cobalt.g, cobalt.b, bloomStrength)
        case .working:
            bloomStrength = 0.6
            bloomColor = color(cobalt.r, cobalt.g, cobalt.b, bloomStrength)
        case .voice:
            bloomStrength = 0.46 + 0.18 * (0.5 + 0.5 * sin(pulse * .pi * 2))
            bloomColor = color(0.30, 0.78, 1.0, bloomStrength)
        }
        if let bloom = CGGradient(
            colorsSpace: colorSpace,
            colors: [bloomColor, color(cobalt.r, cobalt.g, cobalt.b, 0)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawRadialGradient(bloom, startCenter: center, startRadius: 0, endCenter: center, endRadius: bodySize * 0.5, options: [])
        }

        // 2. State rings.
        switch state {
        case .idle:
            break
        case .working:
            let r = bodySize * 0.34
            let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: side * 0.05, color: color(cobalt.r, cobalt.g, cobalt.b, 0.95))
            ctx.setStrokeColor(color(cobalt.r, cobalt.g, cobalt.b, 0.95))
            ctx.setLineWidth(side * 0.022)
            ctx.strokeEllipse(in: ringRect)
            ctx.restoreGState()
            // Bright leading comet arc on the ring.
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setShadow(offset: .zero, blur: side * 0.03, color: color(0.62, 0.80, 1.0, 1))
            ctx.setStrokeColor(color(0.80, 0.90, 1.0, 0.95))
            ctx.setLineWidth(side * 0.014)
            ctx.addArc(center: center, radius: r, startAngle: .pi * 0.15, endAngle: .pi * 0.62, clockwise: false)
            ctx.strokePath()
            ctx.restoreGState()
        case .voice:
            for (index, tint) in [color(0.30, 0.82, 1.0), color(cobalt.r, cobalt.g, cobalt.b)].enumerated() {
                let p = (pulse + CGFloat(index) * 0.5).truncatingRemainder(dividingBy: 1)
                let eased = 1 - pow(1 - p, 2.2)
                let r = bodySize * (0.26 + 0.20 * eased)
                let fade = pow(1 - p, 1.4)
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: side * 0.035, color: tint.copy(alpha: 0.9 * fade))
                ctx.setStrokeColor(tint.copy(alpha: 0.85 * fade) ?? tint)
                ctx.setLineWidth(side * (0.018 - 0.008 * p))
                ctx.strokeEllipse(in: rect)
                ctx.restoreGState()
            }
        }

        // 3. Seven-petal Liquid-Glass Blossom.
        let petalLength = bodySize * 0.20
        let petalWidth = bodySize * 0.095
        let petalOffset = bodySize * 0.115
        let tipTint: CGColor = state == .voice ? color(0.55, 0.90, 1.0, 0.92) : color(0.58, 0.74, 1.0, 0.92)
        for i in 0..<petalCount {
            let angle = CGFloat(i) * 2 * .pi / CGFloat(petalCount) + .pi / 2
            var transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle)
            let petalRect = CGRect(x: petalOffset - petalLength / 2, y: -petalWidth / 2, width: petalLength, height: petalWidth)
            let petal = CGPath(ellipseIn: petalRect, transform: &transform)
            let base = CGPoint(x: center.x + cos(angle) * (petalOffset - petalLength / 2), y: center.y + sin(angle) * (petalOffset - petalLength / 2))
            let tip = CGPoint(x: center.x + cos(angle) * (petalOffset + petalLength / 2), y: center.y + sin(angle) * (petalOffset + petalLength / 2))

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.004), blur: side * 0.012, color: color(0, 0, 0.1, 0.35))
            ctx.addPath(petal)
            ctx.setFillColor(color(cobalt.r, cobalt.g, cobalt.b, 0.55))
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(petal)
            ctx.clip()
            if let petalGradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [color(0.12, 0.26, 0.78, 0.85), color(cobalt.r, cobalt.g, cobalt.b, 0.88), tipTint] as CFArray,
                locations: [0, 0.5, 1]
            ) {
                ctx.drawLinearGradient(petalGradient, start: base, end: tip, options: [])
            }
            ctx.restoreGState()

            // Glass rim + specular highlight near the tip.
            ctx.saveGState()
            ctx.addPath(petal)
            ctx.setStrokeColor(color(1, 1, 1, 0.38))
            ctx.setLineWidth(side * 0.004)
            ctx.strokePath()
            ctx.restoreGState()

            let hlLength = petalLength * 0.34
            let hlWidth = petalWidth * 0.26
            var hlTransform = transform
            let highlight = CGPath(
                ellipseIn: CGRect(x: petalOffset + petalLength * 0.08, y: petalWidth * 0.08, width: hlLength, height: hlWidth),
                transform: &hlTransform
            )
            ctx.addPath(highlight)
            ctx.setFillColor(color(1, 1, 1, 0.32))
            ctx.fillPath()
        }

        // 4. Luminous centre mark.
        let markR = bodySize * 0.045
        let markRect = CGRect(x: center.x - markR, y: center.y - markR, width: markR * 2, height: markR * 2)
        ctx.saveGState()
        let markGlow: CGColor = state == .voice ? color(0.45, 0.88, 1.0, 1) : color(0.70, 0.82, 1.0, 1)
        ctx.setShadow(offset: .zero, blur: side * 0.03, color: markGlow)
        ctx.setFillColor(color(1, 1, 1, 0.97))
        ctx.fillEllipse(in: markRect)
        ctx.restoreGState()

        // 5. Top specular glass sheen + hairline rim.
        if let sheen = CGGradient(
            colorsSpace: colorSpace,
            colors: [color(1, 1, 1, 0.16), color(1, 1, 1, 0)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(sheen, start: CGPoint(x: center.x, y: body.maxY), end: CGPoint(x: center.x, y: body.midY + bodySize * 0.08), options: [])
        }
        ctx.restoreGState()

        ctx.addPath(squircle)
        ctx.setStrokeColor(color(1, 1, 1, 0.2))
        ctx.setLineWidth(side * 0.004)
        ctx.strokePath()
    }
}
