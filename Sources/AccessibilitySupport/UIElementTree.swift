import AppKit
import ApplicationServices
import Foundation

public struct UIElementRenderNode: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let role: String
    public let title: String
    public let value: String?
    public let frame: CGRect?
    public let isEnabled: Bool
    public let isFocused: Bool
    public let children: [UIElementRenderNode]

    public init(
        id: Int,
        role: String,
        title: String,
        value: String?,
        frame: CGRect?,
        isEnabled: Bool,
        isFocused: Bool,
        children: [UIElementRenderNode]
    ) {
        self.id = id
        self.role = role
        self.title = title
        self.value = value
        self.frame = frame
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.children = children
    }
}

/// Lightweight `@unchecked Sendable` wrapper for `AXUIElement` (`CFTypeRef`) so live snapshots
/// can retain element references for 0.0 px drift re-queries and direct `AXSetValue` writes.
public struct LiveAXElementHandle: @unchecked Sendable, Equatable {
    public let element: AXUIElement

    public init(element: AXUIElement) {
        self.element = element
    }

    public static func == (lhs: LiveAXElementHandle, rhs: LiveAXElementHandle) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

public struct AccessibilityTreePresentation: Equatable, @unchecked Sendable {
    public let text: String
    public let focus: FocusedAppSnapshot?
    public let nodeCount: Int
    /// Snapshot identifier binding element IDs to this capture.
    public let snapshotID: String
    /// Map of rendered Accessibility node `[id]` to its bounding rect (in picture pixels when
    /// `pictureMapping` is supplied, or desktop points otherwise) for direct `element_id` clicking.
    public let elementsByID: [Int: CGRect]
    /// Live `AXUIElement` handles per `[id]` for re-querying coordinates and direct AX actions.
    public let liveElementsByID: [Int: LiveAXElementHandle]
    /// Human-readable label/title per `[id]` (used for 0 ms exact `clickLabel` grounding).
    public let elementLabelsByID: [Int: String]
    /// Priority score per `[id]` (2 = labeled interactive button/input, 1 = interactive control, 0 = container)
    /// so Set-of-Marks badges always label key action buttons before unlabeled chrome.
    public let elementPrioritiesByID: [Int: Int]
    /// Bounding rects (in picture pixels when `pictureMapping` is set) of password / SecureTextField controls
    /// so `SetOfMarksAnnotator` can automatically mask them before frames leave the Mac.
    public let secureFieldRects: [CGRect]

    public init(
        text: String,
        focus: FocusedAppSnapshot?,
        nodeCount: Int,
        snapshotID: String = UUID().uuidString,
        elementsByID: [Int: CGRect] = [:],
        liveElementsByID: [Int: LiveAXElementHandle] = [:],
        elementLabelsByID: [Int: String] = [:],
        elementPrioritiesByID: [Int: Int] = [:],
        secureFieldRects: [CGRect] = []
    ) {
        self.text = text
        self.focus = focus
        self.nodeCount = nodeCount
        self.snapshotID = snapshotID
        self.elementsByID = elementsByID
        self.liveElementsByID = liveElementsByID
        self.elementLabelsByID = elementLabelsByID
        self.elementPrioritiesByID = elementPrioritiesByID
        self.secureFieldRects = secureFieldRects
    }

    /// Re-reads live `AXPosition` and `AXSize` from the element for 0.0 px drift.
    public static func liveDesktopFrame(of handle: LiveAXElementHandle) -> CGRect? {
        FocusTracker.axFrame(handle.element)
    }

    /// Reads the list of supported Accessibility action names (`AXPress`, `AXShowMenu`, `AXConfirm`, etc.).
    public static func supportedActions(of handle: LiveAXElementHandle) -> [String] {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(handle.element, &namesRef) == .success,
              let names = namesRef as? [String] else {
            return []
        }
        return names
    }

    /// Returns `true` when `handle` advertises `kAXPressAction` on a native interactive macOS control
    /// where background `AXPress` executes reliably without needing window focus or pointer movement.
    public static func isNativeBackgroundPressable(_ handle: LiveAXElementHandle) -> Bool {
        let actions = supportedActions(of: handle)
        guard actions.contains(kAXPressAction as String) else { return false }
        let role = FocusTracker.axString(handle.element, attribute: kAXRoleAttribute as CFString) ?? ""
        let reliableRoles: Set<String> = [
            "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem",
            "AXMenuBarItem", "AXPopUpButton", "AXDisclosureTriangle",
            "AXTab", "AXIncrementor"
        ]
        return reliableRoles.contains(role)
    }

