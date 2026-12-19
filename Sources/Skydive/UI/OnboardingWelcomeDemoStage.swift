import SwiftUI

// MARK: - Welcome Demo Phase Model

/// The four iconic narrative phases of the Skydive Welcome demo:
/// 0. Focus — refractive Liquid Glass "Skydive" capsule above the dark 3D CAD window
/// 1. Modeling — expanded capsule + stop button + "Modeling a prop plane" platter, dart cursor clicking tools with double ripples as the orange wireframe cube morphs into the sculpted prop plane
/// 2. Listening — morphs into the 6-petal icy-cyan Blossom over "Listening [■]", paint swatches highlight & cabin door opens
/// 3. Animating — Blossom + "Animating the flight [■]", yellow-diamond keyframe timeline scrubs & prop plane banks with spinning propeller
enum WelcomeDemoPhase: Int, CaseIterable, Identifiable, Sendable {
    case focus = 0
    case modeling = 1
    case listening = 2
    case animating = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .focus: return "Summon"
        case .modeling: return "Model"
        case .listening: return "Refine"
        case .animating: return "Animate"
        }
    }

    /// Canonical timestamp (seconds inside the 16s loop) representing the peak moment of each phase.
    var representativeTime: Double {
        switch self {
        case .focus: return 1.4
        case .modeling: return 4.28
        case .listening: return 10.35
        case .animating: return 12.28
        }
    }
}

// MARK: - Deterministic Animation Snapshot

private struct ClickRippleSample {
    var point: CGPoint // normalized to CAD viewport (0...1, 0...1)
    var progress: Double // 0...1
}

private struct WelcomeDemoSnapshot {
    var phase: WelcomeDemoPhase
    var time: Double

    // Top HUD state
    var capsuleFocus: Double // 0...1 blue focus ring intensity
    var caretVisible: Bool
    var stopButtonProgress: Double // 0...1 inside capsule
    var platterProgress: Double // 0...1 "Modeling a prop plane" platter
    var blossomMorph: Double // 0 = capsule, 1 = 6-petal Blossom + pill
    var blossomPillText: String
    var blossomEnergy: Double // 0...1 swirl/pulse speed

    // CAD window state
    var windowSlideProgress: Double // 0...1 smooth settle
    var activeLeftTool: Int // 0 cube, 1 extrude, 2 mirror, 3 palette, 4 film
    var activeShadingMode: Int // 0 wireframe globe, 1 solid, 2 rendered half-circle
    var showXYZBadge: Bool

    // Right rail mode: 0 = primitives, 1 = paint swatches, 2 = door height arrow, 3 = keyframe diamond
    var rightRailMode: Int
    var activePrimitiveIndex: Int?
    var activeSwatchIndex: Int // 0 white, 1 blue, 2 teal, 3 gold
    var goldShimmer: Double // 0...1 specular gleam on plane accents

    // 3D viewport object state
    var cubeOpacity: Double
    var cubeYaw: Double
    var wireframePlaneProgress: Double // 0...1 orange wireframe extrusion
    var solidPlaneOpacity: Double // 0...1 sculpted prop plane
    var doorOpenProgress: Double // 0...1 cabin door slides open
    var planeOffset: CGSize // flight lift/drift in normalized viewport units
    var planePitchDegrees: Double
    var planeBank: Double // -1...1 perspective wing roll
    var propSpinAngle: Double
    var propBlurAmount: Double // 0...1 spinning disc blur
    var slipstreamOpacity: Double

    // Bottom timeline (Phase 3)
    var timelineProgress: Double // 0...1 visibility slide
    var playheadPosition: Double // 0...1 across the 7 yellow diamonds

    // Cursor & double click ripples (normalized within CAD viewport)
    var cursorPosition: CGPoint
    var cursorOpacity: Double
    var cursorPressScale: Double
    var ripples: [ClickRippleSample]

    static let loopDuration: Double = 16.0

