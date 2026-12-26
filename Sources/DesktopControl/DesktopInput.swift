import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import SkydiveSupport

public struct DesktopInputSettings: Codable, Hashable, Sendable {
    public var cursorSpeed: CursorSpeed
    public var pressMilliseconds: Int
    public var textEventMilliseconds: Int
    public var keepMouseBelowMenuBar: Bool
    public var avoidDock: Bool
    public var symbolicHotKeysEnabled: Bool
    public var clickReviewMilliseconds: Int

    public init(
        cursorSpeed: CursorSpeed = .balanced,
        pressMilliseconds: Int = 45,
        textEventMilliseconds: Int = 12,
        keepMouseBelowMenuBar: Bool = false,
        avoidDock: Bool = false,
        symbolicHotKeysEnabled: Bool = true,
        clickReviewMilliseconds: Int = 0
    ) {
        self.cursorSpeed = cursorSpeed
        self.pressMilliseconds = pressMilliseconds
        self.textEventMilliseconds = textEventMilliseconds
        self.keepMouseBelowMenuBar = keepMouseBelowMenuBar
        self.avoidDock = avoidDock
        self.symbolicHotKeysEnabled = symbolicHotKeysEnabled
        self.clickReviewMilliseconds = clickReviewMilliseconds
    }
}

public struct PendingClickReview: Sendable, Equatable {
    public let id: UUID
    public let point: CGPoint
    public let description: String
    public let durationMs: Int

    public init(id: UUID = UUID(), point: CGPoint, description: String, durationMs: Int) {
        self.id = id
        self.point = point
        self.description = description
        self.durationMs = durationMs
    }
}

