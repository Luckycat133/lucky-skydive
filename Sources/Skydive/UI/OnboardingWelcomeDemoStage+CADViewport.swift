import SwiftUI

// MARK: - Vector CAD Viewport Renderer (Cube, Wireframe Morph, Sculpted Prop Plane, XYZ Gizmo)

struct CADViewportVectorCanvas: View {
    let snapshot: WelcomeDemoSnapshot

    var body: some View {
        Canvas { ctx, size in
            // 1. Subtle CAD floor horizon line
            let horizonY = size.height * 0.76
            var horizon = Path()
            horizon.move(to: CGPoint(x: 0, y: horizonY))
            horizon.addLine(to: CGPoint(x: size.width, y: horizonY))
            ctx.stroke(horizon, with: .color(Color.white.opacity(0.11)), lineWidth: 0.8)

            // 2. Top-right 3D XYZ coordinate gizmo (Phases 0 & 1 / 2a)
            if snapshot.showXYZBadge {
                let gizmoOrigin = CGPoint(x: size.width - 56, y: 27)
                drawXYZGizmo(in: &ctx, origin: gizmoOrigin)
            }

            let center = CGPoint(x: size.width * 0.50, y: size.height * 0.49)

            // 3. Orange isometric wireframe cube (Phase 0 & early Phase 1)
            if snapshot.cubeOpacity > 0.01 {
                drawWireframeCube(
                    in: &ctx,
                    center: CGPoint(x: center.x, y: center.y + 4),
                    radius: min(size.width, size.height) * 0.145,
                    yaw: snapshot.cubeYaw,
                    opacity: snapshot.cubeOpacity
                )
            }

            // 4. Orange wireframe prop plane extrusion (mid Phase 1)
            if snapshot.wireframePlaneProgress > 0.01 {
                drawWireframePropPlane(
                    in: &ctx,
                    center: center,
                    scale: min(size.width / 355.0, size.height / 185.0),
                    progress: snapshot.wireframePlaneProgress
                )
            }

            // 5. Airspeed slipstream lines during Phase 3 flight
            if snapshot.slipstreamOpacity > 0.01 {
                drawFlightSlipstreams(
                    in: &ctx,
                    center: CGPoint(
                        x: center.x + snapshot.planeOffset.width * size.width,
                        y: center.y + snapshot.planeOffset.height * size.height
                    ),
                    time: snapshot.time,
                    opacity: snapshot.slipstreamOpacity
                )
            }

            // 6. Sculpted blue/white/yellow Prop Plane (Phases 1b, 2 & 3)
            if snapshot.solidPlaneOpacity > 0.01 {
                let scale = min(size.width / 350.0, size.height / 182.0)
                let planeCenter = CGPoint(
                    x: center.x + snapshot.planeOffset.width * size.width,
                    y: center.y + snapshot.planeOffset.height * size.height
                )
                drawPropPlane(
                    in: &ctx,
                    center: planeCenter,
                    scale: scale,
                    opacity: snapshot.solidPlaneOpacity,
                    doorOpen: snapshot.doorOpenProgress,
                    goldShimmer: snapshot.goldShimmer,
                    pitchDegrees: snapshot.planePitchDegrees,
                    bank: snapshot.planeBank,
                    propAngle: snapshot.propSpinAngle,
                    propBlur: snapshot.propBlurAmount
                )
            }
        }
    }

    private func drawXYZGizmo(in ctx: inout GraphicsContext, origin: CGPoint) {
        let zEnd = CGPoint(x: origin.x, y: origin.y - 16)
        let xEnd = CGPoint(x: origin.x + 17, y: origin.y)
        let yEnd = CGPoint(x: origin.x - 5.5, y: origin.y + 4.5)

        let axes: [(CGPoint, Color)] = [
            (zEnd, Color(red: 0.14, green: 0.56, blue: 1.0)),
            (xEnd, Color(red: 1.0, green: 0.27, blue: 0.24)),
            (yEnd, Color(red: 0.20, green: 0.84, blue: 0.36))
        ]
        for (end, color) in axes {
            var line = Path()
            line.move(to: origin)
            line.addLine(to: end)
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
            let dot = CGRect(x: end.x - 3.3, y: end.y - 3.3, width: 6.6, height: 6.6)
            ctx.fill(Path(ellipseIn: dot), with: .color(color))
        }
    }

