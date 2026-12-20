import SwiftUI

// MARK: - 6-Petal Icy-Cyan Cloud Blossom Canvas (Phases 2 & 3)

struct IcyCloudBlossomCanvas: View {
    let time: Double
    let energy: Double

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let baseR = min(size.width, size.height) * 0.34
            let breath = 1.0 + 0.032 * sin(time * 2.8) * energy
            let spin = time * (0.28 + 0.55 * energy)

            // Soft cyan ambient halo
            let haloRect = CGRect(
                x: center.x - baseR * 1.45,
                y: center.y - baseR * 1.45,
                width: baseR * 2.9,
                height: baseR * 2.9
            )
            ctx.fill(
                Path(ellipseIn: haloRect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.32, green: 0.80, blue: 1.0).opacity(0.45),
                        Color.clear
                    ]),
                    center: center,
                    startRadius: baseR * 0.3,
                    endRadius: baseR * 1.45
                )
            )

            // Build 6-petal cloud silhouette with distinct plump scalloped lobes
            let petalCount = 6
            let petalOffset = baseR * 0.56 * CGFloat(breath)
            let petalRadius = baseR * 0.52 * CGFloat(breath)

            // Outer icy-white translucent rim petals
            for i in 0..<petalCount {
                let angle = spin + Double(i) * (.pi / 3.0)
                let px = center.x + CGFloat(cos(angle)) * petalOffset
                let py = center.y + CGFloat(sin(angle)) * petalOffset
                let r = petalRadius * 1.08
                let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.88, green: 0.98, blue: 1.0),
                            Color(red: 0.58, green: 0.88, blue: 1.0).opacity(0.96)
                        ]),
                        center: CGPoint(x: px - r * 0.2, y: py - r * 0.25),
                        startRadius: 1,
                        endRadius: r
                    )
                )
            }

            // Inner luminous cyan-to-cobalt core petals
            for i in 0..<petalCount {
                let angle = spin + Double(i) * (.pi / 3.0)
                let px = center.x + CGFloat(cos(angle)) * (petalOffset * 0.84)
                let py = center.y + CGFloat(sin(angle)) * (petalOffset * 0.84)
                let r = petalRadius * 0.82
                let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.34, green: 0.80, blue: 1.0),
                            Color(red: 0.14, green: 0.54, blue: 0.96).opacity(0.90)
                        ]),
                        center: CGPoint(x: center.x, y: center.y),
                        startRadius: 1,
                        endRadius: baseR * 1.15
                    )
                )
            }

            // Rich cobalt inner pool
            let coreR = baseR * 0.72 * CGFloat(breath)
            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.14, green: 0.56, blue: 0.98),
                        Color(red: 0.28, green: 0.78, blue: 1.0).opacity(0.45),
                        Color.clear
                    ]),
                    center: center,
                    startRadius: 2,
                    endRadius: coreR
                )
            )

            // Center dark-navy rounded Skydive dart triangle mark
            ctx.drawLayer { mark in
                mark.translateBy(x: center.x + 0.5, y: center.y + 0.5)
                mark.rotate(by: .degrees(-28))
                let s = baseR * 0.42
                var tri = Path()
                tri.move(to: CGPoint(x: 0, y: -s))
                tri.addQuadCurve(to: CGPoint(x: s * 0.84, y: s * 0.74), control: CGPoint(x: s * 0.76, y: -s * 0.14))
                tri.addQuadCurve(to: CGPoint(x: -s * 0.84, y: s * 0.74), control: CGPoint(x: 0, y: s * 0.46))
                tri.addQuadCurve(to: CGPoint(x: 0, y: -s), control: CGPoint(x: -s * 0.76, y: -s * 0.14))
                tri.closeSubpath()
                mark.fill(
                    tri,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.06, green: 0.22, blue: 0.44),
                            Color(red: 0.10, green: 0.34, blue: 0.62)
                        ]),
                        startPoint: CGPoint(x: 0, y: -s),
                        endPoint: CGPoint(x: 0, y: s)
                    )
                )
            }
        }
    }
}

// MARK: - Skydive Dart Cursor & Concentric Double Click Ripples

struct CursorAndRipplesCanvas: View {
    let snapshot: WelcomeDemoSnapshot

