import AppKit
import QuartzCore
import SwiftUI

/// Borderless top-anchored floating Liquid-Glass HUD panel mirroring `Skydive.LauncherPanel`.
///
/// Flight physics:
/// - Horizontal drag moves the composer freely (rubber-banded past the edges) and, on release,
///   magnetically snaps to the Left / Center / Right anchor with momentum projection and a
///   spring-overshoot `NSAnimationContext` animation.
/// - Vertical drag-swipe gives tactile rubber-band feedback; a downward swipe collapses
///   `.expanded` → `.collapsed`, an upward swipe expands `.collapsed` → `.expanded`.
/// - Auto-height resizing always keeps the top edge anchored.
@MainActor
public final class LauncherPanelController {
    private let session: DesktopSession
    private var panel: FloatingComposerPanel?
    private var hostingView: NSHostingView<GlassComposerView>?
    private let onOpenSettings: () -> Void
    private let onOpenInspector: () -> Void
    private let onOpenNotes: () -> Void
    private let onOpenHistory: () -> Void
    private let dockTile = GlassDockTileController()

    private var anchor: ComposerPlacementAnchor = .stored
    private var activeScreen: NSScreen?
    private var dragOriginFrame: NSRect = .zero
    private var isSnapAnimating = false
    private var snapGeneration = 0
    private var pendingContentHeight: CGFloat?

    /// Transparent horizontal padding around the visible glass inside the panel.
    private let contentInset: CGFloat = 36
    /// Projected vertical travel (pt) that commits a collapse / expand swipe.
    private let swipeCommitDistance: CGFloat = 44
    private let verticalRubberBandLimit: CGFloat = 30

    public init(
        session: DesktopSession,
        onOpenSettings: @escaping () -> Void,
        onOpenInspector: @escaping () -> Void,
        onOpenNotes: @escaping () -> Void,
        onOpenHistory: @escaping () -> Void = {}
    ) {
        self.session = session
        self.onOpenSettings = onOpenSettings
        self.onOpenInspector = onOpenInspector
        self.onOpenNotes = onOpenNotes
        self.onOpenHistory = onOpenHistory
        dockTile.bind(to: session)
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public func show(expand: Bool = true) {
        session.captureBorrowedFocusBeforeSummon()
        if panel == nil {
            createPanel()
        }
        if expand {
            session.glassForm = .expanded
        }
        positionAtAnchor()
        panel?.orderFrontRegardless()
        panel?.makeKey()
        NSApp.activate(ignoringOtherApps: false)
        session.isComposerVisible = true
    }

    public func hide() {
        panel?.orderOut(nil)
        session.isComposerVisible = false
    }

    public func toggle() {
        if isVisible && session.glassForm == .expanded {
            hide()
        } else {
            let willStartVoice = session.preferences.opensWithVoice && !session.isVoiceActive
            if willStartVoice {
                session.glassForm = .collapsed
                show(expand: false)
                session.startVoiceMode()
            } else {
                show(expand: true)
            }
        }
    }

    public func reposition() {
        positionAtAnchor()
    }

    private func createPanel() {
        let contentView = GlassComposerView(
            session: session,
            onOpenSettings: onOpenSettings,
            onOpenInspector: onOpenInspector,
            onOpenNotes: onOpenNotes,
            onOpenHistory: onOpenHistory,
            onHidePanel: { [weak self] in self?.hide() },
            onContentHeightChanged: { [weak self] newHeight in
                self?.resizeKeepingTopAnchored(contentHeight: newHeight)
            }
        )
        let hosting = NSHostingView(rootView: contentView)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.wantsLayer = true
        hosting.layer?.isOpaque = false
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        self.hostingView = hosting

        let win = FloatingComposerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 120),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = .floating
        // Window dragging is owned by the flight-physics drag handler below.
        win.isMovableByWindowBackground = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        win.isReleasedWhenClosed = false
        win.contentView = hosting
        win.onDragBegan = { [weak self] _ in self?.beginDrag() }
        win.onDragChanged = { [weak self] translation, axis in
            self?.updateDrag(translation: translation, axis: axis)
        }
        win.onDragEnded = { [weak self] translation, velocity, axis in
            self?.endDrag(translation: translation, velocity: velocity, axis: axis)
        }

        self.panel = win
    }

    // MARK: - Top-anchored auto height

    private func targetHeight(forContentHeight contentHeight: CGFloat) -> CGFloat {
        max(92, min(580, ceil(contentHeight) + 6))
    }

    private func resizeKeepingTopAnchored(contentHeight: CGFloat) {
        guard let panel else { return }
        if isSnapAnimating {
            // Applied once the snap spring settles so the two frame animations never fight.
            pendingContentHeight = contentHeight
            return
        }
        let targetHeight = targetHeight(forContentHeight: contentHeight)
        guard abs(panel.frame.height - targetHeight) > 1.0 else { return }
        let topEdge = panel.frame.maxY
        var nextFrame = panel.frame
        nextFrame.size.height = targetHeight
        nextFrame.origin.y = topEdge - targetHeight
        panel.setFrame(nextFrame, display: true, animate: false)
    }