    private func drawWireframeCube(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        yaw: Double,
        opacity: Double
    ) {
        let pitch = 0.615 // classic ~35.26 deg isometric elevation
        let cy = cos(yaw)
        let sy = sin(yaw)
        let cp = cos(pitch)
        let sp = sin(pitch)

        let vertices: [(Double, Double, Double)] = [
            (-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1),
            (-1, -1, 1),  (1, -1, 1),  (1, 1, 1),  (-1, 1, 1)
        ]

        let projected: [(point: CGPoint, z: Double)] = vertices.map { (vx, vy, vz) in
            let rx = vx * cy - vz * sy
            let rz = vx * sy + vz * cy
            let ry = vy * cp - rz * sp
            let depth = vy * sp + rz * cp
            return (
                CGPoint(x: center.x + CGFloat(rx) * radius * 0.76, y: center.y - CGFloat(ry) * radius * 0.76),
                depth
            )
        }

        let edges: [(Int, Int)] = [
            (0, 1), (1, 2), (2, 3), (3, 0),
            (4, 5), (5, 6), (6, 7), (7, 4),
            (0, 4), (1, 5), (2, 6), (3, 7)
        ]

        let orange = Color(red: 1.0, green: 0.54, blue: 0.14)
        for (a, b) in edges {
            let avgDepth = (projected[a].z + projected[b].z) * 0.5
            let edgeAlpha = (avgDepth > -0.15 ? 0.96 : 0.34) * opacity
            var p = Path()
            p.move(to: projected[a].point)
            p.addLine(to: projected[b].point)
            ctx.stroke(
                p,
                with: .color(orange.opacity(edgeAlpha)),
                style: StrokeStyle(lineWidth: avgDepth > -0.15 ? 1.85 : 1.15, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func drawWireframePropPlane(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        scale: CGFloat,
        progress: Double
    ) {
        let orange = Color(red: 1.0, green: 0.58, blue: 0.18)
        let s = scale * CGFloat(0.74 + 0.26 * progress)

        ctx.drawLayer { layer in
            layer.translateBy(x: center.x, y: center.y)
            layer.scaleBy(x: s, y: s)

            let hull = fuselageSilhouettePath()
            let tail = tailFinPath()
            let wing = highWingPath(bank: 0)

            let strokeStyle = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            layer.stroke(hull, with: .color(orange.opacity(0.92 * progress)), style: strokeStyle)
            layer.stroke(tail, with: .color(orange.opacity(0.86 * progress)), style: strokeStyle)
            layer.stroke(wing, with: .color(orange.opacity(0.86 * progress)), style: strokeStyle)

            // Wireframe cross-section ribs across fuselage
            for x in stride(from: -78.0, through: 72.0, by: 25.0) {
                var rib = Path()
                rib.move(to: CGPoint(x: x, y: -22))
                rib.addQuadCurve(to: CGPoint(x: x, y: 20), control: CGPoint(x: x + 6, y: -1))
                layer.stroke(rib, with: .color(orange.opacity(0.42 * progress)), lineWidth: 1.0)
            }
        }
    }

    private func drawFlightSlipstreams(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        time: Double,
        opacity: Double
    ) {
        let streaks: [(dy: CGFloat, len: CGFloat, phase: Double)] = [
            (-26, 46, 0.0),
            (6, 58, 0.37),
            (28, 38, 0.72)
        ]
        for s in streaks {
            let u = (time * 1.45 + s.phase).truncatingRemainder(dividingBy: 1.0)
            let x = center.x - 75 - CGFloat(u) * 85
            let alpha = sin(u * .pi) * opacity * 0.42
            var p = Path()
            p.move(to: CGPoint(x: x, y: center.y + s.dy))
            p.addLine(to: CGPoint(x: x - s.len, y: center.y + s.dy + 2))
            ctx.stroke(
                p,
                with: .color(Color(red: 0.72, green: 0.90, blue: 1.0).opacity(alpha)),
                style: StrokeStyle(lineWidth: 1.3, lineCap: .round)
            )
        }
    }

    // MARK: Sculpted Prop Plane Geometry & Shading

    private func fuselageSilhouettePath() -> Path {
        var p = Path()
        // Start at tail cone tip (left) -> sweep along upper spine -> cockpit windshield -> rounded cowling nose -> under belly -> back to tail
        p.move(to: CGPoint(x: -118, y: 4))
        p.addCurve(
            to: CGPoint(x: -78, y: -12),
            control1: CGPoint(x: -116, y: -6),
            control2: CGPoint(x: -96, y: -10)
        )
        // Upper cabin roofline
        p.addCurve(
            to: CGPoint(x: 18, y: -23),
            control1: CGPoint(x: -44, y: -22),
            control2: CGPoint(x: -8, y: -25)
        )
        // Cockpit windshield slope down to nose hood
        p.addCurve(
            to: CGPoint(x: 56, y: -12),
            control1: CGPoint(x: 34, y: -21),
            control2: CGPoint(x: 44, y: -14)
        )
        // Engine cowling top to nose tip
        p.addCurve(
            to: CGPoint(x: 102, y: -3),
            control1: CGPoint(x: 74, y: -10),
            control2: CGPoint(x: 92, y: -8)
        )
        // Rounded nose front into lower cowling
        p.addCurve(
            to: CGPoint(x: 98, y: 18),
            control1: CGPoint(x: 108, y: 3),
            control2: CGPoint(x: 106, y: 14)
        )
        // Lower belly sweep back toward tail
        p.addCurve(
            to: CGPoint(x: -24, y: 27),
            control1: CGPoint(x: 68, y: 24),
            control2: CGPoint(x: 16, y: 28)
        )
        p.addCurve(
            to: CGPoint(x: -118, y: 4),
            control1: CGPoint(x: -66, y: 26),
            control2: CGPoint(x: -98, y: 13)
        )
        p.closeSubpath()
        return p
    }

    private func tailFinPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: -110, y: 1))
        p.addLine(to: CGPoint(x: -116, y: -50))
        p.addQuadCurve(to: CGPoint(x: -108, y: -56), control: CGPoint(x: -116, y: -56))
        p.addLine(to: CGPoint(x: -94, y: -56))
        p.addQuadCurve(to: CGPoint(x: -86, y: -49), control: CGPoint(x: -88, y: -56))
        p.addCurve(
            to: CGPoint(x: -68, y: -10),
            control1: CGPoint(x: -82, y: -34),
            control2: CGPoint(x: -76, y: -20)
        )
        p.closeSubpath()
        return p
    }

    private func highWingPath(bank: Double) -> Path {
        let bankLift = CGFloat(bank) * 8.0
        var p = Path()
        // Swept high wing in 3/4 view matching reference frames
        p.move(to: CGPoint(x: -18, y: -23))
        p.addLine(to: CGPoint(x: -44, y: -44 - bankLift))
        p.addQuadCurve(
            to: CGPoint(x: -14, y: -48 - bankLift),
            control: CGPoint(x: -34, y: -50 - bankLift)
        )
        p.addLine(to: CGPoint(x: 34, y: -21))
        p.addCurve(
            to: CGPoint(x: -18, y: -23),
            control1: CGPoint(x: 18, y: -18),
            control2: CGPoint(x: -2, y: -19)
        )
        p.closeSubpath()
        return p
    }

    private func drawPropPlane(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        scale: CGFloat,
        opacity: Double,
        doorOpen: Double,
        goldShimmer: Double,
        pitchDegrees: Double,
        bank: Double,
        propAngle: Double,
        propBlur: Double
    ) {
        // Ground contact shadow on floor horizon (softens as plane climbs)
        let shadowAlpha = max(0, 0.24 * opacity * (1.0 - abs(bank) * 0.45))
        let shadowRect = CGRect(
            x: center.x - 86 * scale,
            y: center.y + 46 * scale,
            width: 172 * scale,
            height: 11 * scale
        )
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(shadowAlpha)))

