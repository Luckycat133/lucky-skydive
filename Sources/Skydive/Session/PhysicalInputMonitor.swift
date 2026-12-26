import AppKit
import Carbon
import CoreGraphics
import DesktopControl
import Foundation
import SkydiveSupport

/// Global physical input safety monitor mirroring `Skydive.PhysicalInputMonitor` and
/// `Skydive.UserInputInterruption`:
/// - Double-press Escape immediately stops Skydive and releases all held inputs.
/// - Moving the physical mouse or typing while Skydive is operating instantly revokes control.
/// - Pressing Tab while a Click Pacing review is active immediately continues the click.
///   While a review is pending, an active `.defaultTap` consumes Tab so it never leaks
///   into the target app; the passive `.listenOnly` tap handles everything else.
public final class PhysicalInputMonitor: @unchecked Sendable {
    public var onDoubleEscape: (() -> Void)?
    public var onPhysicalInterruption: ((String) -> Void)?
    public var onPacingTab: (() -> Void)?
    /// Called on the event-tap thread for every real (non-synthetic, non-autorepeat) physical keyDown.
    public var onPhysicalKeyDown: (@Sendable () -> Void)?

    public var isAgentOperating: Bool {
        get { lock.withLock { _isAgentOperating } }
        set {
            lock.withLock {
                _isAgentOperating = newValue
                if !newValue {
                    lastPhysicalPointerPoint = nil
                }
            }
        }
    }

