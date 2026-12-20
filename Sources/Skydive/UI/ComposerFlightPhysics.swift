import AppKit
import ApplicationServices
import Metal
import MetalKit
import Observation
import QuartzCore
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
public enum ComposerPlacementAnchor: String, CaseIterable, Sendable {
    case left
    case center
    case right

    /// Gap between the visible glass edge and the screen edge.
    public static let edgeMargin: CGFloat = 14
    /// How far release velocity projects the panel before choosing the nearest anchor (seconds).
    public static let momentumProjection: CGFloat = 0.2

    private static let defaultsKey = "skydive.composerPlacementAnchor"

    public static var stored: ComposerPlacementAnchor {
        get {
            UserDefaults.standard.string(forKey: defaultsKey).flatMap(ComposerPlacementAnchor.init(rawValue:)) ?? .center
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    /// Panel origin X for this anchor. `contentInset` is the transparent horizontal padding
    /// around the visible glass so edge anchors align the *glass*, not the window bounds.
    public func originX(panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> CGFloat {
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

// MARK: - Dynamic Liquid-Glass Dock Tile & Six-Petal Blossom Artwork

/// Lifecycle position of the Blossom relative to the macOS Dock tile.
public enum DockFlightState: String, Hashable, Sendable {
    case seated
    case away
    case landing
}

/// Shared main-actor coordinator so `GlassDockTileController` instances (including the one
/// held inside `LauncherPanelController`) stay automatically synced with Dock flight state.
@MainActor
@Observable
public final class DockFlightCoordinator {
    public static let shared = DockFlightCoordinator()

    public private(set) var flightState: DockFlightState = .seated

    private init() {}

    public func setState(_ next: DockFlightState) {
        guard flightState != next else { return }
        flightState = next
    }
}

/// Clean-room CoreGraphics renderer for Skydive's canonical 6-petal icy-cyan cloud Blossom
/// and dark-navy rounded-corner diving dart (`welcome_2.png`), shared by both the live Dock
/// tile icon and the Metal `DockMotionBlur.metal` flight texture.
public enum SixPetalBlossomArtwork {
    public static let petalCount = 6

    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// Canonical geometry parameters for the 6-petal scalloped Blossom & recessed Dock cavity mask.
    private static func lobeCenters(center: CGPoint, radius: CGFloat) -> (centers: [CGPoint], ringRadius: CGFloat, lobeRadius: CGFloat, baseAngle: CGFloat) {
        let ringRadius = radius * 0.48
        let lobeRadius = radius * 0.44
        let baseAngle: CGFloat = .pi * 0.08 // subtle organic tilt matching welcome_2.png
        var centers: [CGPoint] = []
        centers.reserveCapacity(petalCount)
        for i in 0..<petalCount {
            let theta = baseAngle + CGFloat(i) * (2 * .pi / CGFloat(petalCount))
            centers.append(CGPoint(
                x: center.x + cos(theta) * ringRadius,
                y: center.y + sin(theta) * ringRadius
            ))
        }
        return (centers, ringRadius, lobeRadius, baseAngle)
    }

    /// Builds a single seamless closed outer contour `CGPath` for the 6-petal scalloped cloud Blossom
    /// (`DockPetalMask`), free of internal overlapping circle edges so strokes, inner shadows, and
    /// recessed cavity halos trace the exact 6-petal perimeter cleanly.
    public static func makePetalMaskPath(center: CGPoint, radius: CGFloat) -> CGPath {
        let geom = lobeCenters(center: center, radius: radius)
        let cosAlpha = max(-0.999, min(0.999, geom.ringRadius / (2.0 * geom.lobeRadius)))
        let halfSweep = (2.0 * .pi / 3.0) - CGFloat(Foundation.acos(Double(cosAlpha)))

        let path = CGMutablePath()
        for (i, c) in geom.centers.enumerated() {
            let theta = geom.baseAngle + CGFloat(i) * (2 * .pi / CGFloat(petalCount))
            path.addArc(
                center: c,
                radius: geom.lobeRadius,
                startAngle: theta - halfSweep,
                endAngle: theta + halfSweep,
                clockwise: false
            )
        }
        path.closeSubpath()
        return path
    }

    /// Renders a standalone white-on-transparent `DockPetalMask` silhouette image matching
    /// the 6-petal Blossom contour.
    public static func makePetalMaskImage(side: CGFloat = GlassDockTileController.iconSide) -> NSImage {
        let px = max(16, Int(side.rounded()))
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

        ctx.clear(CGRect(x: 0, y: 0, width: px, height: px))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let inset = side * 0.0977
        let bodySize = side - inset * 2
        let center = CGPoint(x: side * 0.5, y: side * 0.5)
        let path = makePetalMaskPath(center: center, radius: bodySize * 0.33)
        ctx.addPath(path)
        ctx.setFillColor(rgba(1, 1, 1, 1))
        ctx.fillPath()

        guard let cgImage = ctx.makeImage() else {
            return NSImage(size: NSSize(width: side, height: side))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: side, height: side))
    }

    /// Draws the recessed frosted translucent 6-petal cavity/slot (`open` and `running` Dock tiles),
    /// with physical inner shadow, delicate frosty glass bevel lip, and an optional living cyan/cobalt
    /// glowing inner halo pulse when active (`running`).
    public static func drawPetalCavity(
        in ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        colorSpace: CGColorSpace,
        isRunning: Bool = false,
        pulse: CGFloat = 0.5,
        voiceActive: Bool = false
    ) {
        guard radius > 1 else { return }
        let petalPath = makePetalMaskPath(center: center, radius: radius)
        let breath: CGFloat = isRunning ? (0.5 + 0.5 * sin(pulse * .pi * 2.0)) : 0.0

        ctx.saveGState()

        // 1. Subtle lower-lip catch-light outside the recessed edge (simulates top-down key light
        // hitting the bottom bevel of a milled glass cavity).
        ctx.saveGState()
        ctx.translateBy(x: 0, y: -max(1.0, radius * 0.022))
        ctx.addPath(petalPath)
        ctx.setStrokeColor(rgba(0.80, 0.92, 1.0, isRunning ? (0.28 + 0.14 * breath) : 0.24))
        ctx.setLineWidth(max(1.2, radius * 0.030))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // 2. Luminous frosted sky-glass well fill (matches the bright twilight/icy-cyan identity;
        // never turns dark grey or black at 48pt Dock size).
        ctx.saveGState()
        ctx.addPath(petalPath)
        ctx.clip()

        let cavityTop = isRunning
            ? rgba(0.18, 0.52, 0.96, 0.76)
            : rgba(0.16, 0.42, 0.84, 0.68)
        let cavityMid = isRunning
            ? rgba(0.28, 0.72 + 0.08 * breath, 1.00, 0.74)
            : rgba(0.24, 0.58, 0.94, 0.64)
        let cavityBot = isRunning
            ? rgba(0.50, 0.88 + 0.06 * breath, 1.00, 0.78)
            : rgba(0.42, 0.78, 0.98, 0.68)
        if let wellGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [cavityTop, cavityMid, cavityBot] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                wellGrad,
                start: CGPoint(x: center.x, y: center.y + radius),
                end: CGPoint(x: center.x, y: center.y - radius),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Luminous frosted glass floor veil so the recessed slot reads as bright satin Liquid Glass.
        if let frostVeil = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.84, 0.96, 1.0, isRunning ? (0.42 + 0.16 * breath) : 0.32),
                rgba(0.46, 0.80, 1.0, isRunning ? (0.20 + 0.08 * breath) : 0.14),
                rgba(0.20, 0.48, 0.92, 0.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                frostVeil,
                startCenter: CGPoint(x: center.x, y: center.y - radius * 0.20),
                startRadius: 0,
                endCenter: center,
                endRadius: radius * 0.98,
                options: []
            )
        }

        // 3. Soft sapphire glass inner depth (subtle translucent blue bevel, never pitch black).
        let pad = radius * 1.4
        let outerRect = petalPath.boundingBox.insetBy(dx: -pad, dy: -pad)
        let inverted = CGMutablePath()
        inverted.addRect(outerRect)
        inverted.addPath(petalPath)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -radius * 0.06),
            blur: radius * 0.12,
            color: rgba(0.05, 0.16, 0.48, 0.42)
        )
        ctx.addPath(inverted)
        ctx.setFillColor(rgba(0.08, 0.22, 0.56, 0.85))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // Crisp white-ice specular inner lip along the top-left contour.
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -radius * 0.024),
            blur: radius * 0.045,
            color: rgba(0.76, 0.94, 1.0, 0.55)
        )
        ctx.addPath(petalPath)
        ctx.setStrokeColor(rgba(0.86, 0.96, 1.0, isRunning ? (0.58 + 0.22 * breath) : 0.48))
        ctx.setLineWidth(max(1.5, radius * 0.032))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // 4. Living cyan/cobalt inner halo pulse when running (working or voice while Blossom is away).
        if isRunning {
            let glowR: CGFloat = voiceActive ? 0.34 : 0.20
            let glowG: CGFloat = voiceActive ? 0.92 : 0.76
            let glowB: CGFloat = 1.0

            // Inner pulsing cyan rim glow radiating into the 6-petal cavity walls.
            ctx.saveGState()
            ctx.setShadow(
                offset: .zero,
                blur: radius * (0.14 + 0.09 * breath),
                color: rgba(glowR, glowG, glowB, 0.78 + 0.20 * breath)
            )
            ctx.addPath(petalPath)
            ctx.setStrokeColor(rgba(glowR, glowG, glowB, 0.65 + 0.30 * breath))
            ctx.setLineWidth(max(1.8, radius * (0.042 + 0.016 * breath)))
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.restoreGState()

            // Soft luminous cobalt/cyan heartbeat core inside the cavity.
            if let corePulse = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    rgba(glowR, glowG, glowB, 0.26 + 0.22 * breath),
                    rgba(0.18, 0.50, 0.98, 0.10 + 0.09 * breath),
                    rgba(0.08, 0.22, 0.70, 0.0)
                ] as CFArray,
                locations: [0.0, 0.58, 1.0]
            ) {
                ctx.drawRadialGradient(
                    corePulse,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: radius * (0.82 + 0.14 * breath),
                    options: []
                )
            }
        }

        ctx.restoreGState() // end cavity clip

        // 5. Outer luminous cyan rim halo (running state only).
        if isRunning {
            let rimR: CGFloat = voiceActive ? 0.44 : 0.26
            let rimG: CGFloat = voiceActive ? 0.95 : 0.82
            let rimB: CGFloat = 1.0
            ctx.saveGState()
            ctx.setShadow(
                offset: .zero,
                blur: radius * (0.13 + 0.08 * breath),
                color: rgba(rimR, rimG, rimB, 0.75 + 0.22 * breath)
            )
            ctx.addPath(petalPath)
            ctx.setStrokeColor(rgba(0.68, 0.95, 1.0, 0.55 + 0.35 * breath))
            ctx.setLineWidth(max(1.4, radius * (0.028 + 0.010 * breath)))
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 6. Delicate frosty translucent perimeter lip defining the empty 6-petal slot.
        ctx.saveGState()
        ctx.addPath(petalPath)
        ctx.setStrokeColor(rgba(0.84, 0.94, 1.0, isRunning ? (0.48 + 0.24 * breath) : 0.34))
        ctx.setLineWidth(max(1.0, radius * 0.022))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.restoreGState()
    }

    /// Draws the scalloped 6-petal icy-cyan frosted cloud Blossom centered at `center` with outer
    /// radius `radius` in a standard CG context (`+y` up; row 0 in memory is top-of-image).
    public static func drawBlossom(
        in ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        colorSpace: CGColorSpace,
        opacity: CGFloat = 1.0,
        voiceBoost: CGFloat = 0.0,
        workingBoost: CGFloat = 0.0,
        showDart: Bool = true
    ) {
        guard radius > 1, opacity > 0.005 else { return }
        ctx.saveGState()
        ctx.setAlpha(opacity)

        // 1. Build the exact 6-petal cloud silhouette using our shared petal mask path.
        let geom = lobeCenters(center: center, radius: radius)
        let lobeCenters = geom.centers
        let lobeRadius = geom.lobeRadius
        let cloudPath = makePetalMaskPath(center: center, radius: radius)

        // Soft ambient icy-cyan aura shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -radius * 0.06),
            blur: radius * 0.18,
            color: rgba(0.18, 0.56, 1.0, 0.45 * opacity)
        )
        ctx.addPath(cloudPath)
        ctx.setFillColor(rgba(0.28, 0.68, 1.0, 0.85))
        ctx.fillPath()
        ctx.restoreGState()

        // Clip inside the combined cloud silhouette for translucent liquid-glass shading.
        ctx.saveGState()
        ctx.addPath(cloudPath)
        ctx.clip()

        // Base azure / sky-blue translucent body gradient (top-left bright icy-cyan -> lower royal cobalt).
        let topSky = rgba(0.68 + 0.10 * voiceBoost, 0.91 + 0.05 * voiceBoost, 1.0, 0.96)
        let midAzure = rgba(0.20, 0.60 + 0.12 * voiceBoost, 0.99, 0.96)
        let lowCobalt = rgba(0.06, 0.34 + 0.10 * workingBoost, 0.88, 0.98)
        if let bodyGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [topSky, midAzure, lowCobalt] as CFArray,
            locations: [0.0, 0.48, 1.0]
        ) {
            ctx.drawLinearGradient(
                bodyGrad,
                start: CGPoint(x: center.x - radius * 0.25, y: center.y + radius),
                end: CGPoint(x: center.x + radius * 0.20, y: center.y - radius),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Luminous inner sky-cyan core bloom
        if let coreBloom = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.45, 0.86, 1.0, 0.55 + 0.22 * voiceBoost),
                rgba(0.16, 0.54, 0.98, 0.15),
                rgba(0.08, 0.32, 0.85, 0.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                coreBloom,
                startCenter: CGPoint(x: center.x, y: center.y + radius * 0.08),
                startRadius: 0,
                endCenter: center,
                endRadius: radius * 0.88,
                options: []
            )
        }

        // Pillowy frosted icy-white rim lobes around the perimeter (giving each of the 6 lobes
        // the characteristic translucent cloud shoulder seen in welcome_2.png).
        for (idx, c) in lobeCenters.enumerated() {
            let lobeRect = CGRect(x: c.x - lobeRadius, y: c.y - lobeRadius, width: lobeRadius * 2, height: lobeRadius * 2)
            let isUpper = c.y >= center.y
            let rimAlpha: CGFloat = isUpper ? 0.52 : 0.32
            if let lobeSheen = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    rgba(0.88, 0.96, 1.0, 0.0),
                    rgba(0.82, 0.94, 1.0, rimAlpha * 0.65),
                    rgba(0.95, 0.99, 1.0, rimAlpha)
                ] as CFArray,
                locations: [0.35, 0.78, 1.0]
            ) {
                ctx.saveGState()
                ctx.addEllipse(in: lobeRect)
                ctx.clip()
                ctx.drawRadialGradient(
                    lobeSheen,
                    startCenter: c,
                    startRadius: lobeRadius * 0.2,
                    endCenter: c,
                    endRadius: lobeRadius,
                    options: []
                )
                ctx.restoreGState()
            }

            // Subtle specular crescent on upper-left/top lobes
            if idx == 1 || idx == 2 {
                ctx.saveGState()
                ctx.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.45))
                ctx.setLineWidth(max(1.0, radius * 0.04))
                ctx.setLineCap(.round)
                ctx.addArc(
                    center: c,
                    radius: lobeRadius * 0.84,
                    startAngle: .pi * 0.28,
                    endAngle: .pi * 0.85,
                    clockwise: false
                )
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        ctx.restoreGState() // end clip

        // Crisp frosted outer perimeter rim tracing the seamless 6-petal contour.
        ctx.saveGState()
        ctx.addPath(cloudPath)
        ctx.setStrokeColor(rgba(0.92, 0.98, 1.0, 0.58))
        ctx.setLineWidth(max(1.0, radius * 0.026))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // 2. Center dark-navy rounded-corner diving dart (matching welcome_2.png).
        if showDart {
            drawCenterDivingDart(in: ctx, center: center, scale: radius * 0.34, colorSpace: colorSpace, workingBoost: workingBoost)
        }

        ctx.restoreGState()
    }

    /// Draws the dark-navy rounded-corner diving dart centered inside the 6-petal Blossom.
    private static func drawCenterDivingDart(
        in ctx: CGContext,
        center: CGPoint,
        scale s: CGFloat,
        colorSpace: CGColorSpace,
        workingBoost: CGFloat
    ) {
        // Rounded triangle/dart pointing slightly down-right (~18 deg) matching welcome_2.png.
        let p0 = CGPoint(x: -0.58 * s, y: 0.72 * s)   // top-left corner (in CG +y up)
        let p1 = CGPoint(x: 0.88 * s, y: -0.14 * s)   // forward diving nose
        let p2 = CGPoint(x: -0.44 * s, y: -0.76 * s)  // bottom-left wing

        let cornerR = s * 0.24
        let dart = CGMutablePath()
        let mid02 = CGPoint(x: (p0.x + p2.x) * 0.5, y: (p0.y + p2.y) * 0.5)
        dart.move(to: mid02)
        dart.addArc(tangent1End: p0, tangent2End: p1, radius: cornerR)
        dart.addArc(tangent1End: p1, tangent2End: p2, radius: cornerR * 0.85)
        dart.addArc(tangent1End: p2, tangent2End: p0, radius: cornerR)
        dart.closeSubpath()

        var xf = CGAffineTransform(translationX: center.x, y: center.y)
        guard let placed = dart.copy(using: &xf) else { return }

        ctx.saveGState()
        // Subtle icy halo behind the dark dart for crisp figure-ground separation
        ctx.setShadow(offset: .zero, blur: s * 0.32, color: rgba(0.45, 0.85, 1.0, 0.45))
        ctx.addPath(placed)
        ctx.setFillColor(rgba(0.035, 0.12, 0.33, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(placed)
        ctx.clip()
        let topCol = rgba(0.05 + 0.05 * workingBoost, 0.17 + 0.10 * workingBoost, 0.42, 0.98)
        let botCol = rgba(0.02, 0.08, 0.24, 0.98)
        if let dartGrad = CGGradient(colorsSpace: colorSpace, colors: [topCol, botCol] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                dartGrad,
                start: CGPoint(x: center.x, y: center.y + s),
                end: CGPoint(x: center.x, y: center.y - s),
                options: []
            )
        }
        ctx.restoreGState()
    }

    /// Renders a premultiplied-alpha RGBA8 `MTLTexture` of the 6-petal Blossom with generous
    /// transparent margins so `DockMotionBlur.metal`'s 21-tap directional shutter blur never clips.
    public static func makeMetalTexture(device: MTLDevice, pixelSize: Int = 256) -> MTLTexture? {
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: pixelSize * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ),
            let data = ctx.data
        else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let side = CGFloat(pixelSize)
        // Leave ~26% transparent padding on all sides for the 21-tap blur streak.
        drawBlossom(
            in: ctx,
            center: CGPoint(x: side * 0.5, y: side * 0.5),
            radius: side * 0.28,
            colorSpace: colorSpace,
            opacity: 1.0,
            voiceBoost: 0.25,
            workingBoost: 0.0,
            showDart: true
        )

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: pixelSize,
            height: pixelSize,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, pixelSize, pixelSize),
            mipmapLevel: 0,
            withBytes: data,
            bytesPerRow: pixelSize * 4
        )
        return texture
    }
}