        ctx.drawLayer { layer in
            layer.opacity = opacity
            layer.translateBy(x: center.x, y: center.y)
            layer.rotate(by: .degrees(pitchDegrees))
            layer.scaleBy(x: scale, y: scale)

            // 1. Far-side horizontal stabilizer (subtle depth)
            var farStab = Path()
            farStab.move(to: CGPoint(x: -115, y: 1))
            farStab.addLine(to: CGPoint(x: -129, y: -1))
            farStab.addLine(to: CGPoint(x: -108, y: 8))
            farStab.closeSubpath()
            layer.fill(farStab, with: .color(Color(red: 0.44, green: 0.68, blue: 0.94)))

            // 2. Far-side main wheel (behind near wheel)
            drawLandingWheel(in: &layer, strutTop: CGPoint(x: 6, y: 22), wheelCenter: CGPoint(x: -12, y: 46), wheelRadius: 5.5, dimmed: true)

            // 3. Vertical Tail Fin (cobalt blue with golden horizontal band)
            let tail = tailFinPath()
            layer.fill(
                tail,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.24, green: 0.60, blue: 1.0),
                        Color(red: 0.08, green: 0.40, blue: 0.88)
                    ]),
                    startPoint: CGPoint(x: -112, y: -56),
                    endPoint: CGPoint(x: -74, y: -6)
                )
            )
            layer.drawLayer { clippedTail in
                clippedTail.clip(to: tail)
                let band = CGRect(x: -120, y: -39, width: 52, height: 6.5)
                clippedTail.fill(
                    Path(band),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 1.0, green: 0.84, blue: 0.22),
                            Color(red: 0.98, green: 0.66, blue: 0.08)
                        ]),
                        startPoint: CGPoint(x: -116, y: -39),
                        endPoint: CGPoint(x: -74, y: -32)
                    )
                )
            }

            // 4. Main Fuselage Body (pearl white upper + cobalt blue lower + golden racing stripe)
            let hull = fuselageSilhouettePath()
            layer.fill(
                hull,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.99, green: 0.995, blue: 1.0),
                        Color(red: 0.86, green: 0.90, blue: 0.95)
                    ]),
                    startPoint: CGPoint(x: 0, y: -25),
                    endPoint: CGPoint(x: 0, y: 14)
                )
            )

            // Clipped lower cobalt belly & sweeping golden stripe
            layer.drawLayer { clippedHull in
                clippedHull.clip(to: hull)

                // Sweeping lower cobalt belly
                var belly = Path()
                belly.move(to: CGPoint(x: -122, y: -2))
                belly.addCurve(
                    to: CGPoint(x: -24, y: 12),
                    control1: CGPoint(x: -88, y: -3),
                    control2: CGPoint(x: -60, y: 14)
                )
                belly.addCurve(
                    to: CGPoint(x: 110, y: 8),
                    control1: CGPoint(x: 24, y: 10),
                    control2: CGPoint(x: 72, y: 8)
                )
                belly.addLine(to: CGPoint(x: 112, y: 36))
                belly.addLine(to: CGPoint(x: -122, y: 36))
                belly.closeSubpath()

                clippedHull.fill(
                    belly,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.16, green: 0.52, blue: 0.98),
                            Color(red: 0.06, green: 0.34, blue: 0.82),
                            Color(red: 0.04, green: 0.22, blue: 0.58)
                        ]),
                        startPoint: CGPoint(x: 0, y: 4),
                        endPoint: CGPoint(x: 0, y: 30)
                    )
                )

                // Sweeping golden-yellow trim stripe
                var stripe = Path()
                stripe.move(to: CGPoint(x: -120, y: -3))
                stripe.addCurve(
                    to: CGPoint(x: -24, y: 11.5),
                    control1: CGPoint(x: -88, y: -4),
                    control2: CGPoint(x: -60, y: 13.5)
                )
                stripe.addCurve(
                    to: CGPoint(x: 108, y: 7.5),
                    control1: CGPoint(x: 24, y: 9.5),
                    control2: CGPoint(x: 72, y: 7.5)
                )
                let stripeColor = Color(
                    red: 1.0,
                    green: 0.74 + 0.18 * goldShimmer,
                    blue: 0.12 + 0.38 * goldShimmer
                )
                clippedHull.stroke(
                    stripe,
                    with: .color(stripeColor),
                    style: StrokeStyle(lineWidth: 3.1 + 1.1 * goldShimmer, lineCap: .round)
                )

                // Soft specular top fuselage highlight
                var topGleam = Path()
                topGleam.move(to: CGPoint(x: -72, y: -14))
                topGleam.addCurve(
                    to: CGPoint(x: 92, y: -5),
                    control1: CGPoint(x: -16, y: -23),
                    control2: CGPoint(x: 52, y: -11)
                )
                clippedHull.stroke(
                    topGleam,
                    with: .color(Color.white.opacity(0.65)),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )
            }

            // Nose exhaust detail
            let exhaust = Path(roundedRect: CGRect(x: 68, y: 9, width: 14, height: 4.5), cornerRadius: 2.2)
            layer.fill(exhaust, with: .color(Color(red: 0.12, green: 0.16, blue: 0.22)))
            layer.stroke(exhaust, with: .color(Color.white.opacity(0.45)), lineWidth: 0.8)

            // 5. Cockpit Windshield & Side Windows
            drawPlaneWindows(in: &layer)

            // 6. Animated Cabin Door + Twin Interior Seats
            drawCabinDoor(in: &layer, openProgress: doorOpen)

            // 7. Near-side Landing Gear (main wheel + nose wheel)
            drawLandingWheel(in: &layer, strutTop: CGPoint(x: 16, y: 23), wheelCenter: CGPoint(x: 10, y: 50), wheelRadius: 6.2, dimmed: false)
            drawLandingWheel(in: &layer, strutTop: CGPoint(x: 76, y: 21), wheelCenter: CGPoint(x: 76, y: 47), wheelRadius: 5.2, dimmed: false)

            // 8. Near-side Horizontal Stabilizer Fin
            var nearStab = Path()
            nearStab.move(to: CGPoint(x: -120, y: 4))
            nearStab.addLine(to: CGPoint(x: -96, y: 2))
            nearStab.addQuadCurve(to: CGPoint(x: -92, y: 8), control: CGPoint(x: -91, y: 4))
            nearStab.addLine(to: CGPoint(x: -116, y: 10))
            nearStab.closeSubpath()
            layer.fill(
                nearStab,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.72, green: 0.87, blue: 1.0),
                        Color(red: 0.24, green: 0.56, blue: 0.94)
                    ]),
                    startPoint: CGPoint(x: -108, y: 2),
                    endPoint: CGPoint(x: -108, y: 10)
                )
            )

            // 9. Swept High Wing & Diagonal Wing Strut
            let wing = highWingPath(bank: bank)
            layer.fill(
                wing,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.72, green: 0.86, blue: 1.0),
                        Color(red: 0.54, green: 0.75, blue: 0.96)
                    ]),
                    startPoint: CGPoint(x: -30, y: -48),
                    endPoint: CGPoint(x: 16, y: -20)
                )
            )
            // Cobalt wingtip accent & green nav light
            var tipAccent = Path()
            tipAccent.move(to: CGPoint(x: -44, y: -44 - CGFloat(bank) * 8.0))
            tipAccent.addQuadCurve(
                to: CGPoint(x: -14, y: -48 - CGFloat(bank) * 8.0),
                control: CGPoint(x: -34, y: -50 - CGFloat(bank) * 8.0)
            )
            layer.stroke(
                tipAccent,
                with: .color(Color(red: 0.14, green: 0.54, blue: 1.0)),
                style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
            )
            let navDot = CGRect(x: -29, y: -49.5 - CGFloat(bank) * 8.0, width: 3.4, height: 2.6)
            layer.fill(Path(ellipseIn: navDot), with: .color(Color(red: 0.30, green: 0.95, blue: 0.45)))

            // Diagonal brushed-silver wing strut
            var strut = Path()
            strut.move(to: CGPoint(x: 10, y: -28 - CGFloat(bank) * 2.5))
            strut.addLine(to: CGPoint(x: 24, y: 12))
            layer.stroke(strut, with: .color(Color(red: 0.78, green: 0.83, blue: 0.90)), style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
            layer.stroke(strut, with: .color(Color.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))

            // 10. Glossy Amber-Gold Spinner Cone & Propeller Blades
            drawSpinnerAndPropeller(in: &layer, angle: propAngle, blurAmount: propBlur, shimmer: goldShimmer)
        }
    }

    private func drawPlaneWindows(in layer: inout GraphicsContext) {
        let glassFill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [
                Color(red: 0.22, green: 0.30, blue: 0.40),
                Color(red: 0.38, green: 0.48, blue: 0.60)
            ]),
            startPoint: CGPoint(x: 20, y: -20),
            endPoint: CGPoint(x: 56, y: 0)
        )

        // Front cockpit windshield
        var windshield = Path()
        windshield.move(to: CGPoint(x: 26, y: -19))
        windshield.addLine(to: CGPoint(x: 54, y: -11))
        windshield.addLine(to: CGPoint(x: 51, y: 1))
        windshield.addQuadCurve(to: CGPoint(x: 25, y: -3), control: CGPoint(x: 36, y: 0))
        windshield.closeSubpath()
        layer.fill(windshield, with: glassFill)
        layer.stroke(windshield, with: .color(Color.white.opacity(0.32)), lineWidth: 0.8)

        // Middle side window
        let midWin = Path(roundedRect: CGRect(x: 3, y: -15, width: 17, height: 11), cornerRadius: 2.5)
        layer.fill(midWin, with: glassFill)
        layer.stroke(midWin, with: .color(Color.white.opacity(0.28)), lineWidth: 0.7)

        // Rear passenger window
        let rearWin = Path(roundedRect: CGRect(x: -54, y: -12, width: 18, height: 10), cornerRadius: 2.8)
        layer.fill(rearWin, with: glassFill)
        layer.stroke(rearWin, with: .color(Color.white.opacity(0.28)), lineWidth: 0.7)
    }

    private func drawCabinDoor(in layer: inout GraphicsContext, openProgress: Double) {
        let doorRect = CGRect(x: -31, y: -14, width: 29, height: 32)
        let doorShape = Path(roundedRect: doorRect, cornerRadius: 4.0)

        // Dark cabin interior cavity
        layer.fill(
            doorShape,
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.11, green: 0.15, blue: 0.21),
                    Color(red: 0.18, green: 0.23, blue: 0.30)
                ]),
                startPoint: CGPoint(x: doorRect.midX, y: doorRect.minY),
                endPoint: CGPoint(x: doorRect.midX, y: doorRect.maxY)
            )
        )

        // Twin sculpted passenger seats visible inside cabin as door opens
        layer.drawLayer { interior in
            interior.clip(to: doorShape)

            // Warm interior floor sill edge
            interior.fill(
                Path(CGRect(x: doorRect.minX, y: doorRect.maxY - 3.5, width: doorRect.width, height: 3.5)),
                with: .color(Color(red: 0.82, green: 0.62, blue: 0.26).opacity(0.85))
            )

            // Two dark-slate seats side by side
            for seatX in [doorRect.minX + 3.5, doorRect.minX + 15.5] {
                let backrest = Path(roundedRect: CGRect(x: seatX, y: doorRect.minY + 13, width: 10, height: 12), cornerRadius: 2.5)
                interior.fill(
                    backrest,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.31, green: 0.39, blue: 0.48),
                            Color(red: 0.18, green: 0.24, blue: 0.32)
                        ]),
                        startPoint: CGPoint(x: seatX, y: doorRect.minY + 13),
                        endPoint: CGPoint(x: seatX, y: doorRect.minY + 25)
                    )
                )
                let cushion = Path(roundedRect: CGRect(x: seatX - 0.5, y: doorRect.minY + 22, width: 11, height: 5), cornerRadius: 2)
                interior.fill(cushion, with: .color(Color(red: 0.22, green: 0.29, blue: 0.37)))
            }

            // Brushed aluminum roll-up cabin door slides upward as openProgress -> 1
            let shutterHeight = doorRect.height * CGFloat(max(0, 1.0 - openProgress * 0.94))
            if shutterHeight > 1.0 {
                let shutterRect = CGRect(
                    x: doorRect.minX + 0.8,
                    y: doorRect.minY + 0.5,
                    width: doorRect.width - 1.6,
                    height: shutterHeight
                )
                interior.fill(
                    Path(roundedRect: shutterRect, cornerRadius: 2.5),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.80, green: 0.84, blue: 0.90),
                            Color(red: 0.62, green: 0.67, blue: 0.74)
                        ]),
                        startPoint: CGPoint(x: shutterRect.minX, y: shutterRect.minY),
                        endPoint: CGPoint(x: shutterRect.minX, y: shutterRect.maxY)
                    )
                )

                // Horizontal ribbed shutter louvers
                for ribY in stride(from: shutterRect.minY + 4.5, to: shutterRect.maxY - 2, by: 5.0) {
                    var rib = Path()
                    rib.move(to: CGPoint(x: shutterRect.minX + 2.5, y: ribY))
                    rib.addLine(to: CGPoint(x: shutterRect.maxX - 2.5, y: ribY))
                    interior.stroke(rib, with: .color(Color.black.opacity(0.18)), lineWidth: 0.9)
                }
            }
        }

        // Crisp aluminum door frame outline + boarding step bar underneath
        layer.stroke(doorShape, with: .color(Color(red: 0.78, green: 0.83, blue: 0.90).opacity(0.9)), lineWidth: 1.4)

        var stepBar = Path()
        stepBar.move(to: CGPoint(x: -24, y: 19))
        stepBar.addLine(to: CGPoint(x: -24, y: 24))
        stepBar.addLine(to: CGPoint(x: -8, y: 24))
        stepBar.addLine(to: CGPoint(x: -8, y: 19))
        layer.stroke(stepBar, with: .color(Color(red: 0.80, green: 0.86, blue: 0.92)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }

    private func drawLandingWheel(
        in layer: inout GraphicsContext,
        strutTop: CGPoint,
        wheelCenter: CGPoint,
        wheelRadius: CGFloat,
        dimmed: Bool
    ) {
        var strut = Path()
        strut.move(to: strutTop)
        strut.addLine(to: wheelCenter)
        layer.stroke(
            strut,
            with: .color(Color.white.opacity(dimmed ? 0.62 : 0.92)),
            style: StrokeStyle(lineWidth: dimmed ? 2.6 : 3.2, lineCap: .round)
        )

        let tireRect = CGRect(
            x: wheelCenter.x - wheelRadius,
            y: wheelCenter.y - wheelRadius,
            width: wheelRadius * 2,
            height: wheelRadius * 2
        )
        layer.fill(Path(ellipseIn: tireRect), with: .color(Color(red: 0.11, green: 0.13, blue: 0.17)))

        let hubR = wheelRadius * 0.42
        let hubRect = CGRect(
            x: wheelCenter.x - hubR,
            y: wheelCenter.y - hubR,
            width: hubR * 2,
            height: hubR * 2
        )
        layer.fill(Path(ellipseIn: hubRect), with: .color(Color.white.opacity(dimmed ? 0.75 : 0.96)))
    }

    private func drawSpinnerAndPropeller(
        in layer: inout GraphicsContext,
        angle: Double,
        blurAmount: Double,
        shimmer: Double
    ) {
        let hub = CGPoint(x: 103, y: 6)

        // Spinning translucent motion-blur disc during Phase 3 flight
        if blurAmount > 0.02 {
            let discRect = CGRect(x: hub.x - 4.5, y: hub.y - 34, width: 9, height: 68)
            layer.fill(
                Path(ellipseIn: discRect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.78, green: 0.92, blue: 1.0).opacity(0.40 * blurAmount),
                        Color.white.opacity(0.14 * blurAmount),
                        Color.clear
                    ]),
                    center: hub,
                    startRadius: 2,
                    endRadius: 34
                )
            )
            layer.stroke(
                Path(ellipseIn: discRect),
                with: .color(Color.white.opacity(0.28 * blurAmount)),
                lineWidth: 0.8
            )
        }

        // Propeller blades (foreshortened cosine projection as they spin)
        let bladeScale = max(0.22, abs(cos(angle)))
        let bladeLen: CGFloat = 34 * CGFloat(bladeScale)
        let bladeAlpha = 1.0 - 0.55 * blurAmount

        for dir in [-1.0, 1.0] {
            var blade = Path()
            blade.move(to: CGPoint(x: hub.x - 1.5, y: hub.y))
            blade.addQuadCurve(
                to: CGPoint(x: hub.x, y: hub.y + CGFloat(dir) * bladeLen),
                control: CGPoint(x: hub.x - 2.6, y: hub.y + CGFloat(dir) * bladeLen * 0.55)
            )
            blade.addQuadCurve(
                to: CGPoint(x: hub.x + 1.5, y: hub.y),
                control: CGPoint(x: hub.x + 2.6, y: hub.y + CGFloat(dir) * bladeLen * 0.55)
            )
            blade.closeSubpath()
            layer.fill(blade, with: .color(Color(red: 0.10, green: 0.16, blue: 0.28).opacity(bladeAlpha)))

            // Tiny golden blade tip
            let tipY = hub.y + CGFloat(dir) * (bladeLen - 2.2)
            layer.fill(
                Path(ellipseIn: CGRect(x: hub.x - 1.2, y: tipY - 1.5, width: 2.4, height: 3.0)),
                with: .color(Color(red: 1.0, green: 0.78, blue: 0.22).opacity(bladeAlpha))
            )
        }

        // Amber-gold glossy nose spinner cone
        var spinner = Path()
        spinner.move(to: CGPoint(x: 98, y: -2))
        spinner.addQuadCurve(to: CGPoint(x: 114, y: 6), control: CGPoint(x: 113, y: -1))
        spinner.addQuadCurve(to: CGPoint(x: 98, y: 14), control: CGPoint(x: 113, y: 13))
        spinner.closeSubpath()

        layer.fill(
            spinner,
            with: .radialGradient(
                Gradient(colors: [
                    Color(red: 1.0, green: 0.90 + 0.10 * shimmer, blue: 0.44 + 0.30 * shimmer),
                    Color(red: 0.99, green: 0.64, blue: 0.08),
                    Color(red: 0.74, green: 0.40, blue: 0.02)
                ]),
                center: CGPoint(x: 105, y: 3),
                startRadius: 1,
                endRadius: 14
            )
        )
    }
}

