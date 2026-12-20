import AppKit
import Metal
import QuartzCore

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