    // MARK: - Placement

    private func anchoredTopEdge(in visible: CGRect) -> CGFloat {
        visible.maxY - CGFloat(session.preferences.composerTopOffset)
    }

    private func currentVisibleFrame() -> CGRect? {
        (panel?.screen ?? activeScreen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    private func positionAtAnchor() {
        guard let panel else { return }
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        activeScreen = screen

        let visible = screen.visibleFrame
        let fitting = hostingView?.fittingSize ?? NSSize(width: 540, height: 120)
        let width = max(520, fitting.width)
        let height = max(92, min(560, fitting.height))
        let originX = anchor.originX(panelWidth: width, in: visible, contentInset: contentInset)
        let originY = anchoredTopEdge(in: visible) - height
        cancelSnapAnimation()
        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
    }

    /// Halts any in-flight `animator().setFrame` snap at the panel's current on-screen frame.
    ///
    /// A plain `setFrame` does not stop a running animator frame animation (it keeps
    /// interpolating towards its old target); replacing it with a zero-duration animator
    /// `setFrame` to the current frame does. Bumping `snapGeneration` makes the stale
    /// completion handler a no-op.
    private func cancelSnapAnimation() {
        guard let panel else { return }
        isSnapAnimating = false
        snapGeneration &+= 1
        let current = panel.frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            panel.animator().setFrame(current, display: true)
        }
    }

    // MARK: - Drag / swipe flight physics

    private func beginDrag() {
        guard let panel else { return }
        // Grabbing mid-flight interrupts the snap spring at its current position.
        cancelSnapAnimation()
        dragOriginFrame = panel.frame
    }

    private func updateDrag(translation: CGVector, axis: ComposerDragAxis) {
        guard let panel, let visible = currentVisibleFrame() else { return }
        var frame = panel.frame
        let top = anchoredTopEdge(in: visible)
        switch axis {
        case .horizontal:
            frame.origin.x = ComposerPlacementAnchor.rubberBandedOriginX(
                dragOriginFrame.origin.x + translation.dx,
                panelWidth: frame.width,
                in: visible,
                contentInset: contentInset
            )
            frame.origin.y = top - frame.height
        case .vertical:
            let offset = ComposerPlacementAnchor.rubberBand(translation.dy, limit: verticalRubberBandLimit)
            frame.origin.x = dragOriginFrame.origin.x
            frame.origin.y = top + offset - frame.height
        }
        panel.setFrame(frame, display: true)
    }

    private func endDrag(translation: CGVector, velocity: CGVector, axis: ComposerDragAxis) {
        guard let panel, let visible = currentVisibleFrame() else { return }
        switch axis {
        case .horizontal:
            anchor = ComposerPlacementAnchor.resolve(
                releaseMidX: panel.frame.midX,
                velocityX: velocity.dx,
                panelWidth: panel.frame.width,
                in: visible,
                contentInset: contentInset
            )
            ComposerPlacementAnchor.stored = anchor
        case .vertical:
            // AppKit screen space is y-up: negative dy is a downward swipe.
            let projected = translation.dy + velocity.dy * 0.12
            if projected < -swipeCommitDistance, session.glassForm == .expanded {
                session.glassForm = .collapsed
            } else if projected > swipeCommitDistance, session.glassForm == .collapsed {
                session.glassForm = .expanded
            }
        }
        snapToAnchor(releaseSpeed: hypot(velocity.dx, velocity.dy))
    }

    private func snapToAnchor(releaseSpeed: CGFloat) {
        guard let panel, let visible = currentVisibleFrame() else { return }
        let height = pendingContentHeight.map { targetHeight(forContentHeight: $0) } ?? panel.frame.height
        pendingContentHeight = nil
        let width = panel.frame.width
        let target = NSRect(
            x: anchor.originX(panelWidth: width, in: visible, contentInset: contentInset),
            y: anchoredTopEdge(in: visible) - height,
            width: width,
            height: height
        )

        let distance = hypot(target.midX - panel.frame.midX, target.maxY - panel.frame.maxY)
        cancelSnapAnimation()
        guard distance > 0.5, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.setFrame(target, display: true)
            return
        }

        isSnapAnimating = true
        let generation = snapGeneration
        // Longer flights settle a touch slower; fast flicks land a touch quicker.
        let duration = max(0.26, min(0.5, 0.24 + Double(distance) / 1600 - Double(releaseSpeed) / 40_000))

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            // Spring-like curve with a gentle overshoot, mimicking a damped magnetic settle.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.26, 0.36, 1.0)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in self?.finishSnap(generation: generation) }
        })
    }

    private func finishSnap(generation: Int) {
        guard generation == snapGeneration else { return }
        isSnapAnimating = false
        if let pending = pendingContentHeight {
            pendingContentHeight = nil
            resizeKeepingTopAnchored(contentHeight: pending)
        }
    }
}

