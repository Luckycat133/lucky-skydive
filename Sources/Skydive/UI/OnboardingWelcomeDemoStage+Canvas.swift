import SwiftUI

// MARK: - Stage Composition (Sky + Floating Liquid Glass HUD + CAD Window)

struct WelcomeDemoCanvasStage: View {
    let snapshot: WelcomeDemoSnapshot

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let hudAreaHeight = h * 0.345
            let cadWidth = min(w * 0.78, 430)
            let cadHeight = h - hudAreaHeight + 6

            ZStack(alignment: .top) {
                // Miniature twilight desktop wallpaper matching the reference frames
                stageTwilightBackdrop

                // Top floating Skydive Liquid Glass HUD (Capsule <-> Blossom morph)
                topFloatingHUD
                    .frame(width: w, height: hudAreaHeight)

                // Dark macOS 3D CAD editor window anchored cleanly at bottom edge
                cadEditorWindow(width: cadWidth, height: cadHeight)
                    .frame(width: cadWidth, height: cadHeight)
                    .offset(y: hudAreaHeight - 2 + (1.0 - snapshot.windowSlideProgress) * 26)
            }
        }
    }

    private var stageTwilightBackdrop: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.045, green: 0.082, blue: 0.250), location: 0.00),
                    .init(color: Color(red: 0.095, green: 0.145, blue: 0.375), location: 0.34),
                    .init(color: Color(red: 0.245, green: 0.275, blue: 0.545), location: 0.62),
                    .init(color: Color(red: 0.560, green: 0.470, blue: 0.600), location: 0.82),
                    .init(color: Color(red: 0.930, green: 0.750, blue: 0.630), location: 1.00)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Soft cyan atmospheric halo behind the floating HUD when Blossom is active
            RadialGradient(
                colors: [
                    Color(red: 0.30, green: 0.72, blue: 1.0).opacity(0.22 * snapshot.blossomMorph),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.18),
                startRadius: 6,
                endRadius: 120
            )
        }
    }

    // MARK: Top Floating Skydive HUD

    private var topFloatingHUD: some View {
        ZStack {
            // Phases 0 & 1: Miniature refractive Liquid Glass "Skydive" capsule + optional platter
            VStack(spacing: 6) {
                skydiveGlassCapsule
                if snapshot.platterProgress > 0.01 {
                    Text("Modeling a prop plane")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .welcomeLiquidGlassPlatter()
                        .opacity(snapshot.platterProgress)
                        .scaleEffect(0.88 + 0.12 * snapshot.platterProgress)
                        .offset(y: (1.0 - snapshot.platterProgress) * -6)
                }
            }
            .opacity(max(0, 1.0 - snapshot.blossomMorph * 1.45))
            .scaleEffect(1.0 - 0.16 * snapshot.blossomMorph)

            // Phases 2 & 3: 6-petal icy-cyan cloud Blossom tucked over translucent status pill
            if snapshot.blossomMorph > 0.01 {
                ZStack(alignment: .top) {
                    // Translucent Liquid Glass status pill ("Listening [■]" / "Animating the flight [■]")
                    HStack(spacing: 8) {
                        Text(snapshot.blossomPillText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.95))
                            .contentTransition(.opacity)
                        stopCircleBadge(size: 16)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 5)
                    .padding(.vertical, 4)
                    .welcomeLiquidGlassPlatter()
                    .offset(y: 39)

                    // 6-petal icy-cyan cloud Blossom tucked neatly over top rim of pill
                    IcyCloudBlossomCanvas(time: snapshot.time, energy: snapshot.blossomEnergy)
                        .frame(width: 44, height: 44)
                        .shadow(color: Color(red: 0.22, green: 0.68, blue: 1.0).opacity(0.55), radius: 12, y: 2)
                }
                .frame(height: 68, alignment: .top)
                .opacity(snapshot.blossomMorph)
                .scaleEffect(0.76 + 0.24 * snapshot.blossomMorph)
            }
        }
        .padding(.top, 10)
    }

    private var skydiveGlassCapsule: some View {
        let expandedWidth: CGFloat = 190 + CGFloat(snapshot.stopButtonProgress) * 20
        return HStack(spacing: 0) {
            HStack(spacing: 1) {
                // Crisp sky-blue focus text caret
                RoundedRectangle(cornerRadius: 0.75)
                    .fill(Color(red: 0.45, green: 0.80, blue: 1.0))
                    .frame(width: 1.4, height: 12)
                    .opacity(snapshot.caretVisible ? snapshot.capsuleFocus : 0)

                Text("Skydive")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.90))
            }

            Spacer(minLength: 8)

            HStack(spacing: 7) {
                Image(systemName: "mic")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))

                if snapshot.stopButtonProgress > 0.02 {
                    stopCircleBadge(size: 18)
                        .scaleEffect(snapshot.stopButtonProgress)
                        .opacity(snapshot.stopButtonProgress)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, snapshot.stopButtonProgress > 0.05 ? 6 : 11)
        .frame(width: expandedWidth, height: 30)
        .welcomeLiquidGlassCapsule(focusIntensity: snapshot.capsuleFocus)
    }

    private func stopCircleBadge(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: size, height: size)
            RoundedRectangle(cornerRadius: size * 0.14, style: .continuous)
                .fill(Color(red: 0.14, green: 0.21, blue: 0.36))
                .frame(width: size * 0.36, height: size * 0.36)
        }
    }

    // MARK: Dark macOS 3D CAD Editor Window

    private func cadEditorWindow(width: CGFloat, height: CGFloat) -> some View {
        let titleBarH: CGFloat = 24
        let viewportH = max(40, height - titleBarH)

        return VStack(spacing: 0) {
            // Titlebar: Traffic lights + 3 viewport shading toggles
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 7.5, height: 7.5)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 7.5, height: 7.5)
                    Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 7.5, height: 7.5)
                }
                .padding(.leading, 10)

                Spacer()

                HStack(spacing: 6) {
                    shadingToggleButton(mode: 0, isActive: snapshot.activeShadingMode == 0)
                    shadingToggleButton(mode: 1, isActive: snapshot.activeShadingMode == 1)
                    shadingToggleButton(mode: 2, isActive: snapshot.activeShadingMode == 2)
                }
                .padding(.trailing, 8)
            }
            .frame(height: titleBarH)
            .background(Color(red: 0.145, green: 0.160, blue: 0.195))

            // 3D CAD Viewport Canvas + Tool Chrome
            ZStack {
                // Matte slate CAD viewport background
                LinearGradient(
                    colors: [
                        Color(red: 0.245, green: 0.270, blue: 0.320),
                        Color(red: 0.205, green: 0.228, blue: 0.272),
                        Color(red: 0.178, green: 0.198, blue: 0.240)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Vector Canvas: Horizon line, XYZ gizmo, Wireframe Cube, Sculpted Prop Plane, Slipstream, Ripples, Cursor
                CADViewportVectorCanvas(snapshot: snapshot)

                // Left vertical tool dock (5 icons: cube, arrow, mirror, palette, film)
                HStack(alignment: .center) {
                    leftToolDock
                        .padding(.leading, 8)
                    Spacer()
                }

                // Right context-sensitive rail (primitives / paint swatches / door height / keyframe diamond)
                HStack(alignment: .center) {
                    Spacer()
                    rightContextRail
                        .padding(.trailing, 8)
                }

                // Bottom keyframe timeline (Phase 3)
                if snapshot.timelineProgress > 0.01 {
                    VStack {
                        Spacer()
                        keyframeTimelineBar
                            .padding(.leading, 46)
                            .padding(.trailing, 28)
                            .padding(.bottom, 10)
                            .opacity(snapshot.timelineProgress)
                            .offset(y: (1.0 - snapshot.timelineProgress) * 14)
                    }
                }

                // Topmost cursor + concentric click ripples layer (always above buttons & timeline!)
                CursorAndRipplesCanvas(snapshot: snapshot)
                    .allowsHitTesting(false)
            }
            .frame(width: width, height: viewportH)
            .clipped()
        }
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 11,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 11,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 11,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 11,
                style: .continuous
            )
            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 18, y: 6)
    }

    // MARK: CAD Chrome Controls

    private func shadingToggleButton(mode: Int, isActive: Bool) -> some View {
        ZStack {
            if isActive {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(Color(red: 0.04, green: 0.52, blue: 1.0))
                    .frame(width: 20, height: 17)
            }
            switch mode {
            case 0:
                Image(systemName: "globe")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.white)
            case 1:
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
            default:
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 20, height: 17)
    }

    private var leftToolDock: some View {
        VStack(spacing: 5.5) {
            cadDockTile(isActive: snapshot.activeLeftTool == 0) {
                Image(systemName: "cube")
                    .font(.system(size: 12.5, weight: .medium))
            }
            cadDockTile(isActive: snapshot.activeLeftTool == 1) {
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            cadDockTile(isActive: snapshot.activeLeftTool == 2) {
                MirrorSymmetryGlyph()
                    .frame(width: 14, height: 13)
            }
            cadDockTile(isActive: snapshot.activeLeftTool == 3) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 12.5, weight: .medium))
            }
            cadDockTile(isActive: snapshot.activeLeftTool == 4) {
                Image(systemName: "film")
                    .font(.system(size: 12, weight: .medium))
            }
        }
    }

    private func cadDockTile<Icon: View>(isActive: Bool, @ViewBuilder icon: () -> Icon) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(isActive ? Color(red: 0.04, green: 0.52, blue: 1.0) : Color(red: 0.165, green: 0.185, blue: 0.225).opacity(0.92))
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .strokeBorder(Color.white.opacity(isActive ? 0.25 : 0.07), lineWidth: 0.7)
            icon()
                .foregroundStyle(.white)
        }
        .frame(width: 25, height: 25)
    }

    @ViewBuilder
    private var rightContextRail: some View {
        switch snapshot.rightRailMode {
        case 0:
            // Phase 0 & 1: 4 primitive geometry buttons (cylinder, cone, triangle prism, ring)
            VStack(spacing: 5.5) {
                primitiveTile(kind: 0, isHighlighted: snapshot.activePrimitiveIndex == 0)
                primitiveTile(kind: 1, isHighlighted: snapshot.activePrimitiveIndex == 1)
                primitiveTile(kind: 2, isHighlighted: false)
                primitiveTile(kind: 3, isHighlighted: false)
            }
            .padding(.top, 26)

        case 1:
            // Phase 2a: 4 glossy 3D shaded paint swatches (white, cobalt, deep teal, golden amber)
            VStack(spacing: 7) {
                paintSwatchSphere(
                    highlight: Color.white,
                    mid: Color(red: 0.87, green: 0.90, blue: 0.94),
                    shadow: Color(red: 0.56, green: 0.60, blue: 0.66),
                    isSelected: snapshot.activeSwatchIndex == 0,
                    ringColor: .white
                )
                paintSwatchSphere(
                    highlight: Color(red: 0.36, green: 0.70, blue: 1.0),
                    mid: Color(red: 0.10, green: 0.44, blue: 0.96),
                    shadow: Color(red: 0.04, green: 0.20, blue: 0.58),
                    isSelected: snapshot.activeSwatchIndex == 1,
                    ringColor: Color(red: 0.35, green: 0.74, blue: 1.0)
                )
                paintSwatchSphere(
                    highlight: Color(red: 0.26, green: 0.56, blue: 0.62),
                    mid: Color(red: 0.10, green: 0.33, blue: 0.40),
                    shadow: Color(red: 0.04, green: 0.15, blue: 0.20),
                    isSelected: snapshot.activeSwatchIndex == 2,
                    ringColor: Color(red: 0.30, green: 0.68, blue: 0.74)
                )
                paintSwatchSphere(
                    highlight: Color(red: 1.0, green: 0.84, blue: 0.38),
                    mid: Color(red: 0.98, green: 0.62, blue: 0.10),
                    shadow: Color(red: 0.70, green: 0.36, blue: 0.02),
                    isSelected: snapshot.activeSwatchIndex == 3,
                    ringColor: Color(red: 1.0, green: 0.62, blue: 0.16)
                )
            }
            .padding(.top, 24)

        case 2:
            // Phase 2b: Orange vertical double-arrow door lift control (welcome_2.png)
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(red: 0.165, green: 0.185, blue: 0.225).opacity(0.94))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7)
                Image(systemName: "arrow.up.and.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.18))
            }
            .frame(width: 28, height: 28)
            .padding(.bottom, 50)

        default:
            // Phase 3: Yellow diamond keyframe tile (welcome_extra_2.png)
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(red: 0.165, green: 0.185, blue: 0.225).opacity(0.94))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7)
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .fill(Color(red: 1.0, green: 0.84, blue: 0.06))
                    .frame(width: 12, height: 12)
                    .rotationEffect(.degrees(45))
            }
            .frame(width: 28, height: 28)
            .padding(.bottom, 16)
        }
    }

    private func primitiveTile(kind: Int, isHighlighted: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(isHighlighted ? Color(red: 0.24, green: 0.29, blue: 0.37) : Color(red: 0.165, green: 0.185, blue: 0.225).opacity(0.92))
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .strokeBorder(Color.white.opacity(isHighlighted ? 0.28 : 0.07), lineWidth: 0.8)
            PrimitiveGlyph(kind: kind)
                .frame(width: 13, height: 13)
        }
        .frame(width: 25, height: 25)
    }

    private func paintSwatchSphere(
        highlight: Color,
        mid: Color,
        shadow: Color,
        isSelected: Bool,
        ringColor: Color
    ) -> some View {
        ZStack {
            if isSelected {
                Circle()
                    .strokeBorder(ringColor.opacity(0.92), lineWidth: 1.8)
                    .frame(width: 27, height: 27)
                    .shadow(color: ringColor.opacity(0.5), radius: 4)
            }
            Circle()
                .fill(
                    RadialGradient(
                        colors: [highlight, mid, shadow],
                        center: UnitPoint(x: 0.34, y: 0.28),
                        startRadius: 1,
                        endRadius: 13
                    )
                )
                .frame(width: 21, height: 21)
                .shadow(color: Color.black.opacity(0.32), radius: 2, y: 1.5)
        }
        .frame(width: 27, height: 27)
    }

    private var keyframeTimelineBar: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let trackInset: CGFloat = 14
            let trackWidth = max(20, w - trackInset * 2)
            let count = 7
            let playheadX = trackInset + trackWidth * CGFloat(snapshot.playheadPosition)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(red: 0.135, green: 0.155, blue: 0.195).opacity(0.90))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7)
                    )

                // Track rail
                Rectangle()
                    .fill(Color.white.opacity(0.34))
                    .frame(width: trackWidth, height: 1.2)
                    .offset(x: trackInset)

                // 7 yellow keyframe diamonds
                ForEach(0..<count, id: \.self) { idx in
                    let frac = CGFloat(idx) / CGFloat(count - 1)
                    let x = trackInset + trackWidth * frac
                    let passed = Double(frac) <= snapshot.playheadPosition + 0.02
                    RoundedRectangle(cornerRadius: 1.4, style: .continuous)
                        .fill(passed ? Color(red: 1.0, green: 0.85, blue: 0.08) : Color(red: 0.96, green: 0.78, blue: 0.12).opacity(0.86))
                        .frame(width: 7.5, height: 7.5)
                        .rotationEffect(.degrees(45))
                        .position(x: x, y: geo.size.height * 0.5)
                }

                // Bright cyan playhead scrubber
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.24, green: 0.86, blue: 1.0))
                    .frame(width: 1.8, height: 15)
                    .shadow(color: Color(red: 0.24, green: 0.86, blue: 1.0).opacity(0.6), radius: 3)
                    .position(x: playheadX, y: geo.size.height * 0.5)
            }
        }
        .frame(height: 22)
    }
}