/// Canonical 3-state Dock slot cavity artwork matching Skydive's `ComposerDockArtwork.Tiles`
/// (`closed`: seated Blossom, `open`: recessed frosted 6-petal cavity, `running`: pulsing cyan/cobalt cavity).
public enum ComposerDockArtwork {
    public enum TileState: String, CaseIterable, Hashable, Sendable {
        case closed
        case open
        case running
    }

    public struct Tiles: @unchecked Sendable {
        public let closed: NSImage
        public let open: NSImage
        public let running: NSImage

        public init(closed: NSImage, open: NSImage, running: NSImage) {
            self.closed = closed
            self.open = open
            self.running = running
        }

        public subscript(tileState: TileState) -> NSImage {
            switch tileState {
            case .closed: return closed
            case .open: return open
            case .running: return running
            }
        }
    }

    @MainActor
    public static func makeTiles(
        side: CGFloat = GlassDockTileController.iconSide,
        pulse: CGFloat = 0.5
    ) -> Tiles {
        Tiles(
            closed: GlassDockTileController.renderIcon(state: .idle, flightState: .seated, pulse: 0, side: side),
            open: GlassDockTileController.renderIcon(state: .idle, flightState: .away, pulse: 0, side: side),
            running: GlassDockTileController.renderIcon(state: .working, flightState: .away, pulse: pulse, side: side)
        )
    }