    /// Performs an arbitrary Accessibility action (e.g., `kAXPressAction`, `kAXShowMenuAction`, `kAXConfirmAction`).
    @discardableResult
    public static func performAXAction(_ actionName: String, on handle: LiveAXElementHandle) -> Bool {
        AXUIElementPerformAction(handle.element, actionName as CFString) == .success
    }

    /// Performs `kAXPressAction` directly on the live `AXUIElement` (true background — no focus steal or cursor move).
    @discardableResult
    public static func performAXPress(on handle: LiveAXElementHandle) -> Bool {
        performAXAction(kAXPressAction as String, on: handle)
    }

    /// Performs `kAXShowMenuAction` directly on the live `AXUIElement` (background right-click / context menu).
    @discardableResult
    public static func performAXShowMenu(on handle: LiveAXElementHandle) -> Bool {
        performAXAction(kAXShowMenuAction as String, on: handle)
    }

    /// Writes `value` directly to `kAXValueAttribute` on the live `AXUIElement` (true background — no focus steal).
    @discardableResult
    public static func setAXValue(_ value: String, on handle: LiveAXElementHandle) -> Bool {
        AXUIElementSetAttributeValue(handle.element, kAXValueAttribute as CFString, value as CFTypeRef) == .success
    }
}

/// Projects macOS Accessibility frames (in global desktop points) into the active screenshot's
/// picture pixel space (`0..pictureSize.width`, `0..pictureSize.height`) so models can click
/// AX `center=(x,y)` coordinates directly without desktop-vs-picture scaling drift.
public struct AXPictureMapping: Equatable, Hashable, Sendable {
    public let displayBounds: CGRect
    public let pictureSize: CGSize

    public init(displayBounds: CGRect, pictureSize: CGSize) {
        self.displayBounds = displayBounds
        self.pictureSize = pictureSize
    }

    public func mapDesktopRect(_ rect: CGRect) -> CGRect {
        guard displayBounds.width > 0, displayBounds.height > 0,
              pictureSize.width > 0, pictureSize.height > 0 else {
            return rect
        }
        let scaleX = pictureSize.width / displayBounds.width
        let scaleY = pictureSize.height / displayBounds.height
        return CGRect(
            x: (rect.minX - displayBounds.minX) * scaleX,
            y: (rect.minY - displayBounds.minY) * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(Int(displayBounds.minX.rounded()))
        hasher.combine(Int(displayBounds.minY.rounded()))
        hasher.combine(Int(displayBounds.width.rounded()))
        hasher.combine(Int(displayBounds.height.rounded()))
        hasher.combine(Int(pictureSize.width.rounded()))
        hasher.combine(Int(pictureSize.height.rounded()))
    }
}

// MARK: - AXTreeCache

/// Composite key identifying the frontmost application and focused window for an AX tree snapshot.
public struct AXTreeCacheKey: Hashable, Sendable {
    public let pid: pid_t
    public let windowTitle: String

    public init(pid: pid_t, windowTitle: String?) {
        self.pid = pid
        self.windowTitle = windowTitle ?? ""
    }

    public init(focus: FocusedAppSnapshot) {
        self.pid = focus.pid
        self.windowTitle = focus.windowTitle ?? ""
    }
}

/// Pure, testable snapshot entry combining a cache key, captured AX presentation, and monotonic timestamp.
public struct AXTreeCacheEntry: Sendable {
    public let key: AXTreeCacheKey
    public let presentation: AccessibilityTreePresentation
    public let capturedAt: TimeInterval

    public init(key: AXTreeCacheKey, presentation: AccessibilityTreePresentation, capturedAt: TimeInterval) {
        self.key = key
        self.presentation = presentation
        self.capturedAt = capturedAt
    }

    /// Returns `true` when this entry matches `targetKey` and is still within `ttlSeconds` at `now`.
    public func isValid(for targetKey: AXTreeCacheKey, at now: TimeInterval, ttlSeconds: TimeInterval) -> Bool {
        guard key == targetKey, ttlSeconds > 0 else { return false }
        let age = now - capturedAt
        return age >= 0 && age <= ttlSeconds
    }
}

public struct AXTreeCacheStats: Equatable, Sendable {
    public let hits: Int
    public let misses: Int

    public init(hits: Int = 0, misses: Int = 0) {
        self.hits = hits
        self.misses = misses
    }
}

/// Thread-safe TTL cache for macOS Accessibility tree snapshots, avoiding redundant expensive
/// AX traversals within ~180–250 ms while auto-invalidating whenever the focused app or window changes.
public final class AXTreeCache: @unchecked Sendable {
    public let ttlSeconds: TimeInterval

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private var entry: AXTreeCacheEntry?
    private var hitCount: Int = 0
    private var missCount: Int = 0

