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
    internal var _settings: DesktopInputSettings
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

    internal let lock = NSLock()
    internal let eventSource: CGEventSource?
    internal var heldKeyCodes: Set<CGKeyCode> = []
    internal var heldModifiers: CGEventFlags = []
    internal var heldButtons: Set<MouseButtonKind> = []
    internal var currentLocation: CGPoint
    internal var isCancelledFlag = false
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