/// Real macOS CGEvent desktop automation executor mirroring `DesktopControl.DesktopInput`.
public final class DesktopInput: @unchecked Sendable {
    private var _settings: DesktopInputSettings
    public var settings: DesktopInputSettings {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue } }
    }
    public var displayBounds: CGRect
    public var pictureSize: CGSize

    /// Hooks into visual overlays & click pacing UI
    public var onCursorMove: ((CGPoint) -> Void)?
    public var onCursorClick: ((CGPoint, MouseButtonKind) -> Void)?
    public var onDrawingCommand: ((DesktopDrawing) -> Void)?
    public var onInkCommand: ((InkStrokeCommand) -> Void)?
    public var onClearAnnotations: ((String?) -> Void)?
    public var onPendingClickReview: ((PendingClickReview?) -> Void)?
    public var onSyntheticEventMarker: ((Bool) -> Void)?
    public var onCursorRestoreRequested: (() -> Void)?

    private let lock = NSLock()
    private let eventSource: CGEventSource?
    private var heldKeyCodes: Set<CGKeyCode> = []
    private var heldModifiers: CGEventFlags = []
    private var heldButtons: Set<MouseButtonKind> = []
    private var currentLocation: CGPoint
    private var isCancelledFlag = false
    private var activeReviewContinuation: CheckedContinuation<Bool, Never>?
    private let periodGuard = PeriodSubstitutionGuard()

    /// Private marker stored in `eventSourceUserData` so `PhysicalInputMonitor` distinguishes
    /// Skydive's synthetic input from real user physical mouse/keyboard input.
    public static let syntheticEventUserData: Int64 = 0x534B594449564501

    public init(
        settings: DesktopInputSettings = DesktopInputSettings(),
        displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID()),
        pictureSize: CGSize = CGDisplayBounds(CGMainDisplayID()).size
    ) {
        self._settings = settings
        self.displayBounds = displayBounds
        self.pictureSize = pictureSize
        self.eventSource = CGEventSource(stateID: .hidSystemState)
        self.currentLocation = CGEvent(source: nil)?.location ?? CGPoint(x: displayBounds.midX, y: displayBounds.midY)
    }

    public func updateGeometry(displayBounds: CGRect, pictureSize: CGSize) {
        lock.lock()
        self.displayBounds = displayBounds
        self.pictureSize = pictureSize
        lock.unlock()
    }

    public func resetCancellation() {
        lock.lock()
        isCancelledFlag = false
        lock.unlock()
        periodGuard.beginSession()
    }

    public func cancelAndReleaseAll() {
        lock.lock()
        isCancelledFlag = true
        let review = activeReviewContinuation
        activeReviewContinuation = nil
        lock.unlock()

        review?.resume(returning: false)
        onPendingClickReview?(nil)
        periodGuard.endSession()
        releaseAllHeldInputs()
        onCursorRestoreRequested?()
    }

    public func continuePendingReview() {
        lock.lock()
        let review = activeReviewContinuation
        activeReviewContinuation = nil
        lock.unlock()
        onPendingClickReview?(nil)
        review?.resume(returning: true)
    }

    public func executeAtDesktopPoint(_ desktopPt: CGPoint, button: MouseButtonKind, count: ClickCountKind) async throws {
        if checkCancelled() { throw SkydiveError.cancelled }
        try await movePointer(to: desktopPt, explicitSpeed: nil)
        if settings.clickReviewMilliseconds > 0 {
            let approved = await runClickReview(
                point: desktopPt,
                durationMs: settings.clickReviewMilliseconds,
                description: "\(button.rawValue.capitalized) click"
            )
            guard approved else { throw SkydiveError.cancelled }
        }
        try await performClick(at: desktopPt, button: button, count: count)
    }

    /// True background click via `CGEvent.postToPid(pid)` — zero cursor movement, zero focus steal.
    @discardableResult
    public func executeClickToPID(
        at desktopPoint: CGPoint,
        button: MouseButtonKind,
        count: ClickCountKind,
        pid: pid_t
    ) async throws -> Bool {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        guard pid > 0 else { return false }
        let desktopPt = desktopPoint
        let (downType, upType, cgButton): (CGEventType, CGEventType, CGMouseButton) = {
            switch button {
            case .left: return (.leftMouseDown, .leftMouseUp, .left)
            case .right: return (.rightMouseDown, .rightMouseUp, .right)
            case .middle: return (.otherMouseDown, .otherMouseUp, .center)
            }
        }()
        let totalClicks = Int(count.numericCount)
        for clickIndex in 1...totalClicks {
            if checkCancelled() { throw SkydiveError.cancelled }
            guard let down = CGEvent(mouseEventSource: eventSource, mouseType: downType, mouseCursorPosition: desktopPt, mouseButton: cgButton),
                  let up = CGEvent(mouseEventSource: eventSource, mouseType: upType, mouseCursorPosition: desktopPt, mouseButton: cgButton) else {
                return false
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            down.postToPid(pid)
            onSyntheticEventMarker?(false)
            try await Task.sleep(for: .milliseconds(max(16, settings.pressMilliseconds)))
            onSyntheticEventMarker?(true)
            up.postToPid(pid)
            onSyntheticEventMarker?(false)
            if clickIndex < totalClicks {
                let gapMs = settings.cursorSpeed == .fast ? 25 : 50
                try await Task.sleep(for: .milliseconds(gapMs))
            }
        }
        return true
    }

    /// Instant desktop click that saves the user's current physical mouse position, clicks at `desktopPoint`,
    /// and immediately restores the user's physical cursor so background/non-intrusive tasks never drag
    /// the user's pointer away across the screen.
    public func executeNonStealingDesktopClick(
        at desktopPoint: CGPoint,
        button: MouseButtonKind,
        count: ClickCountKind
    ) async throws {
        if checkCancelled() { throw SkydiveError.cancelled }
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        let savedUserPoint = CGEvent(source: nil)?.location
        let desktopPt = desktopPoint
        onCursorClick?(desktopPt, button)
        let totalClicks = Int(count.numericCount)
        for clickIndex in 1...totalClicks {
            if checkCancelled() { throw SkydiveError.cancelled }
            postMouseButton(button: button, down: true, at: desktopPt, clickCount: Int64(clickIndex))
            try await Task.sleep(for: .milliseconds(max(18, settings.pressMilliseconds)))
            postMouseButton(button: button, down: false, at: desktopPt, clickCount: Int64(clickIndex))
            if clickIndex < totalClicks {
                let gapMs = settings.cursorSpeed == .fast ? 25 : 50
                try await Task.sleep(for: .milliseconds(gapMs))
            }
        }
        if let savedUserPoint {
            onSyntheticEventMarker?(true)
            CGWarpMouseCursorPosition(savedUserPoint)
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            onSyntheticEventMarker?(false)
            lock.withLock { currentLocation = savedUserPoint }
        }
    }

    public func execute(_ action: DesktopAction) async throws {
        if checkCancelled() { throw SkydiveError.cancelled }

        switch action {
        case .move(let pt, let explicitSpeed):
            let target = desktopPoint(from: pt)
            try await movePointer(to: target, explicitSpeed: explicitSpeed)

        case .click(let button, let count, let maybePt):
            let target: CGPoint
            if let maybePt {
                target = desktopPoint(from: maybePt)
                try await movePointer(to: target, explicitSpeed: nil)
            } else {
                target = getCurrentLocation()
            }
            if settings.clickReviewMilliseconds > 0 {
                let approved = await runClickReview(
                    point: target,
                    durationMs: settings.clickReviewMilliseconds,
                    description: "\(button.rawValue.capitalized) click"
                )
                guard approved else { throw SkydiveError.cancelled }
            }
            try await performClick(at: target, button: button, count: count)

        case .drag(let from, let to, let waypoints, let button, let speed):
            let startPt = desktopPoint(from: from)
            let endPt = desktopPoint(from: to)
            let midPts = waypoints.map { desktopPoint(from: $0) }
            try await performSmoothDrag(
                points: [startPt] + midPts + [endPt],
                button: button,
                explicitSpeed: speed
            )

        case .scroll(let dy, let dx, let at):
            if let at {
                try await movePointer(to: desktopPoint(from: at), explicitSpeed: nil)
            }
            postScroll(deltaY: dy, deltaX: dx)

        case .press(let key):
            try await tapKey(named: key)

        case .holdKey(let key):
            try holdKey(named: key)

        case .holdMouse(let button):
            let loc = getCurrentLocation()
            postMouseButton(button: button, down: true, at: loc, clickCount: 1)

        case .hotkey(let keys):
            try await performHotkey(keys)

        case .symbolicHotKey(let sym):
            guard settings.symbolicHotKeysEnabled else {
                throw SkydiveError.invalidCommand("Symbolic hotkeys are disabled. Enable them in Skydive Settings for the local Mac.")
            }
            try await performSymbolicHotKey(sym)

        case .text(let string):
            try await typeText(string)

        case .typeInto(_, let nearPoint, let text, let submit):
            if let pt = nearPoint {
                let target = desktopPoint(from: pt)
                try await movePointer(to: target, explicitSpeed: nil)
                try await performClick(at: target, button: .left, count: .single)
                try await Task.sleep(for: .milliseconds(60))
            }
            try await typeText(text)
            if submit {
                try await tapKey(named: "return")
            }

        case .invokeMenu(let path):
            let result = Self.invokeMenuBarAction(path: path)
            if !result.ok {
                throw SkydiveError.invalidCommand(result.message)
            }

        case .sleep(let ms):
            try await Task.sleep(for: .milliseconds(ms))

        case .confirm(let ms, let pt, let desc):
            let target = desktopPoint(from: pt)
            try await movePointer(to: target, explicitSpeed: nil)
            let approved = await runClickReview(point: target, durationMs: ms, description: desc ?? "Confirm action")
            guard approved else { throw SkydiveError.cancelled }

        case .cancelConfirmation:
            let review = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                let r = activeReviewContinuation
                activeReviewContinuation = nil
                return r
            }
            onPendingClickReview?(nil)
            review?.resume(returning: false)

        case .release:
            releaseAllHeldInputs()

        case .draw(let drawing):
            var copy = drawing
            if copy.pictureSize == nil {
                copy.pictureSize = lock.withLock { pictureSize }
            }
            onDrawingCommand?(copy)

        case .ink(let stroke):
            onInkCommand?(stroke)

        case .clearAnnotations(let id):
            onClearAnnotations?(id)

        case .task, .vfs, .stop, .switchDisplay, .focusApp, .manageApp, .clickElement, .clickLabel, .openURL, .clipboard, .manageWindow, .inspectRegion, .listWindows, .selectWindow, .captureScope, .listMenus, .setValue, .setWindowFrame, .clickZoom:
            break
        }
    }

    private static func invokeMenuBarAction(path: [String]) -> (ok: Bool, message: String) {
        let cleaned = path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return (false, "Menu path is empty.") }
        guard AXIsProcessTrusted() else { return (false, "Accessibility permission is not granted.") }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return (false, "No frontmost application found.")
        }
        let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)
        var menuBarRef: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else {
            return (false, "Unable to read AXMenuBar.")
        }
        let menuBar = menuBarRef as! AXUIElement
        var childrenRef: AnyObject?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              var current = childrenRef as? [AXUIElement], !current.isEmpty else {
            return (false, "Menu bar has no items.")
        }
        var target: AXUIElement?
        for (idx, segment) in cleaned.enumerated() {
            let q = segment.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            var best: AXUIElement?
            var bestScore = 0
            for elem in current {
                var titleRef: AnyObject?
                let title = (AXUIElementCopyAttributeValue(elem, kAXTitleAttribute as CFString, &titleRef) == .success ? (titleRef as? String) : nil) ?? ""
                let c = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                let score = c == q ? 100 : (c.hasPrefix(q) ? 70 : (c.contains(q) ? 55 : 0))
                if score > bestScore { bestScore = score; best = elem }
            }
            guard let matched = best else { return (false, "Menu item \"\(segment)\" not found.") }
            target = matched
            if idx + 1 < cleaned.count {
                var subRef: AnyObject?
                if AXUIElementCopyAttributeValue(matched, kAXChildrenAttribute as CFString, &subRef) == .success,
                   let subs = subRef as? [AXUIElement] {
                    var nextList: [AXUIElement] = []
                    for sub in subs {
                        var roleRef: AnyObject?
                        let role = (AXUIElementCopyAttributeValue(sub, kAXRoleAttribute as CFString, &roleRef) == .success ? (roleRef as? String) : nil) ?? ""
                        if role == (kAXMenuRole as String) {
                            var itemsRef: AnyObject?
                            if AXUIElementCopyAttributeValue(sub, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                               let items = itemsRef as? [AXUIElement] {
                                nextList = items
                                break
                            }
                        }
                    }
                    current = nextList.isEmpty ? subs : nextList
                } else {
                    return (false, "Menu item \"\(segment)\" has no submenu.")
                }
            }
        }
        guard let item = target else { return (false, "No target menu item resolved.") }
        let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
        return err == .success ? (true, "Invoked menu.") : (false, "AXPress failed (\(err.rawValue)).")
    }

    public func releaseAllHeldInputs() {
        lock.lock()
        let keys = Array(heldKeyCodes)
        let buttons = Array(heldButtons)
        let loc = currentLocation
        heldKeyCodes.removeAll()
        heldModifiers = []
        heldButtons.removeAll()
        lock.unlock()

        for btn in buttons {
            postMouseButton(button: btn, down: false, at: loc, clickCount: 1)
        }
        for code in keys {
            postKeyEvent(keyCode: code, down: false, flags: [])
        }
    }

    // MARK: - Coordinate Mapping & Guard Rails

    /// Pure testable coordinate transform mapping a click inside an `inspect_region` zoomed crop
    /// directly back to exact Quartz desktop coordinates (supporting both pixel and `0..1000` modes).
    public static func mapZoomPointToDesktop(
        point: CGPoint,
        zoomImageSize: CGSize,
        zoomDesktopRect: CGRect,
        isNorm1000: Bool
    ) -> CGPoint {
        let nx: CGFloat
        let ny: CGFloat
        if isNorm1000 {
            nx = min(1.0, max(0.0, point.x / 1000.0))
            ny = min(1.0, max(0.0, point.y / 1000.0))
        } else {
            nx = zoomImageSize.width > 0 ? min(1.0, max(0.0, point.x / zoomImageSize.width)) : 0.5
            ny = zoomImageSize.height > 0 ? min(1.0, max(0.0, point.y / zoomImageSize.height)) : 0.5
        }
        return CGPoint(
            x: (zoomDesktopRect.minX + nx * zoomDesktopRect.width).rounded(),
            y: (zoomDesktopRect.minY + ny * zoomDesktopRect.height).rounded()
        )
    }

    public func desktopPoint(from picturePoint: CGPoint) -> CGPoint {
        lock.lock()
        let bounds = displayBounds
        let pic = pictureSize
        let keepBelowMenu = _settings.keepMouseBelowMenuBar
        let avoidDock = _settings.avoidDock
        lock.unlock()

        let nx = pic.width > 0 ? (picturePoint.x / pic.width) : 0.5
        let ny = pic.height > 0 ? (picturePoint.y / pic.height) : 0.5
        var x = bounds.minX + max(0, min(1, nx)) * bounds.width
        var y = bounds.minY + max(0, min(1, ny)) * bounds.height

        if keepBelowMenu {
            y = max(bounds.minY + 26, y)
        }
        if avoidDock {
            y = min(bounds.maxY - 10, y)
        }
        x = max(bounds.minX, min(bounds.maxX - 1, x))
        return CGPoint(x: x, y: y)
    }

    private func getCurrentLocation() -> CGPoint {
        lock.lock()
        defer { lock.unlock() }
        return currentLocation
    }

    private func checkCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelledFlag
    }

    // MARK: - Smooth Pointer Motion (Logarithmic calibration at 600pt)

    private func movePointer(to target: CGPoint, explicitSpeed: Double?, draggingButton: MouseButtonKind? = nil) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("macOS is blocking keyboard and mouse events. Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }

        let start = CGEvent(source: nil)?.location ?? getCurrentLocation()
        let dx = target.x - start.x
        let dy = target.y - start.y
        let distance = hypot(dx, dy)

        if distance < 1.5 {
            postMouseMove(to: target, draggingButton: draggingButton)
            return
        }

        let durationSeconds: Double
        if let explicitSpeed, explicitSpeed.isFinite, explicitSpeed >= 1.0 {
            durationSeconds = min(2.5, distance / explicitSpeed)
        } else {
            let presetRate = settings.cursorSpeed.pointsPerSecond
            if !presetRate.isFinite {
                durationSeconds = 0
            } else {
                // Logarithmic timing calibrated to presetRate at 600 desktop points (matching Skydive)
                let baseAt600 = 600.0 / presetRate
                let logFactor = log2(1.0 + distance / 150.0) / log2(1.0 + 600.0 / 150.0)
                durationSeconds = max(0.035, min(1.2, baseAt600 * logFactor))
            }
        }

        if durationSeconds <= 0.015 {
            postMouseMove(to: target, draggingButton: draggingButton)
            return
        }

        let steps = max(4, min(60, Int((durationSeconds * 60.0).rounded())))
        let stepNs = UInt64((durationSeconds / Double(steps)) * 1_000_000_000.0)

        for i in 1...steps {
            if checkCancelled() { throw SkydiveError.cancelled }
            let t = Double(i) / Double(steps)
            // Smooth ease-in-out cubic curve
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            let pt = CGPoint(x: start.x + dx * eased, y: start.y + dy * eased)
            postMouseMove(to: pt, draggingButton: draggingButton)
            try await Task.sleep(nanoseconds: stepNs)
        }
    }

    /// Continuous smooth polyline drag for drawing (Preview Markup, Freeform, Canvas) and drag-and-drop.
    /// Always emits dense `mouseDragged` events (~120Hz / <=6pt spacing) even in `.fast` mode so canvas apps
    /// never drop strokes or draw jagged teleport jumps, with zero stop-start pause at intermediate vertices.
    private func performSmoothDrag(
        points: [CGPoint],
        button: MouseButtonKind,
        explicitSpeed: Double?
    ) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("macOS is blocking keyboard and mouse events. Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        guard let first = points.first, let last = points.last else { return }

        try await movePointer(to: first, explicitSpeed: nil)
        postMouseButton(button: button, down: true, at: first, clickCount: 1)
        let dragHoldMs = settings.cursorSpeed == .fast ? 4 : 12
        try await Task.sleep(for: .milliseconds(dragHoldMs))

        let dragRate: Double = {
            if let explicitSpeed, explicitSpeed.isFinite, explicitSpeed >= 10.0 {
                return explicitSpeed
            }
            switch settings.cursorSpeed {
            case .fast: return 3600.0
            case .balanced: return 1450.0
            case .deliberate: return 650.0
            }
        }()

        for segIdx in 0..<(points.count - 1) {
            let p0 = points[segIdx]
            let p1 = points[segIdx + 1]
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let dist = hypot(dx, dy)
            if dist < 0.5 { continue }

            // Dense enough (~7pt per sample, capped per segment) for silky curves in drawing apps
            let samplesByDist = Int(ceil(dist / 7.0))
            let steps = max(2, min(40, samplesByDist))
            let segDuration = min(0.28, max(0.010, dist / dragRate))
            let stepNs = UInt64((segDuration / Double(steps)) * 1_000_000_000.0)

            for i in 1...steps {
                if checkCancelled() {
                    postMouseButton(button: button, down: false, at: p0, clickCount: 1)
                    throw SkydiveError.cancelled
                }
                let t = Double(i) / Double(steps)
                let pt = CGPoint(x: p0.x + dx * t, y: p0.y + dy * t)
                postMouseMove(to: pt, draggingButton: button)
                if stepNs >= 1_500_000 {
                    try await Task.sleep(nanoseconds: stepNs)
                }
            }
        }

        postMouseMove(to: last, draggingButton: button)
        try await Task.sleep(for: .milliseconds(dragHoldMs))
        postMouseButton(button: button, down: false, at: last, clickCount: 1)
    }

    private func postMouseMove(to point: CGPoint, draggingButton: MouseButtonKind?) {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch draggingButton {
        case .left:
            type = .leftMouseDragged; cgButton = .left
        case .right:
            type = .rightMouseDragged; cgButton = .right
        case .middle:
            type = .otherMouseDragged; cgButton = .center
        case nil:
            type = .mouseMoved; cgButton = .left
        }

        lock.lock()
        currentLocation = point
        let flags = heldModifiers
        lock.unlock()

        onCursorMove?(point)
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }

    private func performClick(at point: CGPoint, button: MouseButtonKind, count: ClickCountKind) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        onCursorClick?(point, button)
        let totalClicks = Int(count.numericCount)
        for clickIndex in 1...totalClicks {
            if checkCancelled() { throw SkydiveError.cancelled }
            postMouseButton(button: button, down: true, at: point, clickCount: Int64(clickIndex))
            try await Task.sleep(for: .milliseconds(max(18, settings.pressMilliseconds)))
            postMouseButton(button: button, down: false, at: point, clickCount: Int64(clickIndex))
            if clickIndex < totalClicks {
                try await Task.sleep(for: .milliseconds(55))
            }
        }
    }

    private func postMouseButton(button: MouseButtonKind, down: Bool, at point: CGPoint, clickCount: Int64) {
        let (type, cgButton): (CGEventType, CGMouseButton) = {
            switch (button, down) {
            case (.left, true): return (.leftMouseDown, .left)
            case (.left, false): return (.leftMouseUp, .left)
            case (.right, true): return (.rightMouseDown, .right)
            case (.right, false): return (.rightMouseUp, .right)
            case (.middle, true): return (.otherMouseDown, .center)
            case (.middle, false): return (.otherMouseUp, .center)
            }
        }()

        lock.lock()
        currentLocation = point
        if down { heldButtons.insert(button) } else { heldButtons.remove(button) }
        let flags = heldModifiers
        lock.unlock()

        if let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) {
            event.setIntegerValueField(.mouseEventClickState, value: clickCount)
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }

    private func postScroll(deltaY: Int32, deltaX: Int32) {
        if let event = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) {
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }

    // MARK: - Keyboard & Text Synthesis

    /// Posts a keystroke (with optional modifier chord) directly to a background process via `CGEvent.postToPid`
    /// without fronting the window or stealing keyboard focus from the user's active app.
    @discardableResult
    public func executeKeyToPID(keyName: String, modifiers: [String] = [], pid: pid_t) async throws -> Bool {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        guard pid > 0, let code = DesktopKeyMap.keyCode(for: keyName) else {
            return false
        }
        var flags: CGEventFlags = []
        for mod in modifiers {
            if let flag = DesktopKeyMap.modifierFlag(for: mod) {
                flags.insert(flag)
            }
        }
        guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: false) else {
            return false
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
        onSyntheticEventMarker?(true)
        down.postToPid(pid)
        onSyntheticEventMarker?(false)
        try await Task.sleep(for: .milliseconds(max(16, settings.pressMilliseconds)))
        onSyntheticEventMarker?(true)
        up.postToPid(pid)
        onSyntheticEventMarker?(false)
        return true
    }

    private func tapKey(named name: String) async throws {
        guard let code = DesktopKeyMap.keyCode(for: name) else {
            throw SkydiveError.invalidCommand("Unsupported key name: \(name)")
        }
        let flags = lock.withLock { heldModifiers }
        postKeyEvent(keyCode: code, down: true, flags: flags)
        try await Task.sleep(for: .milliseconds(max(16, settings.pressMilliseconds)))
        postKeyEvent(keyCode: code, down: false, flags: flags)
    }

    private func holdKey(named name: String) throws {
        if let modFlag = DesktopKeyMap.modifierFlag(for: name) {
            lock.lock()
            heldModifiers.insert(modFlag)
            lock.unlock()
        }
        guard let code = DesktopKeyMap.keyCode(for: name) else {
            throw SkydiveError.invalidCommand("Unsupported key name: \(name)")
        }
        lock.lock()
        heldKeyCodes.insert(code)
        let flags = heldModifiers
        lock.unlock()
        postKeyEvent(keyCode: code, down: true, flags: flags)
    }

    private func performHotkey(_ keys: [String]) async throws {
        var flags: CGEventFlags = []
        var primaryCode: CGKeyCode?
        for key in keys {
            if let mod = DesktopKeyMap.modifierFlag(for: key) {
                flags.insert(mod)
            } else if let code = DesktopKeyMap.keyCode(for: key) {
                primaryCode = code
            }
        }
        guard let code = primaryCode else {
            throw SkydiveError.invalidCommand("Unsupported hotkey: \(keys.joined(separator: "+"))")
        }
        postKeyEvent(keyCode: code, down: true, flags: flags)
        try await Task.sleep(for: .milliseconds(max(24, settings.pressMilliseconds)))
        postKeyEvent(keyCode: code, down: false, flags: flags)
    }

    private func performSymbolicHotKey(_ sym: SymbolicHotKey) async throws {
        switch sym {
        case .spotlight: try await performHotkey(["cmd", "space"])
        case .missionControl: try await performHotkey(["ctrl", "up"])
        case .applicationWindows: try await performHotkey(["ctrl", "down"])
        case .showDesktop: try await performHotkey(["f11"])
        case .screenshot: try await performHotkey(["cmd", "shift", "3"])
        case .screenshotToClipboard: try await performHotkey(["cmd", "ctrl", "shift", "3"])
        case .screenshotRegion: try await performHotkey(["cmd", "shift", "4"])
        case .screenshotRegionToClipboard: try await performHotkey(["cmd", "ctrl", "shift", "4"])
        case .focusMenuBar: try await performHotkey(["ctrl", "f2"])
        case .focusDock: try await performHotkey(["ctrl", "f3"])
        case .focusNextWindow: try await performHotkey(["cmd", "`"])
        case .focusFloatingWindow: try await performHotkey(["ctrl", "f6"])
        case .focusApplicationWindow: try await performHotkey(["ctrl", "f4"])
        case .toggleDockAutohide: try await performHotkey(["cmd", "opt", "d"])
        case .characterViewer: try await performHotkey(["ctrl", "cmd", "space"])
        case .toggleVoiceOver: try await performHotkey(["cmd", "f5"])
        }
    }

    private func typeText(_ text: String) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        let steps = periodGuard.plan(for: text)
        for step in steps {
            if checkCancelled() { throw SkydiveError.cancelled }
            switch step {
            case .key(let name):
                try await tapKey(named: name)
                if name == "return" || name == "enter" {
                    let textDelay = settings.textEventMilliseconds
                    if textDelay > 0 {
                        try await Task.sleep(for: .milliseconds(textDelay))
                    }
                }
            case .pause(let ms):
                if ms > 0 {
                    try await Task.sleep(for: .milliseconds(ms))
                }
            case .text(let chunk):
                // macOS `CGEvent.keyboardSetUnicodeString` silently drops or truncates buffers
                // exceeding 20 UTF-16 code units; emit Character-aligned chunks of ≤ 16 UTF-16 units.
                for subchunk in Self.splitUTF16SafeChunks(chunk, maxUTF16Units: 16) {
                    if checkCancelled() { throw SkydiveError.cancelled }
                    var utf16 = Array(subchunk.utf16)
                    guard !utf16.isEmpty else { continue }
                    if let down = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: true),
                       let up = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false) {
                        down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                        up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
                        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
                        onSyntheticEventMarker?(true)
                        down.post(tap: .cghidEventTap)
                        up.post(tap: .cghidEventTap)
                        onSyntheticEventMarker?(false)
                    }
                    let textDelay = settings.textEventMilliseconds
                    if textDelay > 0 {
                        try await Task.sleep(for: .milliseconds(textDelay))
                    }
                }
            }
        }
        periodGuard.noteEmitted()
    }

    /// Splits arbitrary Unicode/CJK/emoji strings on `Character` boundaries so each slice stays
    /// within macOS `CGEvent.keyboardSetUnicodeString`'s 20 UTF-16 code-unit HID limit.
    public static func splitUTF16SafeChunks(_ text: String, maxUTF16Units: Int = 16) -> [String] {
        let limit = max(2, maxUTF16Units)
        var chunks: [String] = []
        var current = ""
        var currentUnits = 0
        for ch in text {
            let units = ch.utf16.count
            if currentUnits > 0 && currentUnits + units > limit {
                chunks.append(current)
                current = String(ch)
                currentUnits = units
            } else {
                current.append(ch)
                currentUnits += units
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private func postKeyEvent(keyCode: CGKeyCode, down: Bool, flags: CGEventFlags) {
        if let event = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: down) {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }

    // MARK: - Click Pacing Pre-Click Review

    private func runClickReview(point: CGPoint, durationMs: Int, description: String) async -> Bool {
        let review = PendingClickReview(point: point, description: description, durationMs: durationMs)
        onPendingClickReview?(review)

        return await withCheckedContinuation { continuation in
            lock.lock()
            activeReviewContinuation = continuation
            lock.unlock()

            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(durationMs))
                guard let self else { return }
                let pending = self.lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    let p = self.activeReviewContinuation
                    self.activeReviewContinuation = nil
                    return p
                }
                if let pending {
                    self.onPendingClickReview?(nil)
                    pending.resume(returning: true)
                }
            }
        }
    }
}