    public static func makePetalMask(side: CGFloat = GlassDockTileController.iconSide) -> NSImage {
        SixPetalBlossomArtwork.makePetalMaskImage(side: side)
    }
}

/// Renders Skydive's dynamic 3-state Dock artwork (`NSApp.applicationIconImage`):
/// - `closed` (`.seated`): luminous 6-petal icy-cyan cloud Blossom + dark-navy diving dart on a twilight glass squircle.
/// - `open` (`.away` + `.idle`): recessed frosted 6-petal petal-mask cavity showing the Blossom flew out.
/// - `running` (`.away` + `.working`/`.voice`): recessed 6-petal cavity with a living cyan/cobalt inner halo pulse.
@MainActor
public final class GlassDockTileController {
    public enum State: Hashable, Sendable {
        case idle
        case working
        case voice
    }

    private struct CacheKey: Hashable {
        let state: State
        let flight: DockFlightState
    }

    private struct PulseCacheKey: Hashable {
        let state: State
        let flight: DockFlightState
        let bucket: Int
    }

    public private(set) var state: State?
    public private(set) var flightState: DockFlightState = .seated

    private weak var session: DesktopSession?
    private let originalIcon: NSImage?
    private var staticCache: [CacheKey: NSImage] = [:]
    private var pulseCache: [PulseCacheKey: NSImage] = [:]
    private var pulseTimer: Timer?
    private var pulseStart: CFTimeInterval = 0
    private let observedApp = NSRunningApplication.current
    private var activationPolicyObservation: NSKeyValueObservation?

    nonisolated public static let iconSide: CGFloat = 512
    private static let pulsePeriod: Double = 1.5
    private static let pulseBucketCount = 12
    /// Canonical 6-petal cloud Blossom count matching `welcome_2.png`.
    public static let petalCount = SixPetalBlossomArtwork.petalCount