    var body: some View {
        Canvas { ctx, size in
            // 1. Concentric translucent sky-blue/white double click ripples
            for ripple in snapshot.ripples {
                let p = CGPoint(x: ripple.point.x * size.width, y: ripple.point.y * size.height)
                let u = ripple.progress
                let easeOut = 1.0 - pow(1.0 - u, 2.5)
                let fade = (1.0 - u) * (1.0 - u)

                // Outer translucent sky-blue ring
                let outerR = CGFloat(6.0 + 18.0 * easeOut)
                let outerRect = CGRect(x: p.x - outerR, y: p.y - outerR, width: outerR * 2, height: outerR * 2)
                ctx.fill(
                    Path(ellipseIn: outerRect),
                    with: .color(Color(red: 0.56, green: 0.84, blue: 1.0).opacity(0.14 * fade))
                )
                ctx.stroke(
                    Path(ellipseIn: outerRect),
                    with: .color(Color(red: 0.64, green: 0.88, blue: 1.0).opacity(0.82 * fade)),
                    lineWidth: 1.5
                )

                // Inner crisper white ring (slightly delayed for authentic double-ripple look)
                let innerU = max(0, (u - 0.06) / 0.94)
                let innerEase = 1.0 - pow(1.0 - innerU, 2.2)
                let innerR = CGFloat(4.0 + 11.5 * innerEase)
                let innerRect = CGRect(x: p.x - innerR, y: p.y - innerR, width: innerR * 2, height: innerR * 2)
                ctx.stroke(
                    Path(ellipseIn: innerRect),
                    with: .color(Color.white.opacity(0.88 * fade)),
                    lineWidth: 1.35
                )
            }

            // 2. Rounded black-with-white-outline Skydive dart cursor
            guard snapshot.cursorOpacity > 0.01 else { return }
            let tip = CGPoint(
                x: snapshot.cursorPosition.x * size.width,
                y: snapshot.cursorPosition.y * size.height
            )

            ctx.drawLayer { layer in
                layer.opacity = snapshot.cursorOpacity
                layer.translateBy(x: tip.x, y: tip.y)
                layer.scaleBy(x: snapshot.cursorPressScale, y: snapshot.cursorPressScale)
                layer.rotate(by: .degrees(-30))

                let dart = skydiveDartPath()
                layer.addFilter(.shadow(color: Color.black.opacity(0.45), radius: 3.5, x: 0, y: 2))
                layer.fill(dart, with: .color(Color(red: 0.06, green: 0.07, blue: 0.10)))
                layer.stroke(
                    dart,
                    with: .color(Color.white),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }

    private func skydiveDartPath() -> Path {
        // Symmetrical plump rounded-triangle Skydive dart pointer with tip at (0, 0)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addCurve(
            to: CGPoint(x: 8.4, y: 13.4),
            control1: CGPoint(x: 3.6, y: 2.8),
            control2: CGPoint(x: 8.6, y: 9.2)
        )
        p.addQuadCurve(
            to: CGPoint(x: 4.8, y: 14.5),
            control: CGPoint(x: 8.2, y: 16.0)
        )
        p.addQuadCurve(
            to: CGPoint(x: -4.8, y: 14.5),
            control: CGPoint(x: 0.0, y: 11.4)
        )
        p.addQuadCurve(
            to: CGPoint(x: -8.4, y: 13.4),
            control: CGPoint(x: -8.2, y: 16.0)
        )
        p.addCurve(
            to: CGPoint(x: 0, y: 0),
            control1: CGPoint(x: -8.6, y: 9.2),
            control2: CGPoint(x: -3.6, y: 2.8)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Crisp Custom CAD Glyphs

struct MirrorSymmetryGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)

            // Top double-headed horizontal arrow
            var arrow = Path()
            arrow.move(to: CGPoint(x: 1.5, y: 2.2))
            arrow.addLine(to: CGPoint(x: w - 1.5, y: 2.2))
            arrow.move(to: CGPoint(x: 3.6, y: 0.8))
            arrow.addLine(to: CGPoint(x: 1.4, y: 2.2))
            arrow.addLine(to: CGPoint(x: 3.6, y: 3.6))
            arrow.move(to: CGPoint(x: w - 3.6, y: 0.8))
            arrow.addLine(to: CGPoint(x: w - 1.4, y: 2.2))
            arrow.addLine(to: CGPoint(x: w - 3.6, y: 3.6))
            ctx.stroke(arrow, with: .color(.white), style: stroke)

            // Left mirrored right-triangle
            var leftTri = Path()
            leftTri.move(to: CGPoint(x: w * 0.43, y: 5.0))
            leftTri.addLine(to: CGPoint(x: w * 0.43, y: h - 1.0))
            leftTri.addLine(to: CGPoint(x: 1.5, y: h - 1.0))
            leftTri.closeSubpath()
            ctx.stroke(leftTri, with: .color(.white), style: stroke)

            // Right mirrored right-triangle
            var rightTri = Path()
            rightTri.move(to: CGPoint(x: w * 0.57, y: 5.0))
            rightTri.addLine(to: CGPoint(x: w * 0.57, y: h - 1.0))
            rightTri.addLine(to: CGPoint(x: w - 1.5, y: h - 1.0))
            rightTri.closeSubpath()
            ctx.stroke(rightTri, with: .color(.white), style: stroke)
        }
    }
}

struct PrimitiveGlyph: View {
    let kind: Int // 0 cylinder, 1 cone, 2 prism, 3 torus ring

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)

