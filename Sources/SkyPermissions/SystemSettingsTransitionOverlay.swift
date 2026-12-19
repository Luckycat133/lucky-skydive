import AppKit
import Foundation
import Observation
import QuartzCore
import SwiftUI

// MARK: - Live Screen-Space Permission Row Registry

/// Tracks the live AppKit screen-space frame of each permission row card so the
/// cross-window flying transition can launch from—and return to—the exact row geometry.
@MainActor
public final class PermissionRowSourceRegistry {
    public private(set) var frames: [SkydivePermissionKind: CGRect] = [:]

    public init() {}

    public func register(frame: CGRect, for kind: SkydivePermissionKind) {
        guard Self.isValidScreenFrame(frame) else { return }
        frames[kind] = frame
    }

    public func unregister(for kind: SkydivePermissionKind) {
        frames.removeValue(forKey: kind)
    }

    public func frame(for kind: SkydivePermissionKind) -> CGRect? {
        guard let stored = frames[kind], Self.isValidScreenFrame(stored) else {
            return nil
        }
        return stored
    }

    public func clear() {
        frames.removeAll()
    }

    public static func isValidScreenFrame(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width >= 20
            && rect.size.height >= 20
    }
}

// MARK: - Pure Testable Arc & Morph Geometry

public enum PermissionRowTransitionGeometry {
    public static let defaultSourceCornerRadius: CGFloat = 16
    public static let defaultDestinationCornerRadius: CGFloat = 24
    public static let defaultArcHeight: CGFloat = 42
    public static let defaultDuration: TimeInterval = 0.34

    /// Clamps progress into `[0, 1]`.
    public static func clampedProgress(_ progress: CGFloat) -> CGFloat {
        guard progress.isFinite else { return 0 }
        return min(max(progress, 0), 1)
    }

    /// Smooth critically-damped spring curve mapping normalized time `[0, 1]` to `[0, 1]`.
    public static func springEase(_ normalizedTime: CGFloat) -> CGFloat {
        let t = clampedProgress(normalizedTime)
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }

        // Critically-damped spring response normalized so f(0) = 0 and f(1) = 1.
        let damping: Double = 6.8
        let dt = Double(t)
        let raw = 1.0 - (1.0 + damping * dt) * exp(-damping * dt)
        let endValue = 1.0 - (1.0 + damping) * exp(-damping)
        return CGFloat(min(max(raw / endValue, 0), 1))
    }

    /// Interpolates the flying card's screen-space `CGRect` along a smooth upward parabolic arc.
    /// At `progress == 0` returns `from`; at `progress == 1` returns `to`; at `progress == 0.5`
    /// lifts `y` by the full `arcHeight` in AppKit coordinates (upward).
    public static func interpolatedFrame(
        from source: CGRect,
        to destination: CGRect,
        progress: CGFloat,
        arcHeight: CGFloat = defaultArcHeight
    ) -> CGRect {
        let t = clampedProgress(progress)
        if t <= 0 { return source }
        if t >= 1 { return destination }

        let x = source.origin.x + (destination.origin.x - source.origin.x) * t
        let linearY = source.origin.y + (destination.origin.y - source.origin.y) * t
        let arcLift = 4 * t * (1 - t) * arcHeight
        let width = source.size.width + (destination.size.width - source.size.width) * t
        let height = source.size.height + (destination.size.height - source.size.height) * t

        return CGRect(
            x: x,
            y: linearY + arcLift,
            width: width,
            height: height
        )
    }

    /// Interpolates the continuous rounded-rectangle corner radius (e.g. `16 -> 24` forward, `24 -> 16` reverse).
    public static func interpolatedCornerRadius(
        from sourceRadius: CGFloat = defaultSourceCornerRadius,
        to destinationRadius: CGFloat = defaultDestinationCornerRadius,
        progress: CGFloat
    ) -> CGFloat {
        let t = clampedProgress(progress)
        if t <= 0 { return sourceRadius }
        if t >= 1 { return destinationRadius }
        return sourceRadius + (destinationRadius - sourceRadius) * t
    }

    /// Subtle cross-fade opacity for the source permission-row content layer (`1 -> 0` across the first 60%).
    public static func sourceContentOpacity(progress: CGFloat) -> Double {
        let t = Double(clampedProgress(progress))
        return max(0, min(1, 1.0 - (t / 0.6)))
    }

    /// Subtle cross-fade opacity for the destination accessory-panel content layer (`0 -> 1` across 25%..100%).
    public static func destinationContentOpacity(progress: CGFloat) -> Double {
        let t = Double(clampedProgress(progress))
        return max(0, min(1, (t - 0.25) / 0.75))
    }

    /// Subtle outer-card opacity envelope so takeoff and landing blend smoothly into the source/target surfaces.
    public static func cardOpacity(progress: CGFloat) -> Double {
        let t = Double(clampedProgress(progress))
        if t < 0.08 {
            return 0.88 + (t / 0.08) * 0.12
        }
        if t > 0.92 {
            return 1.0 - ((t - 0.92) / 0.08) * 0.06
        }
        return 1.0
    }

    /// Scales the arc height proportionally to travel distance while keeping motion tasteful.
    public static func recommendedArcHeight(from source: CGRect, to destination: CGRect) -> CGFloat {
        let dx = destination.midX - source.midX
        let dy = destination.midY - source.midY
        let distance = hypot(dx, dy)
        return min(max(distance * 0.08, 22), 64)
    }
}