    public init() {
        originalIcon = NSApp?.applicationIconImage
        flightState = DockFlightCoordinator.shared.flightState
        // Retain `observedApp` because `NSRunningApplication.current` returns a transient proxy.
        activationPolicyObservation = observedApp.observe(\.activationPolicy, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshArtwork() }
        }
        trackFlightState()
    }

    deinit {
        activationPolicyObservation?.invalidate()
    }

    /// The Dock tile is only on screen for `.regular` apps; animating it otherwise wastes CPU.
    private var isDockTileVisible: Bool {
        NSApp.activationPolicy() == .regular
    }

    private var shouldAnimatePulse: Bool {
        guard isDockTileVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return false
        }
        switch flightState {
        case .seated:
            return state == .voice
        case .away:
            return state == .working || state == .voice
        case .landing:
            return false
        }
    }

    /// Resolves which of the 3 canonical `ComposerDockArtwork.TileState` visuals corresponds
    /// to a `(state, flightState)` pair.
    public nonisolated static func resolvedTileState(
        state: State,
        flightState: DockFlightState
    ) -> ComposerDockArtwork.TileState {
        switch flightState {
        case .seated, .landing:
            return .closed
        case .away:
            switch state {
            case .idle:
                return .open
            case .working, .voice:
                return .running
            }
        }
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

    public func applyFlightState(_ next: DockFlightState) {
        guard next != flightState else { return }
        flightState = next
        refreshArtwork()
    }

    /// Re-evaluates the artwork for the current state, flight state, and activation policy.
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
            let key = CacheKey(state: state, flight: flightState)
            let image = staticCache[key] ?? Self.renderIcon(state: state, flightState: flightState, pulse: 0.35)
            staticCache[key] = image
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

    private func trackFlightState() {
        let next = withObservationTracking {
            DockFlightCoordinator.shared.flightState
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackFlightState() }
        }
        applyFlightState(next)
    }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
    }

    private func renderPulseFrame() {
        guard let currentState = state, shouldAnimatePulse else {
            refreshArtwork()
            return
        }
        let elapsed = CACurrentMediaTime() - pulseStart
        let phase = CGFloat(elapsed.truncatingRemainder(dividingBy: Self.pulsePeriod) / Self.pulsePeriod)
        let bucket = Int((phase * CGFloat(Self.pulseBucketCount)).rounded(.down)) % Self.pulseBucketCount
        let key = PulseCacheKey(state: currentState, flight: flightState, bucket: bucket)
        let image: NSImage
        if let cached = pulseCache[key] {
            image = cached
        } else {
            let quantizedPhase = CGFloat(bucket) / CGFloat(Self.pulseBucketCount)
            image = Self.renderIcon(state: currentState, flightState: flightState, pulse: quantizedPhase)
            pulseCache[key] = image
        }
        NSApp.applicationIconImage = image
    }

    // MARK: Artwork

    public static func renderIcon(
        state: State,
        flightState: DockFlightState = .seated,
        pulse: CGFloat,
        side: CGFloat = iconSide
    ) -> NSImage {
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
        drawArtwork(in: ctx, side: side, state: state, flightState: flightState, pulse: pulse, colorSpace: colorSpace)

        guard let cgImage = ctx.makeImage() else {
            return NSImage(size: NSSize(width: side, height: side))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: side, height: side))
    }

    private static let cobalt = (r: 53.0 / 255.0, g: 102.0 / 255.0, b: 240.0 / 255.0)

    private static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func drawArtwork(
        in ctx: CGContext,
        side: CGFloat,
        state: State,
        flightState: DockFlightState,
        pulse: CGFloat,
        colorSpace: CGColorSpace
    ) {
        // macOS icon grid: 824/1024 body inside the canvas, continuous-corner squircle.
        let inset = side * 0.0977
        let body = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
        let bodySize = body.width
        let corner = bodySize * 0.225
        let squircle = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)
        let center = CGPoint(x: body.midX, y: body.midY)

        // 1. Elevated drop shadow + luminous twilight-sky squircle matching `generate_app_icon.swift`
        // so the Dock icon never turns dark/grey when Skydive launches or runs.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.03, color: color(0.02, 0.06, 0.20, 0.34))
        ctx.addPath(squircle)
        ctx.setFillColor(color(0.06, 0.10, 0.26))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        if let base = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                color(0.05, 0.09, 0.26),
                color(0.15, 0.25, 0.56),
                color(0.34, 0.46, 0.78)
            ] as CFArray,
            locations: [0.0, 0.56, 1.0]
        ) {
            ctx.drawLinearGradient(base, start: CGPoint(x: center.x, y: body.maxY), end: CGPoint(x: center.x, y: body.minY), options: [])
        }

        // Subtle warm sunset blush near the bottom horizon matching the static .icns icon.
        if let blush = CGGradient(
            colorsSpace: colorSpace,
            colors: [color(0.95, 0.72, 0.60, 0.26), color(0.95, 0.72, 0.60, 0.0)] as CFArray,
            locations: [0, 1]
        ) {
            let blushCenter = CGPoint(x: center.x + bodySize * 0.12, y: body.minY - bodySize * 0.14)
            ctx.drawRadialGradient(blush, startCenter: blushCenter, startRadius: 0, endCenter: blushCenter, endRadius: bodySize * 0.64, options: [])
        }

        // Airy icy-cyan ambient bloom inside the glass squircle.
        let pulseWave = 0.5 + 0.5 * sin(pulse * .pi * 2)
        let bloomScale: CGFloat
        switch (flightState, state) {
        case (.away, .idle):
            bloomScale = 0.78
        case (.away, .working), (.away, .voice):
            bloomScale = 0.92 + 0.18 * pulseWave
        case (.landing, _):
            bloomScale = 0.90
        case (.seated, _):
            bloomScale = 1.0
        }
        let bloomStrength: CGFloat
        let bloomColor: CGColor
        switch state {
        case .idle:
            bloomStrength = 0.50 * bloomScale
            bloomColor = color(0.26, 0.76, 1.0, bloomStrength)
        case .working:
            bloomStrength = 0.68 * bloomScale
            bloomColor = color(0.28, 0.82, 1.0, bloomStrength)
        case .voice:
            bloomStrength = (0.58 + 0.18 * pulseWave) * bloomScale
            bloomColor = color(0.36, 0.90, 1.0, bloomStrength)
        }
        if let bloom = CGGradient(
            colorsSpace: colorSpace,
            colors: [bloomColor, color(0.26, 0.76, 1.0, 0)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawRadialGradient(bloom, startCenter: center, startRadius: 0, endCenter: center, endRadius: bodySize * 0.50, options: [])
        }

        // 2. State rings (when seated or landing).
        if flightState != .away {
            switch state {
            case .idle:
                break
            case .working:
                let r = bodySize * 0.37
                let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: side * 0.05, color: color(cobalt.r, cobalt.g, cobalt.b, 0.95))
                ctx.setStrokeColor(color(cobalt.r, cobalt.g, cobalt.b, 0.92))
                ctx.setLineWidth(side * 0.020)
                ctx.strokeEllipse(in: ringRect)
                ctx.restoreGState()

                ctx.saveGState()
                ctx.setLineCap(.round)
                ctx.setShadow(offset: .zero, blur: side * 0.03, color: color(0.62, 0.84, 1.0, 1))
                ctx.setStrokeColor(color(0.84, 0.94, 1.0, 0.95))
                ctx.setLineWidth(side * 0.013)
                ctx.addArc(center: center, radius: r, startAngle: .pi * 0.15, endAngle: .pi * 0.62, clockwise: false)
                ctx.strokePath()
                ctx.restoreGState()
            case .voice:
                for (index, tint) in [color(0.30, 0.84, 1.0), color(cobalt.r, cobalt.g, cobalt.b)].enumerated() {
                    let p = (pulse + CGFloat(index) * 0.5).truncatingRemainder(dividingBy: 1)
                    let eased = 1 - pow(1 - p, 2.2)
                    let r = bodySize * (0.30 + 0.18 * eased)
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
        }

        // 3. 3-State Dock slot artwork (`closed` / `open` / `running`) + landing transition.
        let slotRadius = bodySize * 0.375
        switch flightState {
        case .away:
            // Keep the Dock icon unmistakably bright icy-cyan & luminous in BOTH open and running states:
            // render the translucent frosted glass recess plus a crisp glowing Blossom silhouette.
            let isRunning = (state == .working || state == .voice)
            SixPetalBlossomArtwork.drawPetalCavity(
                in: ctx,
                center: center,
                radius: slotRadius,
                colorSpace: colorSpace,
                isRunning: isRunning,
                pulse: pulse,
                voiceActive: state == .voice
            )
            SixPetalBlossomArtwork.drawBlossom(
                in: ctx,
                center: center,
                radius: slotRadius * (isRunning ? 0.96 : 0.90),
                colorSpace: colorSpace,
                opacity: isRunning ? 0.94 : 0.78,
                voiceBoost: state == .voice ? 0.92 : 0.28,
                workingBoost: state == .working ? (0.65 + 0.25 * pulseWave) : 0.0,
                showDart: true
            )

        case .landing:
            // Recessed 6-petal slot warming up as the flying Blossom descends back into the Dock.
            SixPetalBlossomArtwork.drawPetalCavity(
                in: ctx,
                center: center,
                radius: slotRadius,
                colorSpace: colorSpace,
                isRunning: true,
                pulse: 0.25,
                voiceActive: state == .voice
            )
            SixPetalBlossomArtwork.drawBlossom(
                in: ctx,
                center: center,
                radius: slotRadius * 0.95,
                colorSpace: colorSpace,
                opacity: 0.88,
                voiceBoost: state == .voice ? 0.75 : 0.20,
                workingBoost: state == .working ? 0.60 : 0.0,
                showDart: true
            )

        case .seated:
            // `closed`: full luminous 6-petal icy-cyan cloud Blossom + bold dark-navy diving dart.
            SixPetalBlossomArtwork.drawBlossom(
                in: ctx,
                center: center,
                radius: slotRadius,
                colorSpace: colorSpace,
                opacity: 1.0,
                voiceBoost: state == .voice ? 0.85 : 0.15,
                workingBoost: state == .working ? 0.75 : 0.0,
                showDart: true
            )
        }

        // 4. Top specular glass sheen + hairline rim.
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

// MARK: - DockMotionBlur.metal Wiring & Real-Time Flight Carrier

/// Uniform buffer matching `MotionBlurUniforms` in `DockMotionBlur.metal`.
public struct MotionBlurUniforms: Sendable, Equatable {
    public var velocity: SIMD2<Float>
    public var shutter: Float
    public var fadeEdges: Float

    public init(velocity: SIMD2<Float> = .zero, shutter: Float = 0.88, fadeEdges: Float = 1.0) {
        self.velocity = velocity
        self.shutter = shutter
        self.fadeEdges = fadeEdges
    }

    /// Converts screen-space velocity (pt/s, AppKit y-up) into normalized UV displacement for
    /// `DockMotionBlur.metal`'s 21-tap directional Gaussian shutter blur.
    public static func from(
        screenVelocity: CGVector,
        carrierSize: CGSize,
        shutterInterval: Float = 1.0 / 28.0,
        shutter: Float = 0.88,
        fadeEdges: Float = 1.0
    ) -> MotionBlurUniforms {
        let width = max(Float(carrierSize.width), 1)
        let height = max(Float(carrierSize.height), 1)
        var uvVel = SIMD2<Float>(
            Float(screenVelocity.dx) * shutterInterval / width,
            -Float(screenVelocity.dy) * shutterInterval / height
        )
        let mag = simd_length(uvVel)
        let maxDisplacement: Float = 0.36
        if mag > maxDisplacement, mag > 1e-6 {
            uvVel *= (maxDisplacement / mag)
        }
        return MotionBlurUniforms(velocity: uvVel, shutter: shutter, fadeEdges: fadeEdges)
    }
}

/// Loads and compiles `DockMotionBlur.metal` from `Bundle.module`.
public enum DockMotionBlurShaderLoader {
    public enum LoaderError: Error, LocalizedError {
        case resourceNotFound
        case missingFunctions

        public var errorDescription: String? {
            switch self {
            case .resourceNotFound: return "DockMotionBlur.metal was not found in Bundle.module."
            case .missingFunctions: return "dockMotionBlurVertex or dockMotionBlurFragment missing from compiled library."
            }
        }
    }

    public static func shaderURL() -> URL? {
        Bundle.module.url(forResource: "DockMotionBlur", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "DockMotionBlur", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "DockMotionBlur", withExtension: "metal")
    }

    public static func loadSource() throws -> String {
        guard let url = shaderURL() else {
            throw LoaderError.resourceNotFound
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        let source = try loadSource()
        return try device.makeLibrary(source: source, options: nil)
    }

    public static func makeRenderPipeline(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws -> MTLRenderPipelineState {
        let library = try makeLibrary(device: device)
        guard
            let vertexFn = library.makeFunction(name: "dockMotionBlurVertex"),
            let fragmentFn = library.makeFunction(name: "dockMotionBlurFragment")
        else {
            throw LoaderError.missingFunctions
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// Real-time `MTKView` driving `DockMotionBlur.metal` (`dockMotionBlurVertex` + `dockMotionBlurFragment`)
/// over an uploaded 6-petal icy-cyan cloud Blossom `MTLTexture` during Dock-to-screen flights.
@MainActor
public final class DockMotionBlurMetalView: MTKView, MTKViewDelegate {
    public var uniforms = MotionBlurUniforms()
    /// Normalized scale (0.35…1.0) applied to the centered Metal viewport so the flying Blossom
    /// smoothly interpolates between Dock tile size and Launcher Blossom size.
    public var blossomScale: CGFloat = 1.0
    /// Optional per-frame hook invoked right before encoding, keeping window position and GPU
    /// velocity uniforms synchronized at display refresh rate.
    public var onBeforeDraw: (() -> Void)?

    public var isPipelineReady: Bool {
        pipelineState != nil && blossomTexture != nil
    }

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var blossomTexture: MTLTexture?

    public override init(frame frameRect: NSRect, device: MTLDevice?) {
        let mtlDevice = device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
    }

    public required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configureMetal()
    }

    private func configureMetal() {
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        framebufferOnly = true
        preferredFramesPerSecond = 120
        enableSetNeedsDisplay = false
        isPaused = true
        delegate = self

        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        pipelineState = try? DockMotionBlurShaderLoader.makeRenderPipeline(device: device, pixelFormat: colorPixelFormat)
        blossomTexture = SixPetalBlossomArtwork.makeMetalTexture(device: device, pixelSize: 256)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        onBeforeDraw?()

        guard
            let pipelineState,
            let blossomTexture,
            let commandQueue,
            let drawable = currentDrawable,
            let passDescriptor = currentRenderPassDescriptor,
            let cmdBuf = commandQueue.makeCommandBuffer(),
            let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDescriptor)
        else {
            return
        }

        let clampedScale = Double(max(0.25, min(1.15, blossomScale)))
        let pxSize = drawableSize
        guard pxSize.width > 1, pxSize.height > 1 else {
            encoder.endEncoding()
            return
        }
        let vw = pxSize.width * clampedScale
        let vh = pxSize.height * clampedScale
        encoder.setViewport(MTLViewport(
            originX: (pxSize.width - vw) * 0.5,
            originY: (pxSize.height - vh) * 0.5,
            width: vw,
            height: vh,
            znear: 0,
            zfar: 1
        ))

        var u = uniforms
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&u, length: MemoryLayout<MotionBlurUniforms>.stride, index: 0)
        encoder.setFragmentTexture(blossomTexture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

// MARK: - Dock Anchor & Flight Trajectory

public enum DockEdge: String, Sendable, Equatable {
    case bottom
    case left
    case right
}

public struct DockAnchorResolution: Sendable, Equatable {
    public let tileRect: CGRect
    public let edge: DockEdge
    public let isLiveAXTile: Bool

    public init(tileRect: CGRect, edge: DockEdge, isLiveAXTile: Bool) {
        self.tileRect = tileRect
        self.edge = edge
        self.isLiveAXTile = isLiveAXTile
    }
}

/// Resolves the Dock edge and Skydive's real Dock tile screen `CGRect` via Accessibility,
/// with a graceful screen-edge fallback when AX isn't granted or Skydive runs in `.accessory` mode.
@MainActor
public enum ComposerDockAnchor {
    /// Converts a CoreGraphics / Accessibility top-left-origin rectangle to AppKit bottom-left
    /// screen coordinates anchored to the primary display height.
    public nonisolated static func axRectToAppKit(_ axRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: axRect.origin.x,
            y: primaryScreenHeight - axRect.origin.y - axRect.size.height,
            width: axRect.size.width,
            height: axRect.size.height
        )
    }

    public static func detectDockEdge(on screen: NSScreen? = nil) -> DockEdge {
        if let raw = UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation")?.lowercased(),
           let parsed = DockEdge(rawValue: raw) {
            return parsed
        }
        guard let target = screen ?? NSScreen.screens.first ?? NSScreen.main else {
            return .bottom
        }
        let frame = target.frame
        let visible = target.visibleFrame
        if visible.minX - frame.minX > 8 { return .left }
        if frame.maxX - visible.maxX > 8 { return .right }
        return .bottom
    }

    public static func fallbackTileRect(edge: DockEdge, on screen: NSScreen? = nil) -> CGRect {
        let target = screen ?? NSScreen.main ?? NSScreen.screens.first
        let frame = target?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let side: CGFloat = 64
        switch edge {
        case .bottom:
            return CGRect(x: frame.midX - side / 2, y: frame.minY + 12, width: side, height: side)
        case .left:
            return CGRect(x: frame.minX + 12, y: frame.midY - side / 2, width: side, height: side)
        case .right:
            return CGRect(x: frame.maxX - side - 12, y: frame.midY - side / 2, width: side, height: side)
        }
    }

    /// Locates Skydive's Dock tile in AppKit screen coordinates.
    public static func resolve(appName: String = "Skydive", on screen: NSScreen? = nil) -> DockAnchorResolution {
        let edge = detectDockEdge(on: screen)
        guard
            NSApp?.activationPolicy() == .regular,
            AXIsProcessTrusted(),
            let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else {
            return DockAnchorResolution(
                tileRect: fallbackTileRect(edge: edge, on: screen),
                edge: edge,
                isLiveAXTile: false
            )
        }

        let dockElement = AXUIElementCreateApplication(dockApp.processIdentifier)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        let bundleName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? appName

        if let axRect = findDockItemRect(
            in: dockElement,
            matchingNames: [appName, bundleName],
            matchingURL: bundleURL
        ) {
            let appKitRect = axRectToAppKit(axRect, primaryScreenHeight: primaryHeight)
            return DockAnchorResolution(tileRect: appKitRect, edge: edge, isLiveAXTile: true)
        }

        return DockAnchorResolution(
            tileRect: fallbackTileRect(edge: edge, on: screen),
            edge: edge,
            isLiveAXTile: false
        )
    }

    /// Computes the Launcher panel's Blossom/capsule target rect in AppKit screen coordinates.
    public static func launcherBlossomTargetRect(
        session: DesktopSession,
        anchor: ComposerPlacementAnchor = .stored,
        on screen: NSScreen? = nil
    ) -> CGRect {
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)
        let panelWidth: CGFloat = 520
        let contentInset: CGFloat = 36
        let originX = anchor.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset)
        let midX = originX + panelWidth * 0.5
        let topEdge = visible.maxY - CGFloat(session.preferences.composerTopOffset)
        let side: CGFloat = 84
        return CGRect(x: midX - side * 0.5, y: topEdge - side * 0.72, width: side, height: side)
    }

    private static func findDockItemRect(
        in root: AXUIElement,
        matchingNames names: [String],
        matchingURL targetURL: URL
    ) -> CGRect? {
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var visited = 0
        let maxNodes = 400

        while !queue.isEmpty && visited < maxNodes {
            let (element, depth) = queue.removeFirst()
            visited += 1

            let role = copyStringAttribute(element, kAXRoleAttribute)
            let subrole = copyStringAttribute(element, kAXSubroleAttribute)
            if role == "AXDockItem" || subrole == "AXApplicationDockItem" {
                let title = copyStringAttribute(element, kAXTitleAttribute)
                let url = copyURLAttribute(element, kAXURLAttribute)?.standardizedFileURL
                let nameMatch = title.map { candidate in
                    names.contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
                } ?? false
                let urlMatch = (url != nil && url == targetURL)
                if nameMatch || urlMatch {
                    if let pos = copyPointAttribute(element, kAXPositionAttribute),
                       let size = copySizeAttribute(element, kAXSizeAttribute),
                       size.width > 8, size.height > 8 {
                        return CGRect(origin: pos, size: size)
                    }
                }
            }

            guard depth < 4 else { continue }
            var rawChildren: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &rawChildren) == .success,
               let children = rawChildren as? [AXUIElement] {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private static func copyStringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyURLAttribute(_ element: AXUIElement, _ attr: String) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
        if let url = value as? URL { return url }
        if let str = value as? String { return URL(string: str) }
        return nil
    }

    private static func copyPointAttribute(_ element: AXUIElement, _ attr: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeBitCast(ref, to: AXValue.self)
        guard AXValueGetType(axVal) == .cgPoint else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &pt) ? pt : nil
    }

    private static func copySizeAttribute(_ element: AXUIElement, _ attr: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeBitCast(ref, to: AXValue.self)
        guard AXValueGetType(axVal) == .cgSize else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &size) ? size : nil
    }
}

/// Pure spring-eased arc trajectory for Dock-to-screen and screen-to-Dock Blossom flights.
public struct DockFlightTrajectory: Sendable {
    public struct Sample: Sendable {
        public let center: CGPoint
        public let blossomSize: CGFloat
        public let velocity: CGVector
        public let progress: Double
        public let finished: Bool
    }

    public let startCenter: CGPoint
    public let endCenter: CGPoint
    public let startSize: CGFloat
    public let endSize: CGFloat
    public let duration: CFTimeInterval
    public let arcLift: CGFloat

    public init(from startRect: CGRect, to endRect: CGRect, duration: CFTimeInterval) {
        self.startCenter = CGPoint(x: startRect.midX, y: startRect.midY)
        self.endCenter = CGPoint(x: endRect.midX, y: endRect.midY)
        self.startSize = max(44, min(startRect.width, startRect.height))
        self.endSize = max(44, min(endRect.width, endRect.height))
        self.duration = max(0.12, duration)

        let dx = endCenter.x - startCenter.x
        let dy = endCenter.y - startCenter.y
        let dist = hypot(dx, dy)
        // Subtle lateral curve scaled by chord length so flights look buoyant rather than linear.
        let sign: CGFloat = dx >= 0 ? -1 : 1
        self.arcLift = sign * min(46, dist * 0.065)
    }

    public func sample(elapsed: CFTimeInterval, previousCenter: CGPoint, dt: CGFloat) -> Sample {
        let rawT = max(0.0, min(1.0, elapsed / duration))
        // Spring-eased curve: brisk launch, smooth deceleration with crisp settle.
        let power = 3.1
        let oneMinusT = max(0.0, 1.0 - rawT)
        let eased = 1.0 - pow(oneMinusT, power)
        let arc = sin(.pi * rawT) * Double(arcLift)

        let dx = endCenter.x - startCenter.x
        let dy = endCenter.y - startCenter.y
        let len = max(1, hypot(dx, dy))
        let perpX = -dy / len
        let perpY = dx / len

        let center = CGPoint(
            x: startCenter.x + dx * CGFloat(eased) + perpX * CGFloat(arc),
            y: startCenter.y + dy * CGFloat(eased) + perpY * CGFloat(arc)
        )
        let blossomSize = startSize + (endSize - startSize) * CGFloat(eased)

        // Exact analytic tangent velocity along the curved arc (eliminates frame-drop jitter
        // and delivers crisp directional motion blur streaks from launch through deceleration).
        let velocity: CGVector
        if rawT >= 1.0 {
            velocity = .zero
        } else {
            let dEasedDt = power * pow(oneMinusT, power - 1.0) / duration
            let dArcDt = (.pi * cos(.pi * rawT) * Double(arcLift)) / duration
            velocity = CGVector(
                dx: dx * CGFloat(dEasedDt) + perpX * CGFloat(dArcDt),
                dy: dy * CGFloat(dEasedDt) + perpY * CGFloat(dArcDt)
            )
        }
        _ = previousCenter
        _ = dt
        return Sample(
            center: center,
            blossomSize: blossomSize,
            velocity: velocity,
            progress: rawT,
            finished: rawT >= 1.0
        )
    }
}

/// Transparent borderless `NSPanel` hosting `DockMotionBlurMetalView` that flies the 6-petal
/// Blossom along a spring-eased arc between the macOS Dock tile and `LauncherPanel` at 60–120fps,
/// feeding instantaneous velocity into `DockMotionBlur.metal` for real directional shutter blur.
@MainActor
public final class DockFlightCarrierPanel {
    public static let shared = DockFlightCarrierPanel()

    private static let carrierSide: CGFloat = 208
    private static let blossomTextureFillFraction: CGFloat = 0.56

    private var panel: NSPanel?
    private var metalView: DockMotionBlurMetalView?
    private var trajectory: DockFlightTrajectory?
    private var flightStartTime: CFTimeInterval = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var lastCenter: CGPoint = .zero
    private var arrivalDockState: DockFlightState?
    private var completion: (@MainActor () -> Void)?
    private var flightGeneration: Int = 0

    public var isFlying: Bool { trajectory != nil }

    private init() {}

    public func flyTakeoff(
        from dockRect: CGRect,
        to launcherRect: CGRect,
        onArrival: @escaping @MainActor () -> Void
    ) {
        DockFlightCoordinator.shared.setState(.away)
        startFlight(
            from: dockRect,
            to: launcherRect,
            duration: 0.34,
            arrivalState: .away,
            onArrival: onArrival
        )
    }

    public func flyLanding(
        from launcherRect: CGRect,
        to dockRect: CGRect,
        onArrival: @escaping @MainActor () -> Void
    ) {
        DockFlightCoordinator.shared.setState(.landing)
        startFlight(
            from: launcherRect,
            to: dockRect,
            duration: 0.30,
            arrivalState: .seated,
            onArrival: onArrival
        )
    }

    public func cancelFlight() {
        flightGeneration &+= 1
        trajectory = nil
        arrivalDockState = nil
        completion = nil
        metalView?.isPaused = true
        metalView?.uniforms = MotionBlurUniforms(velocity: .zero, shutter: 0, fadeEdges: 0)
        panel?.orderOut(nil)
    }

    private func startFlight(
        from startRect: CGRect,
        to endRect: CGRect,
        duration: CFTimeInterval,
        arrivalState: DockFlightState,
        onArrival: @escaping @MainActor () -> Void
    ) {
        cancelFlight()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            DockFlightCoordinator.shared.setState(arrivalState)
            onArrival()
            return
        }

        ensurePanel()
        guard let panel, let metalView else {
            DockFlightCoordinator.shared.setState(arrivalState)
            onArrival()
            return
        }

        let traj = DockFlightTrajectory(from: startRect, to: endRect, duration: duration)
        let now = CACurrentMediaTime()
        trajectory = traj
        flightStartTime = now
        lastFrameTime = now
        lastCenter = traj.startCenter
        arrivalDockState = arrivalState
        completion = onArrival
        flightGeneration &+= 1
        let gen = flightGeneration

        positionCarrier(centeredAt: traj.startCenter, blossomSize: traj.startSize)
        // Seed the opening frame with initial launch velocity so takeoff streaks cleanly on frame 1.
        let initialSample = traj.sample(elapsed: 0, previousCenter: traj.startCenter, dt: 1.0 / 120.0)
        let initialQuadSide = max(64, Self.carrierSide * metalView.blossomScale)
        metalView.uniforms = MotionBlurUniforms.from(
            screenVelocity: initialSample.velocity,
            carrierSize: CGSize(width: initialQuadSide, height: initialQuadSide),
            shutterInterval: 1.0 / 22.0,
            shutter: 0.72,
            fadeEdges: 1.0
        )
        metalView.onBeforeDraw = { [weak self] in
            self?.stepFlight(expectedGeneration: gen)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        metalView.isPaused = false

        // Safety watchdog: if Metal display-link draw ticks are ever deferred (e.g. occluded display
        // or display sleep wake), guarantee `onArrival` still fires promptly so LauncherPanel never hangs hidden.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.22) { [weak self] in
            guard let self, self.flightGeneration == gen, self.trajectory != nil else { return }
            let finalState = self.arrivalDockState
            let arrival = self.completion
            self.cancelFlight()
            if let finalState {
                DockFlightCoordinator.shared.setState(finalState)
            }
            arrival?()
        }
    }

    private func stepFlight(expectedGeneration: Int) {
        guard expectedGeneration == flightGeneration, let traj = trajectory, let metalView else { return }

        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.05, max(0.001, now - lastFrameTime)))
        lastFrameTime = now

        let sample = traj.sample(elapsed: now - flightStartTime, previousCenter: lastCenter, dt: dt)
        lastCenter = sample.center

        positionCarrier(centeredAt: sample.center, blossomSize: sample.blossomSize)
        // Smooth shutter envelope: crisp ramp-in on launch, rich streak through mid-arc,
        // and clean taper over the final 24% so the Blossom lands razor-sharp.
        let launchRamp = Float(min(1.0, 0.55 + sample.progress / 0.08 * 0.45))
        let settleFade = Float(max(0.0, min(1.0, (1.0 - sample.progress) / 0.24)))
        let effectiveQuadSide = max(64, Self.carrierSide * metalView.blossomScale)
        metalView.uniforms = MotionBlurUniforms.from(
            screenVelocity: sample.velocity,
            carrierSize: CGSize(width: effectiveQuadSide, height: effectiveQuadSide),
            shutterInterval: 1.0 / 22.0,
            shutter: 0.96 * launchRamp * settleFade,
            fadeEdges: 1.0
        )

        if sample.finished {
            let finalState = arrivalDockState
            let arrival = completion
            cancelFlight()
            if let finalState {
                DockFlightCoordinator.shared.setState(finalState)
            }
            arrival?()
        }
    }

    private func positionCarrier(centeredAt center: CGPoint, blossomSize: CGFloat) {
        guard let panel, let metalView else { return }
        let origin = CGPoint(x: center.x - Self.carrierSide * 0.5, y: center.y - Self.carrierSide * 0.5)
        panel.setFrameOrigin(origin)
        let visualDiameterInFullQuad = Self.carrierSide * Self.blossomTextureFillFraction
        metalView.blossomScale = max(0.35, min(1.15, blossomSize / max(1, visualDiameterInFullQuad)))
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: Self.carrierSide, height: Self.carrierSide)
        let win = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false

        let view = DockMotionBlurMetalView(frame: NSRect(origin: .zero, size: rect.size))
        view.autoresizingMask = [.width, .height]
        win.contentView = view

        self.panel = win
        self.metalView = view
    }
}

