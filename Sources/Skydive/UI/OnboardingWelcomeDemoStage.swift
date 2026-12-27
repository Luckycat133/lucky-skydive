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