// MARK: - Transparent Click-Through Overlay Window

@MainActor
@Observable
private final class TransitionOverlayState {
    var kind: SkydivePermissionKind = .screenRecording
    var progress: CGFloat = 0
    var cornerRadius: CGFloat = PermissionRowTransitionGeometry.defaultSourceCornerRadius
    var isForward: Bool = true
    var cardOpacity: Double = 1.0
}

@MainActor
public final class SystemSettingsAccessoryTransitionOverlayWindow: NSPanel {
    private let state: TransitionOverlayState

    fileprivate init(state: TransitionOverlayState) {
        self.state = state
        let rootView = TransitionOverlayCardView(state: state)
        let hostingView = NSHostingView(rootView: rootView)

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 76),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 76))
        container.wantsLayer = true
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        contentView = container
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

public typealias SystemSettingsAccessoryTransitionOverlayReplicantWindow = SystemSettingsAccessoryTransitionOverlayWindow

private struct TransitionOverlayCardView: View {
    @Bindable var state: TransitionOverlayState

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: state.cornerRadius, style: .continuous)
        let morphProgress: CGFloat = state.isForward ? state.progress : (1 - state.progress)
        let rowOpacity = PermissionRowTransitionGeometry.sourceContentOpacity(progress: morphProgress)
        let panelOpacity = PermissionRowTransitionGeometry.destinationContentOpacity(progress: morphProgress)

        ZStack(alignment: .topLeading) {
            // Compact source permission-row layer
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(cobalt.opacity(0.22))
                        .frame(width: 40, height: 40)
                    Image(systemName: state.kind.symbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color(red: 0.48, green: 0.76, blue: 1.0))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.kind.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(state.kind.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .opacity(rowOpacity)

            // Destination docked accessory-card header layer
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 56, height: 22)
                    Spacer(minLength: 4)
                    Capsule()
                        .fill(cobalt.opacity(0.28))
                        .frame(width: 64, height: 22)
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                        .frame(width: 64, height: 22)
                }

                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(cobalt.opacity(0.22))
                            .frame(width: 40, height: 40)
                        Image(systemName: state.kind.symbolName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color(red: 0.48, green: 0.78, blue: 1.0))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(accessoryTitle)
                            .font(.system(size: 14.5, weight: .bold))
                            .lineLimit(1)
                        Text("Opening Privacy & Security in System Settings…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(cobalt.opacity(0.13))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(cobalt.opacity(0.32), lineWidth: 1)
                    )
                    .frame(height: 54)

                Spacer(minLength: 0)
            }
            .padding(16)
            .opacity(panelOpacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transitionLiquidGlassSurface(shape: shape)
        .opacity(state.cardOpacity)
    }

    private var accessoryTitle: String {
        switch state.kind {
        case .screenRecording: return "Allow Screen Recording"
        case .accessibility: return "Allow Accessibility"
        case .microphone: return "Allow Microphone"
        }
    }
}

private extension View {
    @ViewBuilder
    func transitionLiquidGlassSurface(shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.30),
                    in: shape
                )
                .glassEffect(.regular, in: shape)
                .clipShape(shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.9)
                )
        } else {
            self
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.30),
                    in: shape
                )
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.95)
                )
        }
        #else
        self
            .background(
                Color(nsColor: .windowBackgroundColor).opacity(0.30),
                in: shape
            )
            .background(.regularMaterial, in: shape)
            .overlay(
                shape
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.95)
            )
        #endif
    }
}

