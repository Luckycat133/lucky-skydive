import AppKit
import ApplicationServices
import Metal
import MetalKit
import Observation
import QuartzCore
import SwiftUI

// MARK: - Title Shimmer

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