    public init(
        ttlSeconds: TimeInterval = 0.22,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.ttlSeconds = max(0, ttlSeconds)
        self.clock = clock
    }

    public var hits: Int {
        lock.withLock { hitCount }
    }

    public var misses: Int {
        lock.withLock { missCount }
    }

    public var stats: AXTreeCacheStats {
        lock.withLock { AXTreeCacheStats(hits: hitCount, misses: missCount) }
    }

    public var currentEntry: AXTreeCacheEntry? {
        lock.withLock { entry }
    }

    /// Returns a fresh cached presentation for `key`, or `nil` on miss. Automatically invalidates
    /// any expired or focus-mismatched entry and updates hit/miss counters.
    public func lookup(for key: AXTreeCacheKey) -> AccessibilityTreePresentation? {
        let now = clock()
        return lock.withLock {
            if let current = entry, current.isValid(for: key, at: now, ttlSeconds: ttlSeconds) {
                hitCount += 1
                return current.presentation
            }
            if entry != nil {
                entry = nil
            }
            missCount += 1
            return nil
        }
    }

    /// Stores a newly captured presentation under `key`.
    public func store(_ presentation: AccessibilityTreePresentation, for key: AXTreeCacheKey) {
        let now = clock()
        lock.withLock {
            entry = AXTreeCacheEntry(key: key, presentation: presentation, capturedAt: now)
        }
    }

    /// Clears the cached snapshot immediately. Pass `resetStats: true` to also zero hit/miss counters.
    public func invalidate(resetStats: Bool = false) {
        lock.withLock {
            entry = nil
            if resetStats {
                hitCount = 0
                missCount = 0
            }
        }
    }
}

// MARK: - SkydiveWindowPin & WindowPinResolver

/// Represents a pinned target window (`CGWindowID` + app/title/bounds metadata) for focused capture
/// and live bounds tracking while excluding Skydive's own HUD.
public struct SkydiveWindowPin: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: CGWindowID { windowID }

    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let ownerName: String
    public let ownerBundleIdentifier: String?
    public let windowTitle: String
    public let bounds: CGRect
    public let pinnedAt: Date

    public init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        ownerBundleIdentifier: String? = nil,
        windowTitle: String,
        bounds: CGRect,
        pinnedAt: Date = Date()
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.ownerBundleIdentifier = ownerBundleIdentifier
        self.windowTitle = windowTitle
        self.bounds = bounds
        self.pinnedAt = pinnedAt
    }

    /// Returns an updated pin carrying refreshed live screen bounds (and optional updated title).
    public func updating(bounds newBounds: CGRect, windowTitle newTitle: String? = nil) -> SkydiveWindowPin {
        SkydiveWindowPin(
            windowID: windowID,
            ownerPID: ownerPID,
            ownerName: ownerName,
            ownerBundleIdentifier: ownerBundleIdentifier,
            windowTitle: newTitle ?? windowTitle,
            bounds: newBounds,
            pinnedAt: pinnedAt
        )
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(windowID)
        hasher.combine(ownerPID)
        hasher.combine(ownerName)
        hasher.combine(ownerBundleIdentifier)
        hasher.combine(windowTitle)
        hasher.combine(bounds.origin.x)
        hasher.combine(bounds.origin.y)
        hasher.combine(bounds.size.width)
        hasher.combine(bounds.size.height)
        hasher.combine(pinnedAt)
    }
}

/// Resolves live window bounds and discovers pinnable on-screen windows via `CGWindowListCopyWindowInfo`
/// (which requires no extra Accessibility or Screen Recording permissions for bounds queries).
public enum WindowPinResolver {
    /// Resolves the current on-screen bounds (CoreGraphics global coordinates, top-left origin)
    /// for a pinned window, or `nil` if the window has closed or is no longer on-screen.
    public static func resolveLiveBounds(for pin: SkydiveWindowPin) -> CGRect? {
        resolveLiveBounds(windowID: pin.windowID)
    }