// MARK: - Cross-Window Flying Transition Controller

/// Drives a smooth 60–120fps vsync-locked spring arc between a permission row card and the
/// docked `SystemSettingsAccessoryWindow`, automatically skipping animation under Reduce Motion.
@MainActor
public final class SystemSettingsAccessoryTransitionController: NSObject {
    public private(set) var isAnimating: Bool = false

    public var currentOverlayFrame: CGRect? {
        guard isAnimating, let frame = overlayWindow?.frame, PermissionRowSourceRegistry.isValidScreenFrame(frame) else {
            return nil
        }
        return frame
    }

    private let state = TransitionOverlayState()
    private var overlayWindow: SystemSettingsAccessoryTransitionOverlayWindow?
    private var displayLink: CADisplayLink?
    private var fallbackLoopTask: Task<Void, Never>?
    private var fallbackDeadlineTask: Task<Void, Never>?

    private var startTime: CFTimeInterval = 0
    private var duration: TimeInterval = PermissionRowTransitionGeometry.defaultDuration
    private var sourceFrame: CGRect = .zero
    private var destinationFrame: CGRect = .zero
    private var sourceCornerRadius: CGFloat = PermissionRowTransitionGeometry.defaultSourceCornerRadius
    private var destinationCornerRadius: CGFloat = PermissionRowTransitionGeometry.defaultDestinationCornerRadius
    private var arcHeight: CGFloat = PermissionRowTransitionGeometry.defaultArcHeight
    private var isForward: Bool = true
    private var completion: (@MainActor () -> Void)?
    private let reduceMotionProvider: () -> Bool