enum ComposerDragAxis: Sendable {
    case horizontal
    case vertical
}

/// Floating key-capable panel that classifies header-band drags into horizontal flight
/// or vertical swipe gestures without interfering with clicks or text selection.
private final class FloatingComposerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onDragBegan: ((ComposerDragAxis) -> Void)?
    var onDragChanged: ((CGVector, ComposerDragAxis) -> Void)?
    var onDragEnded: ((CGVector, CGVector, ComposerDragAxis) -> Void)?

    /// Height (pt) of the top band — composer capsule, Blossom and Ready pill — that acts as
    /// the drag handle. Mouse-downs below it (reply / guardian platters, whose SwiftUI
    /// `.textSelection` text is invisible to AppKit hit-testing) pass straight through.
    private let dragHandleBandHeight: CGFloat = 146
    private let activationDistance: CGFloat = 6
    private var mouseDownScreenPoint: CGPoint?
    private var mouseDownEventNumber = 0
    private var dragAxis: ComposerDragAxis?
    private var samples: [(point: CGPoint, time: TimeInterval)] = []

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            resetTracking()
            if isInDragHandleBand(event), !hitsTextInput(event) {
                let point = NSEvent.mouseLocation
                mouseDownScreenPoint = point
                mouseDownEventNumber = event.eventNumber
                samples = [(point, event.timestamp)]
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            guard let start = mouseDownScreenPoint else {
                super.sendEvent(event)
                return
            }
            let point = NSEvent.mouseLocation
            recordSample(point, time: event.timestamp)
            let translation = CGVector(dx: point.x - start.x, dy: point.y - start.y)

            if dragAxis == nil {
                guard hypot(translation.dx, translation.dy) >= activationDistance else {
                    super.sendEvent(event)
                    return
                }
                let axis: ComposerDragAxis = abs(translation.dx) >= abs(translation.dy) ? .horizontal : .vertical
                dragAxis = axis
                cancelContentTracking(with: event)
                onDragBegan?(axis)
            }
            if let axis = dragAxis {
                onDragChanged?(translation, axis)
            }

        case .leftMouseUp:
            if let axis = dragAxis, let start = mouseDownScreenPoint {
                let point = NSEvent.mouseLocation
                recordSample(point, time: event.timestamp)
                let translation = CGVector(dx: point.x - start.x, dy: point.y - start.y)
                let velocity = releaseVelocity()
                resetTracking()
                onDragEnded?(translation, velocity, axis)
                return
            }
            resetTracking()
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    private func resetTracking() {
        mouseDownScreenPoint = nil
        dragAxis = nil
        samples.removeAll(keepingCapacity: true)
    }

    private func recordSample(_ point: CGPoint, time: TimeInterval) {
        samples.append((point, time))
        if samples.count > 8 {
            samples.removeFirst(samples.count - 8)
        }
    }

    /// Velocity (pt/s, screen space) over the final ~100ms of the gesture.
    private func releaseVelocity() -> CGVector {
        guard let last = samples.last else { return .zero }
        let window = samples.filter { last.time - $0.time <= 0.1 }
        guard let first = window.first, last.time - first.time > 0.008 else { return .zero }
        let dt = CGFloat(last.time - first.time)
        return CGVector(dx: (last.point.x - first.point.x) / dt, dy: (last.point.y - first.point.y) / dt)
    }

    /// Ends any SwiftUI press tracking (e.g. a Button) that began on mouse-down by delivering
    /// a mouse-up far outside the window, so the control cancels instead of firing.
    private func cancelContentTracking(with event: NSEvent) {
        guard let cancelUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: -10_000, y: -10_000),
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: mouseDownEventNumber,
            clickCount: 1,
            pressure: 0
        ) else { return }
        super.sendEvent(cancelUp)
    }

    /// Window coordinates are y-up, so the header band is the top `dragHandleBandHeight` pt.
    private func isInDragHandleBand(_ event: NSEvent) -> Bool {
        let windowHeight = contentView?.bounds.height ?? frame.height
        return event.locationInWindow.y >= windowHeight - dragHandleBandHeight
    }

    /// Text inputs keep native click-drag selection instead of moving the panel.
    private func hitsTextInput(_ event: NSEvent) -> Bool {
        guard let content = contentView else { return false }
        let point = content.convert(event.locationInWindow, from: nil)
        var view = content.hitTest(point)
        while let current = view, current !== content {
            if current is NSText || current is NSTextField || current is NSTextView {
                return true
            }
            view = current.superview
        }
        return false
    }
}
