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