    public init(reduceMotionProvider: @escaping () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }) {
        self.reduceMotionProvider = reduceMotionProvider
        super.init()
    }

    public var shouldReduceMotion: Bool {
        reduceMotionProvider()
    }

    /// Updates the in-flight destination frame if System Settings repositions while the card is mid-air.
    public func updateDestinationFrame(_ frame: CGRect) {
        guard isAnimating, PermissionRowSourceRegistry.isValidScreenFrame(frame) else { return }
        destinationFrame = frame
    }

    public func animateForward(
        for kind: SkydivePermissionKind,
        from sourceFrame: CGRect,
        to destinationFrame: CGRect,
        duration: TimeInterval = PermissionRowTransitionGeometry.defaultDuration,
        onComplete: @escaping @MainActor () -> Void
    ) {
        animate(
            for: kind,
            from: sourceFrame,
            to: destinationFrame,
            sourceCornerRadius: PermissionRowTransitionGeometry.defaultSourceCornerRadius,
            destinationCornerRadius: PermissionRowTransitionGeometry.defaultDestinationCornerRadius,
            isForward: true,
            duration: duration,
            onComplete: onComplete
        )
    }

    public func animateReverse(
        for kind: SkydivePermissionKind,
        from sourceFrame: CGRect,
        to destinationFrame: CGRect,
        duration: TimeInterval = PermissionRowTransitionGeometry.defaultDuration,
        onComplete: @escaping @MainActor () -> Void
    ) {
        animate(
            for: kind,
            from: sourceFrame,
            to: destinationFrame,
            sourceCornerRadius: PermissionRowTransitionGeometry.defaultDestinationCornerRadius,
            destinationCornerRadius: PermissionRowTransitionGeometry.defaultSourceCornerRadius,
            isForward: false,
            duration: duration,
            onComplete: onComplete
        )
    }

    public func cancel() {
        stopDisplayLink()
        fallbackLoopTask?.cancel()
        fallbackLoopTask = nil
        fallbackDeadlineTask?.cancel()
        fallbackDeadlineTask = nil
        isAnimating = false
        completion = nil
        overlayWindow?.orderOut(nil)
    }

    private func animate(
        for kind: SkydivePermissionKind,
        from sourceFrame: CGRect,
        to destinationFrame: CGRect,
        sourceCornerRadius: CGFloat,
        destinationCornerRadius: CGFloat,
        isForward: Bool,
        duration: TimeInterval,
        onComplete: @escaping @MainActor () -> Void
    ) {
        cancel()

        guard !shouldReduceMotion,
              duration > 0.01,
              PermissionRowSourceRegistry.isValidScreenFrame(sourceFrame),
              PermissionRowSourceRegistry.isValidScreenFrame(destinationFrame) else {
            onComplete()
            return
        }

        let delta = hypot(destinationFrame.midX - sourceFrame.midX, destinationFrame.midY - sourceFrame.midY)
            + abs(destinationFrame.width - sourceFrame.width)
            + abs(destinationFrame.height - sourceFrame.height)
        guard delta >= 4 else {
            onComplete()
            return
        }

        let window = ensureOverlayWindow()
        self.sourceFrame = sourceFrame
        self.destinationFrame = destinationFrame
        self.sourceCornerRadius = sourceCornerRadius
        self.destinationCornerRadius = destinationCornerRadius
        self.arcHeight = PermissionRowTransitionGeometry.recommendedArcHeight(from: sourceFrame, to: destinationFrame)
        self.isForward = isForward
        self.duration = duration
        self.completion = onComplete
        self.startTime = CACurrentMediaTime()
        self.isAnimating = true

        state.kind = kind
        state.isForward = isForward
        state.progress = 0
        state.cornerRadius = sourceCornerRadius
        state.cardOpacity = PermissionRowTransitionGeometry.cardOpacity(progress: 0)

        window.setFrame(sourceFrame, display: true)
        window.orderFrontRegardless()

        if let link = window.contentView?.displayLink(target: self, selector: #selector(handleDisplayLink(_:))) {
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            // Fallback high-cadence timer loop if display link cannot be attached.
            startFallbackTimerLoop()
        }

        // Safety deadline so completion always runs even if a display sleeps mid-flight.
        let deadlineNs = UInt64((duration + 0.15) * 1_000_000_000)
        fallbackDeadlineTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: deadlineNs)
            guard let self, self.isAnimating else { return }
            self.finishAnimation()
        }
    }

    private func ensureOverlayWindow() -> SystemSettingsAccessoryTransitionOverlayWindow {
        if let overlayWindow {
            return overlayWindow
        }
        let created = SystemSettingsAccessoryTransitionOverlayWindow(state: state)
        overlayWindow = created
        return created
    }

    @objc
    private func handleDisplayLink(_ link: CADisplayLink) {
        stepAnimation()
    }

    private func startFallbackTimerLoop() {
        let refreshHz = Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        let clampedHz = min(max(refreshHz, 60), 120)
        let frameNs = UInt64((1.0 / clampedHz) * 1_000_000_000)

        fallbackLoopTask?.cancel()
        fallbackLoopTask = Task { @MainActor [weak self] in
            while let self, self.isAnimating, !Task.isCancelled {
                self.stepAnimation()
                try? await Task.sleep(nanoseconds: frameNs)
            }
        }
    }

    private func stepAnimation() {
        guard isAnimating else { return }
        let elapsed = CACurrentMediaTime() - startTime
        let rawProgress = CGFloat(min(max(elapsed / duration, 0), 1))
        let eased = PermissionRowTransitionGeometry.springEase(rawProgress)

        let frame = PermissionRowTransitionGeometry.interpolatedFrame(
            from: sourceFrame,
            to: destinationFrame,
            progress: eased,
            arcHeight: arcHeight
        )
        let radius = PermissionRowTransitionGeometry.interpolatedCornerRadius(
            from: sourceCornerRadius,
            to: destinationCornerRadius,
            progress: eased
        )

        state.progress = eased
        state.cornerRadius = radius
        state.cardOpacity = PermissionRowTransitionGeometry.cardOpacity(progress: eased)
        overlayWindow?.setFrame(frame, display: true)

        if rawProgress >= 1.0 {
            finishAnimation()
        }
    }

    private func finishAnimation() {
        stopDisplayLink()
        fallbackLoopTask?.cancel()
        fallbackLoopTask = nil
        fallbackDeadlineTask?.cancel()
        fallbackDeadlineTask = nil

        guard isAnimating else { return }
        isAnimating = false

        state.progress = 1.0
        state.cornerRadius = destinationCornerRadius
        state.cardOpacity = 1.0
        overlayWindow?.setFrame(destinationFrame, display: true)

        let pendingCompletion = completion
        completion = nil

        // Reveal the destination window before ordering out the replicant so handoff has zero flicker.
        pendingCompletion?()
        overlayWindow?.orderOut(nil)
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }
}