// MARK: - SubmittedInk.metal Wiring & GPU Dissolve Sweep (`SubmitMotion`)

/// Uniform buffer matching `SubmittedInkUniforms` in `SubmittedInk.metal`.
public struct SubmittedInkUniforms: Sendable, Equatable {
    public var time: Float
    public var _pad0: Float = 0
    public var center: SIMD2<Float>
    public var rightExtent: Float
    public var sourceHeight: Float
    public var headerHeight: Float
    public var widthScale: Float
    public var layout: SIMD3<Float>

    public init(
        time: Float = 0,
        center: SIMD2<Float> = SIMD2<Float>(0.5, 0.24),
        rightExtent: Float = 0.75,
        sourceHeight: Float = 42,
        headerHeight: Float = 32,
        widthScale: Float = 0.62,
        layout: SIMD3<Float> = SIMD3<Float>(340, 42, 21)
    ) {
        self.time = time
        self.center = center
        self.rightExtent = rightExtent
        self.sourceHeight = sourceHeight
        self.headerHeight = headerHeight
        self.widthScale = widthScale
        self.layout = layout
    }
}

/// Loads and compiles `SubmittedInk.metal` from `Bundle.module`.
public enum SubmittedInkShaderLoader {
    public enum LoaderError: Error, LocalizedError {
        case resourceNotFound
        case missingFunctions