            switch kind {
            case 0:
                // Cylinder
                let topEllipse = Path(ellipseIn: CGRect(x: 2, y: 1.2, width: w - 4, height: 3.6))
                ctx.stroke(topEllipse, with: .color(.white), style: stroke)
                var body = Path()
                body.move(to: CGPoint(x: 2, y: 3.0))
                body.addLine(to: CGPoint(x: 2, y: h - 3.0))
                body.addQuadCurve(to: CGPoint(x: w - 2, y: h - 3.0), control: CGPoint(x: w * 0.5, y: h + 0.2))
                body.addLine(to: CGPoint(x: w - 2, y: 3.0))
                ctx.stroke(body, with: .color(.white), style: stroke)

            case 1:
                // Cone
                var cone = Path()
                cone.move(to: CGPoint(x: w * 0.5, y: 1.4))
                cone.addLine(to: CGPoint(x: 1.8, y: h - 3.0))
                cone.addQuadCurve(to: CGPoint(x: w - 1.8, y: h - 3.0), control: CGPoint(x: w * 0.5, y: h + 0.2))
                cone.closeSubpath()
                ctx.stroke(cone, with: .color(.white), style: stroke)

            case 2:
                // Rounded triangle prism
                var tri = Path()
                tri.move(to: CGPoint(x: w * 0.5, y: 1.5))
                tri.addLine(to: CGPoint(x: w - 1.6, y: h - 1.8))
                tri.addLine(to: CGPoint(x: 1.6, y: h - 1.8))
                tri.closeSubpath()
                ctx.stroke(tri, with: .color(.white), style: stroke)

            default:
                // Concentric ring / torus
                ctx.stroke(Path(ellipseIn: CGRect(x: 1.5, y: 1.5, width: w - 3, height: h - 3)), with: .color(.white), style: stroke)
                ctx.stroke(Path(ellipseIn: CGRect(x: 4.2, y: 4.2, width: w - 8.4, height: h - 8.4)), with: .color(.white), style: stroke)
            }
        }
    }
}

// MARK: - Native Liquid Glass Modifiers (macOS 26+ with Fallback)

extension View {
    @ViewBuilder
    func welcomeLiquidGlassCapsule(focusIntensity: Double) -> some View {
        let shape = Capsule()
        let focusBlue = Color(red: 0.24, green: 0.64, blue: 1.0)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background {
                    shape
                        .fill(Color(red: 0.22, green: 0.30, blue: 0.58).opacity(0.42))
                        .glassEffect(.regular.tint(Color(red: 0.28, green: 0.42, blue: 0.78).opacity(0.28)), in: shape)
                }
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.36), Color.white.opacity(0.14)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                )
                .overlay(
                    shape
                        .strokeBorder(
                            focusBlue.opacity(0.92 * focusIntensity),
                            lineWidth: 1.75
                        )
                )
                .shadow(color: focusBlue.opacity(0.45 * focusIntensity), radius: 8, y: 0)
                .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape.fill(Color(red: 0.20, green: 0.30, blue: 0.60).opacity(0.28))
                )
                .overlay(
                    shape.strokeBorder(focusBlue.opacity(0.90 * focusIntensity), lineWidth: 1.7)
                )
                .shadow(color: focusBlue.opacity(0.42 * focusIntensity), radius: 8, y: 0)
        }
        #else
        self
            .background(.regularMaterial, in: shape)
            .overlay(
                shape.fill(Color(red: 0.20, green: 0.30, blue: 0.60).opacity(0.28))
            )
            .overlay(
                shape.strokeBorder(focusBlue.opacity(0.90 * focusIntensity), lineWidth: 1.7)
            )
            .shadow(color: focusBlue.opacity(0.42 * focusIntensity), radius: 8, y: 0)
        #endif
    }

    @ViewBuilder
    func welcomeLiquidGlassPlatter() -> some View {
        let shape = Capsule()
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background {
                    shape
                        .fill(Color(red: 0.24, green: 0.31, blue: 0.58).opacity(0.50))
                        .glassEffect(.clear.tint(Color(red: 0.34, green: 0.44, blue: 0.76).opacity(0.28)), in: shape)
                }
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.38), Color.white.opacity(0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
                )
                .shadow(color: Color.black.opacity(0.28), radius: 8, y: 3)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(0.26), radius: 8, y: 3)
        }
        #else
        self
            .background(.regularMaterial, in: shape)
            .overlay(
                shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
            )
            .shadow(color: Color.black.opacity(0.26), radius: 8, y: 3)
        #endif
    }
}