    static func evaluate(at rawTime: Double) -> WelcomeDemoSnapshot {
        let t = rawTime.truncatingRemainder(dividingBy: loopDuration)
        let loopTime = t < 0 ? t + loopDuration : t

        // Phase windows:
        // 0: 0.0 ..< 2.8  (Focus)
        // 1: 2.8 ..< 7.4  (Modeling)
        // 2: 7.4 ..< 11.4 (Listening + Swatches + Door Open)
        // 3: 11.4 ..< 16.0 (Animating Flight + Timeline)
        let phase: WelcomeDemoPhase
        if loopTime < 2.8 {
            phase = .focus
        } else if loopTime < 7.4 {
            phase = .modeling
        } else if loopTime < 11.4 {
            phase = .listening
        } else {
            phase = .animating
        }

        // Helpers
        func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
        func smooth(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
            let u = clamp01((x - edge0) / max(0.0001, edge1 - edge0))
            return u * u * (3 - 2 * u)
        }
        func lerp(_ a: Double, _ b: Double, _ u: Double) -> Double { a + (b - a) * u }
        func lerpPoint(_ a: CGPoint, _ b: CGPoint, _ u: Double) -> CGPoint {
            CGPoint(x: lerp(a.x, b.x, u), y: lerp(a.y, b.y, u))
        }

        // Top HUD transitions
        let focusIn = smooth(0.15, 0.75, loopTime)
        let focusOut = 1.0 - smooth(7.2, 7.65, loopTime)
        let capsuleFocus = focusIn * focusOut

        let caretVisible = (loopTime < 7.3) && (Int(loopTime * 2.2) % 2 == 0)

        let stopIn = smooth(2.8, 3.25, loopTime)
        let stopOut = 1.0 - smooth(7.2, 7.55, loopTime)
        let stopButtonProgress = stopIn * stopOut

        let platterIn = smooth(2.95, 3.45, loopTime)
        let platterOut = 1.0 - smooth(7.1, 7.5, loopTime)
        let platterProgress = platterIn * platterOut

        let blossomIn = smooth(7.35, 7.95, loopTime)
        let blossomOut = 1.0 - smooth(15.45, 15.95, loopTime)
        let blossomMorph = blossomIn * blossomOut

        let blossomPillText = loopTime < 11.4 ? "Listening" : "Animating the flight"
        let blossomEnergy = loopTime < 11.4
            ? 0.45 + 0.15 * sin(loopTime * 3.2)
            : 0.78 + 0.14 * sin(loopTime * 4.5)

        // Window settles softly at start of loop and stays anchored cleanly
        let windowSlideProgress = 0.94 + 0.06 * smooth(0.0, 0.65, loopTime)

        // Active left dock tool (0 cube, 1 extrude, 2 mirror, 3 palette, 4 film)
        let activeLeftTool: Int
        if loopTime < 6.45 {
            activeLeftTool = 0
        } else if loopTime < 9.15 {
            activeLeftTool = 3
        } else if loopTime < 11.4 {
            activeLeftTool = 0
        } else {
            activeLeftTool = 4
        }

        // Active top-right shading mode (0 wireframe globe, 2 rendered half-circle)
        let activeShadingMode = (loopTime < 5.55) ? 0 : 2
        let showXYZBadge = loopTime < 9.15

        // Right rail mode (0 primitives, 1 swatches, 2 door arrow, 3 keyframe diamond)
        let rightRailMode: Int
        if loopTime < 6.65 {
            rightRailMode = 0
        } else if loopTime < 9.15 {
            rightRailMode = 1
        } else if loopTime < 11.4 {
            rightRailMode = 2
        } else {
            rightRailMode = 3
        }

        // Primitive highlight during Phase 1
        var activePrimitiveIndex: Int? = nil
        if loopTime >= 3.7 && loopTime < 4.85 {
            activePrimitiveIndex = 0
        } else if loopTime >= 4.85 && loopTime < 6.1 {
            activePrimitiveIndex = 1
        }

        // Swatch selection & golden glint during Phase 2 first half
        let activeSwatchIndex = loopTime < 8.15 ? 1 : 3
        let goldShimmer = smooth(8.2, 8.55, loopTime) * (1.0 - smooth(8.55, 9.25, loopTime))

        // Object morph: Orange wireframe cube -> Wireframe plane -> Sculpted prop plane -> Loop fade
        let loopResetFade = 1.0 - smooth(15.55, 16.0, loopTime)
        let cubeFadeOut = 1.0 - smooth(4.25, 4.85, loopTime)
        let cubeReenter = smooth(15.55, 16.0, loopTime)
        let cubeOpacity = max(cubeFadeOut, cubeReenter)
        // Gently breathe around classic 45-deg isometric angle so the 3D diamond-top cube never flattens
        let cubeYaw = 0.785 + 0.16 * sin(loopTime * 1.15)

        let wireIn = smooth(4.15, 4.75, loopTime)
        let wireOut = 1.0 - smooth(5.30, 5.95, loopTime)
        let wireframePlaneProgress = wireIn * wireOut

        let solidIn = smooth(5.05, 5.85, loopTime)
        let solidPlaneOpacity = solidIn * loopResetFade

        // Cabin door opens smoothly in Phase 2 second half and stays open into Phase 3
        let doorOpenIn = smooth(9.55, 10.30, loopTime)
        let doorOpenProgress = doorOpenIn * loopResetFade

        // Phase 3 timeline & flight animation
        let timelineIn = smooth(11.45, 11.95, loopTime)
        let timelineOut = 1.0 - smooth(15.35, 15.85, loopTime)
        let timelineProgress = timelineIn * timelineOut

        let scrubU = smooth(12.05, 15.1, loopTime)
        let playheadPosition = scrubU

        // Flight kinematics (Phase 3)
        let flightEnvelope = smooth(11.85, 12.45, loopTime) * (1.0 - smooth(15.05, 15.65, loopTime))
        let flightAngle = scrubU * .pi * 2.0
        let liftY = -0.075 * sin(scrubU * .pi) * flightEnvelope - 0.015 * sin(flightAngle * 1.5) * flightEnvelope
        let driftX = 0.035 * sin(flightAngle) * flightEnvelope
        let planeOffset = CGSize(width: driftX, height: liftY)
        let planePitchDegrees = (-6.5 * cos(scrubU * .pi) + 2.5 * sin(flightAngle)) * flightEnvelope
        let planeBank = sin(scrubU * .pi * 1.4) * 0.85 * flightEnvelope

        let propSpeed = flightEnvelope
        let propSpinAngle = (loopTime - 11.4) * 26.0 * max(0, propSpeed)
        let propBlurAmount = smooth(11.75, 12.35, loopTime) * (1.0 - smooth(15.15, 15.65, loopTime))
        let slipstreamOpacity = propBlurAmount * 0.85

        // Cursor waypoints (normalized inside CAD viewport: x 0..1, y 0..1)
        // Right primitive 0 (cylinder): (0.915, 0.355)
        // Right primitive 1 (cone):     (0.915, 0.515)
        // Left palette tool:            (0.068, 0.675)
        // Right amber swatch:           (0.915, 0.785)
        // Right door height arrow:      (0.915, 0.355)
        // Bottom timeline start:        (0.245, 0.895)
        // Bottom timeline end:          (0.68,  0.895)
        let pEntry = CGPoint(x: 0.78, y: 0.74)
        let pCyl = CGPoint(x: 0.918, y: 0.355)
        let pCone = CGPoint(x: 0.918, y: 0.515)
        let pPalette = CGPoint(x: 0.072, y: 0.672)
        let pGoldSwatch = CGPoint(x: 0.915, y: 0.785)
        let pDoorArrow = CGPoint(x: 0.915, y: 0.355)
        let pTimelineStart = CGPoint(x: 0.245, y: 0.885)
        let pTimelineMid = CGPoint(x: 0.48, y: 0.885)

        let cursorPos: CGPoint
        if loopTime < 3.2 {
            cursorPos = pEntry
        } else if loopTime < 3.95 {
            cursorPos = lerpPoint(pEntry, pCyl, smooth(3.2, 3.95, loopTime))
        } else if loopTime < 4.55 {
            cursorPos = pCyl
        } else if loopTime < 5.05 {
            cursorPos = lerpPoint(pCyl, pCone, smooth(4.55, 5.05, loopTime))
        } else if loopTime < 5.65 {
            cursorPos = pCone
        } else if loopTime < 6.4 {
            cursorPos = lerpPoint(pCone, pPalette, smooth(5.65, 6.4, loopTime))
        } else if loopTime < 7.2 {
            cursorPos = pPalette
        } else if loopTime < 8.1 {
            cursorPos = lerpPoint(pPalette, pGoldSwatch, smooth(7.2, 8.1, loopTime))
        } else if loopTime < 8.95 {
            cursorPos = pGoldSwatch
        } else if loopTime < 9.55 {
            cursorPos = lerpPoint(pGoldSwatch, pDoorArrow, smooth(8.95, 9.55, loopTime))
        } else if loopTime < 10.65 {
            cursorPos = pDoorArrow
        } else if loopTime < 11.95 {
            cursorPos = lerpPoint(pDoorArrow, pTimelineStart, smooth(11.0, 11.95, loopTime))
        } else if loopTime < 12.6 {
            cursorPos = pTimelineStart
        } else if loopTime < 14.8 {
            cursorPos = lerpPoint(pTimelineStart, pTimelineMid, smooth(12.6, 14.8, loopTime))
        } else {
            cursorPos = pTimelineMid
        }

        let cursorIn = smooth(3.15, 3.55, loopTime)
        let cursorOut = 1.0 - smooth(15.1, 15.6, loopTime)
        let cursorOpacity = cursorIn * cursorOut

        // Click timestamps -> ripples + subtle press squash
        let clickEvents: [(time: Double, point: CGPoint)] = [
            (4.02, pCyl),
            (5.12, pCone),
            (6.48, pPalette),
            (8.22, pGoldSwatch),
            (9.62, pDoorArrow),
            (12.02, pTimelineStart)
        ]

        var ripples: [ClickRippleSample] = []
        var cursorPressScale = 1.0
        for event in clickEvents {
            let dt = loopTime - event.time
            if dt >= 0 && dt < 0.78 {
                ripples.append(ClickRippleSample(point: event.point, progress: dt / 0.78))
            }
            if dt >= -0.04 && dt < 0.16 {
                let u = clamp01((dt + 0.04) / 0.20)
                cursorPressScale = min(cursorPressScale, 1.0 - 0.14 * sin(u * .pi))
            }
        }

        return WelcomeDemoSnapshot(
            phase: phase,
            time: loopTime,
            capsuleFocus: capsuleFocus,
            caretVisible: caretVisible,
            stopButtonProgress: stopButtonProgress,
            platterProgress: platterProgress,
            blossomMorph: blossomMorph,
            blossomPillText: blossomPillText,
            blossomEnergy: blossomEnergy,
            windowSlideProgress: windowSlideProgress,
            activeLeftTool: activeLeftTool,
            activeShadingMode: activeShadingMode,
            showXYZBadge: showXYZBadge,
            rightRailMode: rightRailMode,
            activePrimitiveIndex: activePrimitiveIndex,
            activeSwatchIndex: activeSwatchIndex,
            goldShimmer: goldShimmer,
            cubeOpacity: cubeOpacity,
            cubeYaw: cubeYaw,
            wireframePlaneProgress: wireframePlaneProgress,
            solidPlaneOpacity: solidPlaneOpacity,
            doorOpenProgress: doorOpenProgress,
            planeOffset: planeOffset,
            planePitchDegrees: planePitchDegrees,
            planeBank: planeBank,
            propSpinAngle: propSpinAngle,
            propBlurAmount: propBlurAmount,
            slipstreamOpacity: slipstreamOpacity,
            timelineProgress: timelineProgress,
            playheadPosition: playheadPosition,
            cursorPosition: cursorPos,
            cursorOpacity: cursorOpacity,
            cursorPressScale: cursorPressScale,
            ripples: ripples
        )
    }
}