        public var errorDescription: String? {
            switch self {
            case .resourceNotFound: return "SubmittedInk.metal was not found in Bundle.module."
            case .missingFunctions: return "submittedInkVertex or submittedInkFragment missing from compiled library."
            }
        }
    }

    public static func shaderURL() -> URL? {
        Bundle.module.url(forResource: "SubmittedInk", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "SubmittedInk", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "SubmittedInk", withExtension: "metal")
    }

    public static func loadSource() throws -> String {
        guard let url = shaderURL() else {
            throw LoaderError.resourceNotFound
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        let source = try loadSource()
        return try device.makeLibrary(source: source, options: nil)
    }

    public static func makeRenderPipeline(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws -> MTLRenderPipelineState {
        let library = try makeLibrary(device: device)
        guard
            let vertexFn = library.makeFunction(name: "submittedInkVertex"),
            let fragmentFn = library.makeFunction(name: "submittedInkFragment")
        else {
            throw LoaderError.missingFunctions
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// Real-time `MTKView` driving `SubmittedInk.metal` (`submittedInkVertex` + `submittedInkFragment`)
/// over a rasterized snapshot of the submitted prompt string when the user presses Return.
@MainActor
public final class SubmittedInkMetalView: MTKView, MTKViewDelegate {
    public var uniforms = SubmittedInkUniforms()

    public var isPipelineReady: Bool {
        pipelineState != nil
    }

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var sourceTexture: MTLTexture?
    private var animationStartTime: CFTimeInterval = 0
    private var animationDuration: CFTimeInterval = 0.42
    private var isPlaying = false

    public override init(frame frameRect: NSRect, device: MTLDevice?) {
        let mtlDevice = device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
    }

    public required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configureMetal()
    }

    private func configureMetal() {
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        framebufferOnly = true
        preferredFramesPerSecond = 120
        enableSetNeedsDisplay = false
        isPaused = true
        isHidden = true
        delegate = self

        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        pipelineState = try? SubmittedInkShaderLoader.makeRenderPipeline(device: device, pixelFormat: colorPixelFormat)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public func playDissolve(text: String, duration: CFTimeInterval = 0.42) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !trimmed.isEmpty,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            let device,
            pipelineState != nil,
            bounds.width > 8,
            bounds.height > 8
        else {
            stopDissolve()
            return
        }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        guard let (tex, rightExtent) = makePromptTexture(device: device, text: trimmed, size: bounds.size, scale: scale) else {
            stopDissolve()
            return
        }

        sourceTexture = tex
        animationDuration = max(0.18, duration)
        animationStartTime = CACurrentMediaTime()
        uniforms = SubmittedInkUniforms(
            time: 0,
            center: SIMD2<Float>(0.5, 0.24),
            rightExtent: rightExtent,
            sourceHeight: Float(bounds.height),
            headerHeight: 32.0,
            widthScale: 0.62,
            layout: SIMD3<Float>(Float(bounds.width), Float(bounds.height), Float(bounds.height * 0.5))
        )
        isPlaying = true
        isHidden = false
        isPaused = false
    }

    public func stopDissolve() {
        isPlaying = false
        isPaused = true
        isHidden = true
        sourceTexture = nil
    }

    private func makePromptTexture(
        device: MTLDevice,
        text: String,
        size: CGSize,
        scale: CGFloat
    ) -> (MTLTexture, Float)? {
        let pxW = max(16, Int(ceil(size.width * scale)))
        let pxH = max(16, Int(ceil(size.height * scale)))
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: pxW * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ),
            let data = ctx.data
        else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.scaleBy(x: scale, y: scale)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrStr.size()
        let drawRect = CGRect(
            x: 20,
            y: max(4, (size.height - min(size.height - 8, textSize.height)) * 0.5),
            width: max(40, size.width - 68),
            height: min(size.height - 8, max(20, textSize.height))
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        attrStr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: pxW,
            height: pxH,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, pxW, pxH),
            mipmapLevel: 0,
            withBytes: data,
            bytesPerRow: pxW * 4
        )

        let rightExtent = Float(min(1.0, max(0.18, (20.0 + min(drawRect.width, textSize.width)) / max(1.0, size.width))))
        return (texture, rightExtent)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard isPlaying else { return }
        let elapsed = CACurrentMediaTime() - animationStartTime
        let progress = Float(max(0.0, min(1.0, elapsed / animationDuration)))
        uniforms.time = progress

        guard
            let pipelineState,
            let sourceTexture,
            let commandQueue,
            let drawable = currentDrawable,
            let passDescriptor = currentRenderPassDescriptor,
            let cmdBuf = commandQueue.makeCommandBuffer(),
            let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDescriptor)
        else {
            stopDissolve()
            return
        }

        var u = uniforms
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SubmittedInkUniforms>.stride, index: 0)
        encoder.setFragmentTexture(sourceTexture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()

        if progress >= 1.0 {
            stopDissolve()
        }
    }
}

/// SwiftUI bridge hosting `SubmittedInkMetalView` over the composer capsule.
struct SubmittedInkOverlayView: NSViewRepresentable {
    var text: String
    var trigger: Int