public enum DesktopKeyMap {
    public static func modifierFlag(for name: String) -> CGEventFlags? {
        switch name.lowercased() {
        case "cmd", "command", "meta", "super", "⌘": return .maskCommand
        case "shift", "⇧": return .maskShift
        case "opt", "option", "alt", "⌥": return .maskAlternate
        case "ctrl", "control", "⌃": return .maskControl
        case "fn": return .maskSecondaryFn
        default: return nil
        }
    }

    public static func keyCode(for name: String) -> CGKeyCode? {
        switch name.lowercased() {
        case "a": return CGKeyCode(kVK_ANSI_A)
        case "b": return CGKeyCode(kVK_ANSI_B)
        case "c": return CGKeyCode(kVK_ANSI_C)
        case "d": return CGKeyCode(kVK_ANSI_D)
        case "e": return CGKeyCode(kVK_ANSI_E)
        case "f": return CGKeyCode(kVK_ANSI_F)
        case "g": return CGKeyCode(kVK_ANSI_G)
        case "h": return CGKeyCode(kVK_ANSI_H)
        case "i": return CGKeyCode(kVK_ANSI_I)
        case "j": return CGKeyCode(kVK_ANSI_J)
        case "k": return CGKeyCode(kVK_ANSI_K)
        case "l": return CGKeyCode(kVK_ANSI_L)
        case "m": return CGKeyCode(kVK_ANSI_M)
        case "n": return CGKeyCode(kVK_ANSI_N)
        case "o": return CGKeyCode(kVK_ANSI_O)
        case "p": return CGKeyCode(kVK_ANSI_P)
        case "q": return CGKeyCode(kVK_ANSI_Q)
        case "r": return CGKeyCode(kVK_ANSI_R)
        case "s": return CGKeyCode(kVK_ANSI_S)
        case "t": return CGKeyCode(kVK_ANSI_T)
        case "u": return CGKeyCode(kVK_ANSI_U)
        case "v": return CGKeyCode(kVK_ANSI_V)
        case "w": return CGKeyCode(kVK_ANSI_W)
        case "x": return CGKeyCode(kVK_ANSI_X)
        case "y": return CGKeyCode(kVK_ANSI_Y)
        case "z": return CGKeyCode(kVK_ANSI_Z)
        case "0": return CGKeyCode(kVK_ANSI_0)
        case "1": return CGKeyCode(kVK_ANSI_1)
        case "2": return CGKeyCode(kVK_ANSI_2)
        case "3": return CGKeyCode(kVK_ANSI_3)
        case "4": return CGKeyCode(kVK_ANSI_4)
        case "5": return CGKeyCode(kVK_ANSI_5)
        case "6": return CGKeyCode(kVK_ANSI_6)
        case "7": return CGKeyCode(kVK_ANSI_7)
        case "8": return CGKeyCode(kVK_ANSI_8)
        case "9": return CGKeyCode(kVK_ANSI_9)
        case "return", "enter": return CGKeyCode(kVK_Return)
        case "tab": return CGKeyCode(kVK_Tab)
        case "space", " ": return CGKeyCode(kVK_Space)
        case "backspace", "delete": return CGKeyCode(kVK_Delete)
        case "forwarddelete": return CGKeyCode(kVK_ForwardDelete)
        case "escape", "esc": return CGKeyCode(kVK_Escape)
        case "up", "uparrow": return CGKeyCode(kVK_UpArrow)
        case "down", "downarrow": return CGKeyCode(kVK_DownArrow)
        case "left", "leftarrow": return CGKeyCode(kVK_LeftArrow)
        case "right", "rightarrow": return CGKeyCode(kVK_RightArrow)
        case "home": return CGKeyCode(kVK_Home)
        case "end": return CGKeyCode(kVK_End)
        case "pageup": return CGKeyCode(kVK_PageUp)
        case "pagedown": return CGKeyCode(kVK_PageDown)
        case "f1": return CGKeyCode(kVK_F1)
        case "f2": return CGKeyCode(kVK_F2)
        case "f3": return CGKeyCode(kVK_F3)
        case "f4": return CGKeyCode(kVK_F4)
        case "f5": return CGKeyCode(kVK_F5)
        case "f6": return CGKeyCode(kVK_F6)
        case "f7": return CGKeyCode(kVK_F7)
        case "f8": return CGKeyCode(kVK_F8)
        case "f9": return CGKeyCode(kVK_F9)
        case "f10": return CGKeyCode(kVK_F10)
        case "f11": return CGKeyCode(kVK_F11)
        case "f12": return CGKeyCode(kVK_F12)
        case "-": return CGKeyCode(kVK_ANSI_Minus)
        case "=": return CGKeyCode(kVK_ANSI_Equal)
        case "[": return CGKeyCode(kVK_ANSI_LeftBracket)
        case "]": return CGKeyCode(kVK_ANSI_RightBracket)
        case ";": return CGKeyCode(kVK_ANSI_Semicolon)
        case "'": return CGKeyCode(kVK_ANSI_Quote)
        case ",": return CGKeyCode(kVK_ANSI_Comma)
        case ".": return CGKeyCode(kVK_ANSI_Period)
        case "/": return CGKeyCode(kVK_ANSI_Slash)
        case "\\": return CGKeyCode(kVK_ANSI_Backslash)
        case "`": return CGKeyCode(kVK_ANSI_Grave)
        case "cmd", "command": return CGKeyCode(kVK_Command)
        case "shift": return CGKeyCode(kVK_Shift)
        case "opt", "option", "alt": return CGKeyCode(kVK_Option)
        case "ctrl", "control": return CGKeyCode(kVK_Control)
        default: return nil
        }
    }
}