    /// Resolves the current on-screen bounds for `windowID`, or `nil` if closed/off-screen.
    public static func resolveLiveBounds(windowID: CGWindowID) -> CGRect? {
        guard windowID != kCGNullWindowID else { return nil }
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionIncludingWindow],
            windowID
        ) as? [[String: Any]] else {
            return nil
        }
        return parseBounds(from: infoList, matchingWindowID: windowID)
    }

    /// Pure, testable parser extracting bounds for `windowID` from a `CGWindowListCopyWindowInfo` list.
    public static func parseBounds(
        from windowInfoList: [[String: Any]],
        matchingWindowID windowID: CGWindowID
    ) -> CGRect? {
        for entry in windowInfoList {
            guard let num = entry[kCGWindowNumber as String] as? NSNumber,
                  CGWindowID(num.uint32Value) == windowID else {
                continue
            }
            if let onScreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !onScreen {
                return nil
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                return nil
            }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width > 1, rect.height > 1 else {
                return nil
            }
            return rect
        }
        return nil
    }

    /// Lists normal-layer on-screen windows eligible for pinning, excluding Skydive's own HUD by default.
    public static func listPinnableWindows(
        excludingOwnProcess: Bool = true,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [SkydiveWindowPin] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        let parsed = parsePinnableWindows(from: infoList, excludingOwnProcess: excludingOwnProcess, ownPID: ownPID)
        // Exclude background/accessory overlay windows (e.g., transparent CUA/HUD overlays at layer 0)
        // so single-window capture always targets real user application windows.
        return parsed.filter { pin in
            guard let app = NSRunningApplication(processIdentifier: pin.ownerPID) else { return false }
            return app.activationPolicy == .regular
        }
    }

    /// Pure, testable parser converting raw `CGWindowListCopyWindowInfo` dictionaries into `[SkydiveWindowPin]`.
    public static func parsePinnableWindows(
        from windowInfoList: [[String: Any]],
        excludingOwnProcess: Bool = true,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        now: Date = Date()
    ) -> [SkydiveWindowPin] {
        var results: [SkydiveWindowPin] = []
        var bundleIDCache: [pid_t: String?] = [:]
        for entry in windowInfoList {
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0 else {
                continue
            }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.int32Value)
            if excludingOwnProcess && pid == ownPID {
                continue
            }
            guard let idNum = entry[kCGWindowNumber as String] as? NSNumber else { continue }
            let windowID = CGWindowID(idNum.uint32Value)
            guard windowID != kCGNullWindowID else { continue }
            if let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                continue
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else { continue }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width >= 60, rect.height >= 40 else {
                continue
            }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? "Unknown"
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            let bundleID: String?
            if let cached = bundleIDCache[pid] {
                bundleID = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                bundleIDCache[pid] = resolved
                bundleID = resolved
            }
            results.append(SkydiveWindowPin(
                windowID: windowID,
                ownerPID: pid,
                ownerName: ownerName,
                ownerBundleIdentifier: bundleID,
                windowTitle: title,
                bounds: rect,
                pinnedAt: now
            ))
        }
        return results
    }

    /// Pins the frontmost eligible window (excluding Skydive's own HUD by default).
    public static func pinFrontmostWindow(
        excludingOwnProcess: Bool = true,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> SkydiveWindowPin? {
        let windows = listPinnableWindows(excludingOwnProcess: excludingOwnProcess, ownPID: ownPID)
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           (!excludingOwnProcess || frontPID != ownPID),
           let frontWin = windows.first(where: { $0.ownerPID == frontPID }) {
            return frontWin
        }
        return windows.first
    }
}

/// Captures, prunes, flattens, and formats the macOS Accessibility tree for model context.
/// Mirrors Skydive's `ComputerUseCore.UIElementTreeTransformation` pipeline.
public final class UIElementTreeInspector {
    public struct Limits: Sendable {
        public var maxDepth: Int
        public var maxNodes: Int
        public var maxCharacters: Int

        public init(maxDepth: Int = 14, maxNodes: Int = 240, maxCharacters: Int = 6800) {
            self.maxDepth = maxDepth
            self.maxNodes = maxNodes
            self.maxCharacters = maxCharacters
        }
    }

    private let limits: Limits
    public let cache: AXTreeCache

    public init(limits: Limits = Limits(), cache: AXTreeCache = AXTreeCache()) {
        self.limits = limits
        self.cache = cache
    }

    /// Invalidates any cached Accessibility tree snapshot immediately.
    public func invalidateCache() {
        cache.invalidate()
    }