    public var isClickReviewPending: Bool {
        get { lock.withLock { _isClickReviewPending } }
        set {
            let generation: UInt64 = lock.withLock {
                _isClickReviewPending = newValue
                _tabSwallowGeneration &+= 1
                return _tabSwallowGeneration
            }
            let applyTap: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                let currentGeneration = self.lock.withLock { self._tabSwallowGeneration }
                guard currentGeneration == generation else { return }
                self.updateTabSwallowTap()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(applyTap)
            } else {
                DispatchQueue.main.async { applyTap() }
            }
        }
    }

    private let lock = NSLock()
    private var _isAgentOperating = false
    private var _isClickReviewPending = false
    private var _tabSwallowGeneration: UInt64 = 0
    private var lastEscapeTime: TimeInterval = 0
    private var lastPhysicalPointerPoint: CGPoint?
    private var lastSyntheticMouseTime: TimeInterval = 0
    private var lastSyntheticMousePoint: CGPoint?
    private var lastPacingTabTimestamp: CGEventTimestamp = 0
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    // Active Tab-consuming tap, alive only while a Click Pacing review is pending (main thread only).
    private var tabSwallowTap: CFMachPort?
    private var tabSwallowSource: CFRunLoopSource?

    public init() {}

    deinit {
        stop()
    }

    @discardableResult
    public func start() -> Bool {
        stop()
        guard AXIsProcessTrusted() else { return false }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userData -> Unmanaged<CGEvent>? in
                guard let userData else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<PhysicalInputMonitor>.fromOpaque(userData).takeUnretainedValue()
                monitor.handleEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        updateTabSwallowTap()
        return true
    }

    public func stop() {
        teardownTabSwallowTap()
        lock.withLock {
            lastPhysicalPointerPoint = nil
            lastPacingTabTimestamp = 0
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
    }

    // MARK: - Active Tab-Swallowing Tap (Click Pacing)

    /// Installs the active tap while a review is pending (and the monitor is running);
    /// tears it down otherwise. Main thread only.
    private func updateTabSwallowTap() {
        if isClickReviewPending, eventTap != nil {
            installTabSwallowTapIfNeeded()
        } else {
            teardownTabSwallowTap()
        }
    }

    private func installTabSwallowTapIfNeeded() {
        if let tap = tabSwallowTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userData -> Unmanaged<CGEvent>? in
                guard let userData else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<PhysicalInputMonitor>.fromOpaque(userData).takeUnretainedValue()
                return monitor.handleTabSwallowEvent(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            // Fall back to the passive tap (Tab still continues the click, but is not consumed).
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        tabSwallowTap = tap
        tabSwallowSource = source
    }

    private func teardownTabSwallowTap() {
        if let tap = tabSwallowTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            tabSwallowTap = nil
        }
        if let source = tabSwallowSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            tabSwallowSource = nil
        }
    }

    private func handleTabSwallowEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = tabSwallowTap, isClickReviewPending {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard isClickReviewPending,
              type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.eventSourceUserData) != DesktopInput.syntheticEventUserData,
              Int(event.getIntegerValueField(.keyboardEventKeycode)) == kVK_Tab else {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            firePacingTabOnce(for: event)
        }
        // Consume Tab so it never reaches the target app.
        return nil
    }

    /// Both taps may observe the same Tab press; fire `onPacingTab` once per event.
    private func firePacingTabOnce(for event: CGEvent) {
        let ts = event.timestamp
        let isNew = lock.withLock { () -> Bool in
            guard ts != lastPacingTabTimestamp else { return false }
            lastPacingTabTimestamp = ts
            return true
        }
        guard isNew else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onPacingTab?()
        }
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        // Ignore Skydive's own synthetic CGEvent actions, while keeping `lastPhysicalPointerPoint`
        // synchronized with the agent's cursor position so a subsequent coalesced WindowServer
        // `mouseMoved` event never looks like a giant physical jump by the user.
        if event.getIntegerValueField(.eventSourceUserData) == DesktopInput.syntheticEventUserData {
            if type == .mouseMoved || type == .leftMouseDown || type == .rightMouseDown ||
                type == .leftMouseUp || type == .rightMouseUp ||
                type == .leftMouseDragged || type == .rightMouseDragged {
                let loc = event.location
                let now = ProcessInfo.processInfo.systemUptime
                lock.withLock {
                    lastPhysicalPointerPoint = loc
                    lastSyntheticMousePoint = loc
                    lastSyntheticMouseTime = now
                }
            }
            return
        }

        switch type {
        case .keyDown:
            // Held-key autorepeat makes no click sound; ignoring it keeps VAD usable while a key is held.
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                onPhysicalKeyDown?()
            }
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if keyCode == kVK_Escape {
                let now = ProcessInfo.processInfo.systemUptime
                let isDouble = lock.withLock { () -> Bool in
                    let delta = now - lastEscapeTime
                    lastEscapeTime = now
                    return delta <= SkydiveConstants.doubleEscapeWindowSeconds
                }
                if isDouble {
                    DispatchQueue.main.async { [weak self] in
                        self?.onDoubleEscape?()
                    }
                    return
                }
            }

            if keyCode == kVK_Tab, isClickReviewPending {
                firePacingTabOnce(for: event)
                return
            }

            if isAgentOperating {
                DispatchQueue.main.async { [weak self] in
                    self?.onPhysicalInterruption?("Keyboard input detected")
                }
            }

        case .mouseMoved:
            guard isAgentOperating else {
                lock.withLock { lastPhysicalPointerPoint = event.location }
                return
            }
            let pt = event.location
            let deltaX = event.getIntegerValueField(.mouseEventDeltaX)
            let deltaY = event.getIntegerValueField(.mouseEventDeltaY)
            let now = ProcessInfo.processInfo.systemUptime
            let movedSignificantly = lock.withLock { () -> Bool in
                // WindowServer frequently emits a coalesced zero-delta mouseMoved echo immediately
                // after synthetic CGEvent cursor moves; absorb it without falsely tripping takeover.
                if deltaX == 0 && deltaY == 0,
                   now - lastSyntheticMouseTime < 0.25 {
                    lastPhysicalPointerPoint = pt
                    return false
                }
                if let synthPt = lastSyntheticMousePoint,
                   now - lastSyntheticMouseTime < 0.25,
                   hypot(pt.x - synthPt.x, pt.y - synthPt.y) <= 24.0 {
                    lastPhysicalPointerPoint = pt
                    return false
                }
                defer { lastPhysicalPointerPoint = pt }
                guard let prev = lastPhysicalPointerPoint else { return false }
                return hypot(pt.x - prev.x, pt.y - prev.y) > 18.0
            }
            if movedSignificantly {
                DispatchQueue.main.async { [weak self] in
                    self?.onPhysicalInterruption?("Mouse moved by user")
                }
            }

        case .leftMouseDown, .rightMouseDown:
            if isAgentOperating {
                DispatchQueue.main.async { [weak self] in
                    self?.onPhysicalInterruption?("Mouse click by user")
                }
            }

        default:
            break
        }
    }
}
