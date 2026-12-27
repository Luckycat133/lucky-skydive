import AppKit
import ApplicationServices
import Foundation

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