    /// Sets exact desktop origin and size on the target app's matching window via macOS Accessibility.
    public static func setWindowFrame(
        pid: pid_t,
        windowTitle: String? = nil,
        frame: CGRect
    ) -> (ok: Bool, message: String) {
        guard AXIsProcessTrusted() else {
            return (false, "Accessibility permission is required to resize or move windows.")
        }
        let axApp = AXUIElementCreateApplication(pid)
        guard let axWindow = resolveAXWindow(for: axApp, preferredTitle: windowTitle) else {
            return (false, "Could not locate an accessible window for pid \(pid).")
        }
        var origin = frame.origin
        var size = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &origin),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return (false, "Invalid window frame geometry.")
        }
        let posErr = AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        let sizeErr = AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeVal)
        if posErr == .success || sizeErr == .success {
            return (true, "OK: set window frame to (\(Int(frame.minX)), \(Int(frame.minY)), \(Int(frame.width))×\(Int(frame.height))).")
        }
        return (false, "Window refused Accessibility frame update (pos=\(posErr.rawValue), size=\(sizeErr.rawValue)).")
    }

    private static func resolveAXWindow(for axApp: AXUIElement, preferredTitle: String?) -> AXUIElement? {
        if let preferredTitle, !preferredTitle.isEmpty {
            var windowsRef: AnyObject?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
               let windows = windowsRef as? [AXUIElement] {
                if let exact = windows.first(where: {
                    FocusTracker.axString($0, attribute: kAXTitleAttribute as CFString) == preferredTitle
                }) {
                    return exact
                }
            }
        }
        return FocusTracker.axElement(axApp, attribute: kAXFocusedWindowAttribute as CFString)
            ?? FocusTracker.axElement(axApp, attribute: kAXMainWindowAttribute as CFString)
    }

    /// Captures a snapshot-bound Accessibility presentation strictly scoped to ONE target window
    /// (default CUA window-first observation), populating `liveElementsByID` for 0.0 px live clicks.
    public func captureWindowPresentation(
        forPin pin: SkydiveWindowPin,
        pictureMapping: AXPictureMapping
    ) -> AccessibilityTreePresentation {
        guard AXIsProcessTrusted() else {
            return AccessibilityTreePresentation(
                text: "App: \(pin.ownerName) (Accessibility permission required)",
                focus: FocusTracker.captureCurrentFocus(),
                nodeCount: 0
            )
        }
        let axApp = AXUIElementCreateApplication(pin.ownerPID)
        Self.enableManualAccessibilityIfSupported(axApp)
        let rootElement = Self.resolveAXWindow(for: axApp, preferredTitle: pin.windowTitle) ?? axApp
        let focusedElement = FocusTracker.axElement(axApp, attribute: kAXFocusedUIElementAttribute as CFString)

        var nextID = 1
        var liveHandles: [Int: LiveAXElementHandle] = [:]
        let rawTree = buildNode(
            element: rootElement,
            focused: focusedElement,
            depth: 0,
            nextID: &nextID,
            liveHandles: &liveHandles
        )
        let pruned = rawTree.flatMap { pruneAndFlatten($0) }

        var lines: [String] = []
        let bid = pin.ownerBundleIdentifier ?? "unknown"
        lines.append("Target Window: \(pin.ownerName) (\(bid)) wid=\(pin.windowID)")
        if !pin.windowTitle.isEmpty {
            lines.append("Title: \(pin.windowTitle)")
        }
        lines.append("WindowBounds(desktop): \(Int(pin.bounds.minX)),\(Int(pin.bounds.minY)) \(Int(pin.bounds.width))x\(Int(pin.bounds.height))")

        var elementsByID: [Int: CGRect] = [:]
        var elementLabelsByID: [Int: String] = [:]
        var elementPrioritiesByID: [Int: Int] = [:]
        var secureFieldRects: [CGRect] = []
        if let root = pruned {
            lines.append("Elements:")
            renderLines(
                node: root,
                indent: 0,
                pictureMapping: pictureMapping,
                into: &lines,
                elementsByID: &elementsByID,
                labelsByID: &elementLabelsByID,
                prioritiesByID: &elementPrioritiesByID,
                secureFieldRects: &secureFieldRects
            )
        }

        var full = lines.joined(separator: "\n")
        if full.count > limits.maxCharacters {
            full = String(full.prefix(limits.maxCharacters)) + "\n... [truncated]"
        }
        let currentFocus = FocusTracker.captureCurrentFocus()
        return AccessibilityTreePresentation(
            text: full,
            focus: currentFocus,
            nodeCount: nextID - 1,
            elementsByID: elementsByID,
            liveElementsByID: liveHandles,
            elementLabelsByID: elementLabelsByID,
            elementPrioritiesByID: elementPrioritiesByID,
            secureFieldRects: secureFieldRects
        )
    }

    public func captureFrontmostPresentation(
        forceRefresh: Bool = false,
        pictureMapping: AXPictureMapping? = nil
    ) -> AccessibilityTreePresentation {
        let focus = FocusTracker.captureCurrentFocus()
        guard let focus, AXIsProcessTrusted() else {
            cache.invalidate()
            return AccessibilityTreePresentation(
                text: focus.map { "Frontmost App: \($0.applicationName)" } ?? "Accessibility unavailable.",
                focus: focus,
                nodeCount: 0
            )
        }

        let cacheKey = AXTreeCacheKey(focus: focus)
        if !forceRefresh, pictureMapping == nil, let cached = cache.lookup(for: cacheKey) {
            return cached
        }

        let axApp = AXUIElementCreateApplication(focus.pid)
        Self.enableManualAccessibilityIfSupported(axApp)
        let rootElement = FocusTracker.axElement(axApp, attribute: kAXFocusedWindowAttribute as CFString) ?? axApp
        let focusedElement = FocusTracker.axElement(axApp, attribute: kAXFocusedUIElementAttribute as CFString)

        var nextID = 1
        var liveHandles: [Int: LiveAXElementHandle] = [:]
        let rawTree = buildNode(element: rootElement, focused: focusedElement, depth: 0, nextID: &nextID, liveHandles: &liveHandles)
        let pruned = rawTree.flatMap { pruneAndFlatten($0) }

        var lines: [String] = []
        lines.append("App: \(focus.applicationName) (\(focus.bundleIdentifier ?? "unknown"))")
        if let title = focus.windowTitle, !title.isEmpty {
            lines.append("Window: \(title)")
        }
        if let rawFrame = focus.windowFrame {
            let frame = pictureMapping?.mapDesktopRect(rawFrame) ?? rawFrame
            lines.append("WindowFrame: \(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.maxX)),\(Int(frame.maxY))")
        }
        if let selected = focus.selectedText, !selected.isEmpty {
            lines.append("SelectedText: \"\(selected.replacingOccurrences(of: "\n", with: " "))\"")
        }
        if focus.isSecureInputEnabled {
            lines.append("SecureInput: ACTIVE (password/sensitive field focused)")
        }

        var elementsByID: [Int: CGRect] = [:]
        var elementLabelsByID: [Int: String] = [:]
        var elementPrioritiesByID: [Int: Int] = [:]
        var secureFieldRects: [CGRect] = []
        if let root = pruned {
            lines.append("Elements:")
            renderLines(
                node: root,
                indent: 0,
                pictureMapping: pictureMapping,
                into: &lines,
                elementsByID: &elementsByID,
                labelsByID: &elementLabelsByID,
                prioritiesByID: &elementPrioritiesByID,
                secureFieldRects: &secureFieldRects
            )
        }

        // Also inspect up to 2 other visible side-by-side GUI app windows on the active display
        // (e.g. Codex on the left while Antigravity is frontmost on the right) so interactive buttons
        // in visible companion windows ALSO receive exact `[N]` Set-of-Marks badges & pixel centers.
        if let mapping = pictureMapping, nextID < limits.maxNodes - 24 {
            let visiblePeers = WindowPinResolver.listPinnableWindows(excludingOwnProcess: true)
                .filter { win in
                    win.ownerPID != focus.pid
                        && win.bounds.width >= 240
                        && win.bounds.height >= 180
                        && win.bounds.intersects(mapping.displayBounds)
                }
            var seenPIDs: Set<pid_t> = [focus.pid]
            var peerCount = 0
            for peer in visiblePeers {
                guard peerCount < 2, nextID < limits.maxNodes - 16 else { break }
                guard !seenPIDs.contains(peer.ownerPID) else { continue }
                seenPIDs.insert(peer.ownerPID)
                let peerApp = AXUIElementCreateApplication(peer.ownerPID)
                Self.enableManualAccessibilityIfSupported(peerApp)
                let peerWin = FocusTracker.axElement(peerApp, attribute: kAXFocusedWindowAttribute as CFString)
                    ?? FocusTracker.axElement(peerApp, attribute: kAXMainWindowAttribute as CFString)
                    ?? peerApp
                let peerNodeLimit = min(limits.maxNodes, nextID + 55)
                var peerNextID = nextID
                let peerTree = buildNode(element: peerWin, focused: nil, depth: 0, nextID: &peerNextID, nodeCap: peerNodeLimit, liveHandles: &liveHandles)
                if let peerPruned = peerTree.flatMap({ pruneAndFlatten($0) }) {
                    nextID = peerNextID
                    let mappedWinRect = mapping.mapDesktopRect(peer.bounds)
                    let bidSuffix = peer.ownerBundleIdentifier.map { " (\($0))" } ?? ""
                    lines.append("Visible Background Window: \(peer.ownerName)\(bidSuffix) frame=\(Int(mappedWinRect.minX)),\(Int(mappedWinRect.minY)),\(Int(mappedWinRect.maxX)),\(Int(mappedWinRect.maxY))")
                    renderLines(
                        node: peerPruned,
                        indent: 1,
                        pictureMapping: pictureMapping,
                        into: &lines,
                        elementsByID: &elementsByID,
                        labelsByID: &elementLabelsByID,
                        prioritiesByID: &elementPrioritiesByID,
                        secureFieldRects: &secureFieldRects
                    )
                    peerCount += 1
                }
            }
        }

        var full = lines.joined(separator: "\n")
        if full.count > limits.maxCharacters {
            full = String(full.prefix(limits.maxCharacters)) + "\n... [truncated]"
        }
        let presentation = AccessibilityTreePresentation(
            text: full,
            focus: focus,
            nodeCount: nextID - 1,
            elementsByID: elementsByID,
            liveElementsByID: liveHandles,
            elementLabelsByID: elementLabelsByID,
            elementPrioritiesByID: elementPrioritiesByID,
            secureFieldRects: secureFieldRects
        )
        if pictureMapping == nil {
            cache.store(presentation, for: cacheKey)
        }
        return presentation
    }

    /// Non-actionable macOS chrome roles that bloat Accessibility trees without aiding clicking.
    private static let ignoredChromeRoles: Set<String> = [
        "AXScrollBar", "AXValueIndicator", "AXIncrementor", "AXSplitter", "AXGrowArea", "AXMatte"
    ]

    /// Enables macOS Accessibility tree generation in Electron / Chromium apps (Codex, Antigravity,
    /// Chrome, VS Code, Slack, Notion, etc.), which otherwise hide their internal DOM controls.
    private static func enableManualAccessibilityIfSupported(_ axApp: AXUIElement) {
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private func buildNode(
        element: AXUIElement,
        focused: AXUIElement?,
        depth: Int,
        nextID: inout Int,
        nodeCap: Int? = nil,
        liveHandles: inout [Int: LiveAXElementHandle]
    ) -> UIElementRenderNode? {
        let cap = nodeCap ?? limits.maxNodes
        guard depth <= limits.maxDepth, nextID <= cap else { return nil }

        let role = FocusTracker.axString(element, attribute: kAXRoleAttribute as CFString) ?? "AXUnknown"
        if Self.ignoredChromeRoles.contains(role) {
            return nil
        }
        let subrole = FocusTracker.axString(element, attribute: kAXSubroleAttribute as CFString)
        let title = FocusTracker.axString(element, attribute: kAXTitleAttribute as CFString)
            ?? FocusTracker.axString(element, attribute: kAXDescriptionAttribute as CFString)
            ?? FocusTracker.axString(element, attribute: kAXHelpAttribute as CFString)
            ?? ""
        let rawValue = FocusTracker.axString(element, attribute: kAXValueAttribute as CFString)
        let value = rawValue.map { String($0.prefix(120)) }
        let frame = FocusTracker.axFrame(element)
        let enabled = FocusTracker.axBool(element, attribute: kAXEnabledAttribute as CFString) ?? true
        let isFocused = focused.map { CFEqual(element, $0) } ?? false

        let myID = nextID
        nextID += 1
        liveHandles[myID] = LiveAXElementHandle(element: element)

        var children: [UIElementRenderNode] = []
        if depth < limits.maxDepth, nextID <= cap {
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let axChildren = childrenRef as? [AXUIElement] {
                for child in axChildren.prefix(40) {
                    if nextID > cap { break }
                    if CFEqual(child, element) { continue }
                    if let childNode = buildNode(element: child, focused: focused, depth: depth + 1, nextID: &nextID, nodeCap: cap, liveHandles: &liveHandles) {
                        children.append(childNode)
                    }
                }
            }
        }

        let displayRole = subrole.map { "\(role):\($0)" } ?? role
        return UIElementRenderNode(
            id: myID,
            role: displayRole,
            title: title,
            value: value,
            frame: frame,
            isEnabled: enabled,
            isFocused: isFocused,
            children: children
        )
    }

    private func pruneAndFlatten(_ node: UIElementRenderNode) -> UIElementRenderNode? {
        let transformedChildren = node.children.compactMap { pruneAndFlatten($0) }
        let isDescriptive = !node.title.isEmpty || (node.value != nil && !(node.value ?? "").isEmpty) || node.isFocused
        let isInteractive = node.role.contains("Button") || node.role.contains("TextField") ||
            node.role.contains("TextArea") || node.role.contains("CheckBox") ||
            node.role.contains("MenuItem") || node.role.contains("Link") ||
            node.role.contains("Tab") || node.role.contains("PopUp") || node.role.contains("Slider")

        // Prune empty non-descriptive subtrees
        if !isDescriptive && !isInteractive && transformedChildren.isEmpty {
            return nil
        }

        // Flatten single-child redundant container groups
        if !isDescriptive && !isInteractive && transformedChildren.count == 1,
           (node.role.hasPrefix("AXGroup") || node.role.hasPrefix("AXSplitGroup") || node.role.hasPrefix("AXScrollArea")) {
            return transformedChildren[0]
        }

        return UIElementRenderNode(
            id: node.id,
            role: node.role,
            title: node.title,
            value: node.value,
            frame: node.frame,
            isEnabled: node.isEnabled,
            isFocused: node.isFocused,
            children: transformedChildren
        )
    }

    private func renderLines(
        node: UIElementRenderNode,
        indent: Int,
        pictureMapping: AXPictureMapping?,
        into lines: inout [String],
        elementsByID: inout [Int: CGRect],
        labelsByID: inout [Int: String],
        prioritiesByID: inout [Int: Int],
        secureFieldRects: inout [CGRect]
    ) {
        let pad = String(repeating: "  ", count: min(indent, 6))
        var parts: [String] = ["[\(node.id)] \(node.role.replacingOccurrences(of: "AX", with: ""))"]
        if !node.title.isEmpty {
            parts.append("\"\(node.title.replacingOccurrences(of: "\n", with: " "))\"")
        }
        if let val = node.value, !val.isEmpty, val != node.title, !node.role.contains("SecureTextField") {
            parts.append("val=\"\(val.replacingOccurrences(of: "\n", with: " "))\"")
        }
        if let rawFrame = node.frame, rawFrame.width > 1, rawFrame.height > 1 {
            let f = pictureMapping?.mapDesktopRect(rawFrame) ?? rawFrame
            elementsByID[node.id] = f
            let bestLabel = !node.title.isEmpty
                ? node.title
                : ((node.value != nil && !node.role.contains("SecureTextField")) ? (node.value ?? "") : "")
            if !bestLabel.isEmpty {
                labelsByID[node.id] = bestLabel.replacingOccurrences(of: "\n", with: " ")
            }
            if node.role.contains("SecureTextField") {
                secureFieldRects.append(f)
            }
            let isActionRole = node.role.contains("Button") || node.role.contains("TextField") ||
                node.role.contains("TextArea") || node.role.contains("CheckBox") ||
                node.role.contains("MenuItem") || node.role.contains("Link") ||
                node.role.contains("Tab") || node.role.contains("PopUp") || node.role.contains("Radio")
            if isActionRole && (!node.title.isEmpty || node.isFocused) {
                prioritiesByID[node.id] = 2
            } else if isActionRole {
                prioritiesByID[node.id] = 1
            } else {
                prioritiesByID[node.id] = 0
            }
            // Omit redundant geometry on passive layout containers to cut AX prompt tokens by ~35-45%
            // while preserving exact center=(x,y) size=WxH for all interactive controls & labeled leaves.
            let isPassiveContainer = !isActionRole && !node.isFocused && !node.children.isEmpty &&
                (node.role.hasPrefix("AXGroup") || node.role.hasPrefix("AXSplitGroup") ||
                 node.role.hasPrefix("AXScrollArea") || node.role.hasPrefix("AXList") ||
                 node.role.hasPrefix("AXOutline") || node.role.hasPrefix("AXTable") ||
                 node.role.hasPrefix("AXToolbar") || node.role.hasPrefix("AXWindow"))
            if !isPassiveContainer {
                parts.append("center=(\(Int(f.midX.rounded())),\(Int(f.midY.rounded()))) size=\(Int(f.width.rounded()))x\(Int(f.height.rounded()))")
            }
        }
        if node.isFocused { parts.append("[FOCUSED]") }
        if !node.isEnabled { parts.append("[disabled]") }

        lines.append(pad + parts.joined(separator: " "))
        for child in node.children {
            renderLines(
                node: child,
                indent: indent + 1,
                pictureMapping: pictureMapping,
                into: &lines,
                elementsByID: &elementsByID,
                labelsByID: &labelsByID,
                prioritiesByID: &prioritiesByID,
                secureFieldRects: &secureFieldRects
            )
        }
    }
}
