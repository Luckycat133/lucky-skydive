import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import SkydiveSupport

/// Companion mode for the miniature 6-petal `BlossomCursor` badge attached to the agent cursor.
public enum BlossomCursorMode: String, Codable, CaseIterable, Sendable {
    case text
    case voice
    case stopped
}

/// Visual presentation style for the miniature 6-petal `BlossomCursor` companion.
public enum BlossomCursorAppearance: String, Codable, CaseIterable, Sendable {
    case ghost
    case docked
}

/// Balanced 0/1 guard around CoreGraphics `_CGDisplayHideCursor` / `_CGDisplayShowCursor`
/// (`Skydive.SystemCursor`) so the raw macOS pointer never stays hidden due to duplicate
/// hides, missed restores, or unbalanced reference counts.
public final class SystemCursorVisibilityGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var isSystemCursorHidden = false
    private let hideAction: @Sendable () -> Void
    private let showAction: @Sendable () -> Void

    public var isHidden: Bool {
        lock.withLock { isSystemCursorHidden }
    }

    public init(
        hideAction: @escaping @Sendable () -> Void = { _ = CGDisplayHideCursor(CGMainDisplayID()) },
        showAction: @escaping @Sendable () -> Void = { _ = CGDisplayShowCursor(CGMainDisplayID()) }
    ) {
        self.hideAction = hideAction
        self.showAction = showAction
    }

    deinit {
        restoreIfNeeded()
    }

    @discardableResult
    public func hideIfNeeded() -> Bool {
        let shouldHide = lock.withLock { () -> Bool in
            guard !isSystemCursorHidden else { return false }
            isSystemCursorHidden = true
            return true
        }
        if shouldHide {
            hideAction()
        }
        return shouldHide
    }

    @discardableResult
    public func restoreIfNeeded() -> Bool {
        let shouldShow = lock.withLock { () -> Bool in
            guard isSystemCursorHidden else { return false }
            isSystemCursorHidden = false
            return true
        }
        if shouldShow {
            showAction()
        }
        return shouldShow
    }
}

/// Animated AI agent cursor overlay & concentric Liquid-Glass click ripples mirroring
/// `Skydive.SkydiveCursorView` and `Skydive.SkydiveCursorMotion`, including the 6-petal
/// `BlossomCursor` companion mode.
@MainActor
public final class SkydiveCursorOverlay {
    public var treatment: CursorTreatment = .skydive {
        didSet {
            cursorView?.treatment = treatment
            if !Self.shouldHideSystemCursor(for: treatment) {
                restoreSystemCursorIfNeeded()
            } else if panel?.isVisible == true {
                hideSystemCursorIfNeeded()
            }
        }
    }

    public var blossomMode: BlossomCursorMode = .text {
        didSet { cursorView?.blossomMode = blossomMode }
    }

    public var blossomAppearance: BlossomCursorAppearance = .ghost {
        didSet { cursorView?.blossomAppearance = blossomAppearance }
    }

    public var showsBlossomCompanion: Bool = true {
        didSet { cursorView?.showsBlossomCompanion = showsBlossomCompanion }
    }

    public var isSystemCursorHidden: Bool {
        systemCursorGuard.isHidden
    }

    public nonisolated static func shouldHideSystemCursor(for treatment: CursorTreatment) -> Bool {
        treatment != .system && treatment != .clickEffects
    }