// MARK: - Main Welcome Animated Demo Stage View

/// Recreates the iconic animated Skydive Welcome demo: miniature refractive Liquid Glass
/// "Skydive" capsule & 6-petal icy-cyan Blossom orchestrating a dark macOS 3D CAD editor
/// from orange wireframe cube -> sculpted prop plane -> open cabin door -> animated flight.
struct OnboardingWelcomeDemoStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var startDate = Date()
    @State private var selectedPhase: WelcomeDemoPhase? = nil

    /// Optional initial phase lock (nil = automatic looping story when motion is enabled).
    var lockedPhase: WelcomeDemoPhase? = nil

    var body: some View {
        VStack(spacing: 10) {
            stageTimeline
                .frame(height: 314)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.32),
                                    Color.white.opacity(0.10),
                                    Color.white.opacity(0.20)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.34), radius: 20, y: 10)

            phaseControlBar
        }
    }

    @ViewBuilder
    private var stageTimeline: some View {
        let effectiveLockedPhase = lockedPhase ?? selectedPhase ?? (reduceMotion ? .listening : nil)
        if let pinned = effectiveLockedPhase {
            WelcomeDemoCanvasStage(snapshot: WelcomeDemoSnapshot.evaluate(at: pinned.representativeTime))
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                let elapsed = context.date.timeIntervalSince(startDate)
                WelcomeDemoCanvasStage(snapshot: WelcomeDemoSnapshot.evaluate(at: elapsed))
            }
        }
    }

    private var phaseControlBar: some View {
        TimelineView(.animation(minimumInterval: 0.15, paused: reduceMotion || selectedPhase != nil || lockedPhase != nil)) { context in
            let activePhase: WelcomeDemoPhase = {
                if let pinned = lockedPhase ?? selectedPhase { return pinned }
                if reduceMotion { return .listening }
                return WelcomeDemoSnapshot.evaluate(at: context.date.timeIntervalSince(startDate)).phase
            }()

            HStack(spacing: 6) {
                ForEach(WelcomeDemoPhase.allCases) { phase in
                    let isActive = phase == activePhase
                    let isPinned = selectedPhase == phase
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            if selectedPhase == phase {
                                selectedPhase = nil
                                startDate = Date().addingTimeInterval(-phase.representativeTime)
                            } else if reduceMotion {
                                selectedPhase = phase
                            } else {
                                // Jump seamlessly into that phase while keeping playback alive
                                selectedPhase = nil
                                startDate = Date().addingTimeInterval(-phaseStartOffset(for: phase))
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(isActive ? Color(red: 0.45, green: 0.84, blue: 1.0) : Color.white.opacity(0.35))
                                .frame(width: 5.5, height: 5.5)
                            Text(phase.label)
                                .font(.system(size: 11, weight: isActive ? .semibold : .medium, design: .rounded))
                                .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.65))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule().fill(
                                isActive
                                    ? Color(red: 0.10, green: 0.16, blue: 0.34).opacity(isPinned ? 0.62 : 0.50)
                                    : Color(red: 0.08, green: 0.12, blue: 0.24).opacity(0.34)
                            )
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isActive ? Color(red: 0.48, green: 0.82, blue: 1.0).opacity(0.72) : Color.white.opacity(0.18),
                                lineWidth: 0.85
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(reduceMotion ? "Show \(phase.label) step" : "Jump to \(phase.label) phase")
                }
            }
        }
    }

    private func phaseStartOffset(for phase: WelcomeDemoPhase) -> Double {
        switch phase {
        case .focus: return 0.1
        case .modeling: return 3.0
        case .listening: return 7.6
        case .animating: return 11.55
        }
    }
}

// MARK: - Stage Composition (Sky + Floating Liquid Glass HUD + CAD Window)

private struct WelcomeDemoCanvasStage: View {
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

// MARK: - Vector CAD Viewport Renderer (Cube, Wireframe Morph, Sculpted Prop Plane, XYZ Gizmo)

private struct CADViewportVectorCanvas: View {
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

// MARK: - 6-Petal Icy-Cyan Cloud Blossom Canvas (Phases 2 & 3)

private struct IcyCloudBlossomCanvas: View {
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

private struct CursorAndRipplesCanvas: View {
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

private struct MirrorSymmetryGlyph: View {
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

private struct PrimitiveGlyph: View {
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

private extension View {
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