    final class Coordinator {
        var lastTrigger: Int = 0
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SubmittedInkMetalView {
        SubmittedInkMetalView()
    }

    func updateNSView(_ nsView: SubmittedInkMetalView, context: Context) {
        if trigger != context.coordinator.lastTrigger {
            context.coordinator.lastTrigger = trigger
            nsView.playDissolve(text: text)
        }
    }
}

// MARK: - Dock Swipe-Up Gesture (`ComposerDockSwipe`)

/// Lightweight trackpad swipe-up monitor near the macOS Dock edge when Skydive is docked and
/// the Composer is hidden. Uses `.scrollWheel` events only (requires zero extra privacy permissions)
/// and automatically tears down monitors on `stop()` / `deinit`.
@MainActor
public final class ComposerDockSwipeMonitor {
    private let isComposerVisible: () -> Bool
    private let onSwipeUpLaunch: () -> Void

    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var localMonitor: Any?

    private var accumulatedInwardDelta: CGFloat = 0
    private var lastEventTime: CFTimeInterval = 0
    private var lastTriggerTime: CFTimeInterval = 0

    private let triggerThreshold: CGFloat = 42
    private let gestureTimeout: CFTimeInterval = 0.45
    private let cooldownSeconds: CFTimeInterval = 0.80

    public init(
        isComposerVisible: @escaping () -> Bool,
        onSwipeUpLaunch: @escaping () -> Void
    ) {
        self.isComposerVisible = isComposerVisible
        self.onSwipeUpLaunch = onSwipeUpLaunch
    }