    private var panel: NSPanel?
    private var cursorView: AgentCursorCanvasView?
    private var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())
    private let systemCursorGuard = SystemCursorVisibilityGuard()
    private var terminationObserver: NotificationObserverToken?

    public init() {
        let cursorGuard = systemCursorGuard
        terminationObserver = NotificationObserverToken(
            center: .default,
            forName: NSApplication.willTerminateNotification
        ) { _ in
            cursorGuard.restoreIfNeeded()
        }
    }

    deinit {
        terminationObserver?.invalidate()
        systemCursorGuard.restoreIfNeeded()
    }

    public func hideSystemCursorIfNeeded() {
        systemCursorGuard.hideIfNeeded()
    }

    public func restoreSystemCursorIfNeeded() {
        systemCursorGuard.restoreIfNeeded()
    }

    public func show(on screen: NSScreen? = NSScreen.main) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }

        if let num = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayBounds = CGDisplayBounds(num.uint32Value)
        }

        if panel == nil {
            let win = NSPanel(
                contentRect: targetScreen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.isReleasedWhenClosed = false

            let view = AgentCursorCanvasView(frame: CGRect(origin: .zero, size: targetScreen.frame.size))
            view.treatment = treatment
            view.blossomMode = blossomMode
            view.blossomAppearance = blossomAppearance
            view.showsBlossomCompanion = showsBlossomCompanion
            view.autoresizingMask = [.width, .height]
            win.contentView = view
            self.panel = win
            self.cursorView = view
        } else {
            panel?.setFrame(targetScreen.frame, display: true)
            cursorView?.frame = CGRect(origin: .zero, size: targetScreen.frame.size)
        }
        panel?.orderFrontRegardless()
        cursorView?.setActive(true)
        if Self.shouldHideSystemCursor(for: treatment) {
            hideSystemCursorIfNeeded()
        } else {
            restoreSystemCursorIfNeeded()
        }
    }

    public func attach(to screen: NSScreen) {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayBounds = CGDisplayBounds(num.uint32Value)
        }
        panel?.setFrame(screen.frame, display: true)
        cursorView?.frame = CGRect(origin: .zero, size: screen.frame.size)
    }

    public func hide() {
        cursorView?.setActive(false)
        panel?.orderOut(nil)
        restoreSystemCursorIfNeeded()
    }

    public func updatePosition(_ globalPoint: CGPoint) {
        guard treatment != .system else { return }
        if panel == nil { show() }
        let local = CGPoint(x: globalPoint.x - displayBounds.minX, y: globalPoint.y - displayBounds.minY)
        cursorView?.updatePosition(local)
    }

    public func triggerClickRipple(at globalPoint: CGPoint, button: MouseButtonKind) {
        guard treatment != .system else { return }
        if panel == nil { show() }
        let local = CGPoint(x: globalPoint.x - displayBounds.minX, y: globalPoint.y - displayBounds.minY)
        cursorView?.triggerRipple(at: local, isSecondary: button == .right)
    }

    /// Displays a crisp, non-blocking Liquid-Glass highlight pulse around a target control's live bounding box.
    /// When `isBackground == true`, reveals the highlight overlay WITHOUT hiding or moving the user's cursor.
    public func triggerElementHighlight(rect globalRect: CGRect, label: String? = nil, isBackground: Bool = false) {
        guard globalRect.width >= 2, globalRect.height >= 2 else { return }
        if panel == nil {
            if isBackground {
                showHighlightOnly()
            } else {
                show()
            }
        } else if panel?.isVisible == false {
            panel?.orderFrontRegardless()
            cursorView?.setActive(true)
        }
        let localRect = CGRect(
            x: globalRect.minX - displayBounds.minX,
            y: globalRect.minY - displayBounds.minY,
            width: globalRect.width,
            height: globalRect.height
        )
        cursorView?.triggerElementHighlight(rect: localRect, label: label, isBackground: isBackground)
    }

    /// Brings up the transparent overlay canvas for background highlight pulses without hiding the system cursor.
    private func showHighlightOnly(on screen: NSScreen? = NSScreen.main) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }
        if let num = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayBounds = CGDisplayBounds(num.uint32Value)
        }
        if panel == nil {
            let win = NSPanel(
                contentRect: targetScreen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.isReleasedWhenClosed = false

            let view = AgentCursorCanvasView(frame: CGRect(origin: .zero, size: targetScreen.frame.size))
            view.treatment = treatment
            view.blossomMode = blossomMode
            view.blossomAppearance = blossomAppearance
            view.showsBlossomCompanion = showsBlossomCompanion
            view.autoresizingMask = [.width, .height]
            win.contentView = view
            self.panel = win
            self.cursorView = view
        }
        panel?.orderFrontRegardless()
        cursorView?.setActive(true)
    }
}

/// Spring-driven agent cursor kinematics mirroring `Skydive.SkydiveCursorMotion`:
/// critically damped position chase, velocity-derived heading tilt, speed stretch,
/// a fading comet trail, and a damped click press-compression squash.
