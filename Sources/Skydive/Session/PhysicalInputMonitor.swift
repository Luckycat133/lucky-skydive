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
public final class PhysicalInputMonitor: @unchecked Sendable {
    public var onDoubleEscape: (() -> Void)?
    public var onPhysicalInterruption: ((String) -> Void)?
    public var onPacingTab: (() -> Void)?

    public var isAgentOperating: Bool {
        get { lock.withLock { _isAgentOperating } }
        set { lock.withLock { _isAgentOperating = newValue } }
    }

    public var isClickReviewPending: Bool {
        get { lock.withLock { _isClickReviewPending } }
        set { lock.withLock { _isClickReviewPending = newValue } }
    }

    private let lock = NSLock()
    private var _isAgentOperating = false
    private var _isClickReviewPending = false
    private var lastEscapeTime: TimeInterval = 0
    private var lastPhysicalPointerPoint: CGPoint?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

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
        return true
    }

    public func stop() {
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

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        // Ignore Skydive's own synthetic CGEvent actions
        if event.getIntegerValueField(.eventSourceUserData) == DesktopInput.syntheticEventUserData {
            return
        }

        switch type {
        case .keyDown:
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
                DispatchQueue.main.async { [weak self] in
                    self?.onPacingTab?()
                }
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
            let movedSignificantly = lock.withLock { () -> Bool in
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
