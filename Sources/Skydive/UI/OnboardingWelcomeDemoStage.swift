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

struct ClickRippleSample {
    var point: CGPoint // normalized to CAD viewport (0...1, 0...1)
    var progress: Double // 0...1
}

struct WelcomeDemoSnapshot {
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