    deinit {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    public func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            Task { @MainActor in
                self?.handleScrollWheel(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            Task { @MainActor in
                self?.handleScrollWheel(event)
            }
            return event
        }
    }

    public func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        accumulatedInwardDelta = 0
    }

    private func handleScrollWheel(_ event: NSEvent) {
        guard NSApp?.activationPolicy() == .regular else { return }
        guard !isComposerVisible() else {
            accumulatedInwardDelta = 0
            return
        }
        guard event.hasPreciseScrollingDeltas, event.momentumPhase == [] else { return }

        let now = CACurrentMediaTime()
        if now - lastTriggerTime < cooldownSeconds {
            return
        }

        if event.phase == .ended || event.phase == .cancelled {
            accumulatedInwardDelta = 0
            return
        }

        if event.phase == .began || now - lastEventTime > gestureTimeout {
            accumulatedInwardDelta = 0
        }
        lastEventTime = now

        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            return
        }

        let anchor = ComposerDockAnchor.resolve(on: screen)
        guard isPointerInDockLaunchZone(mouse, anchor: anchor, screen: screen) else {
            return
        }

        let inwardDelta = inwardSwipeDelta(for: event, edge: anchor.edge)
        guard inwardDelta > 0 else {
            if inwardDelta < -8 {
                accumulatedInwardDelta = 0
            }
            return
        }

        accumulatedInwardDelta += inwardDelta
        if accumulatedInwardDelta >= triggerThreshold {
            accumulatedInwardDelta = 0
            lastTriggerTime = now
            onSwipeUpLaunch()
        }
    }

    private func isPointerInDockLaunchZone(_ point: CGPoint, anchor: DockAnchorResolution, screen: NSScreen) -> Bool {
        if anchor.isLiveAXTile {
            let expanded = anchor.tileRect.insetBy(dx: -28, dy: -32)
            return expanded.contains(point)
        }
        let frame = screen.frame
        let edgeBand: CGFloat = 96
        switch anchor.edge {
        case .bottom:
            return point.y <= frame.minY + edgeBand
        case .left:
            return point.x <= frame.minX + edgeBand
        case .right:
            return point.x >= frame.maxX - edgeBand
        }
    }

    private func inwardSwipeDelta(for event: NSEvent, edge: DockEdge) -> CGFloat {
        switch edge {
        case .bottom:
            // Convert scrollingDeltaY into physical upward finger travel regardless of Natural Scrolling.
            return event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        case .left:
            return event.isDirectionInvertedFromDevice ? -event.scrollingDeltaX : event.scrollingDeltaX
        case .right:
            return event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        }
    }
}

