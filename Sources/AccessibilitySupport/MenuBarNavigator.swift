import AppKit
import ApplicationServices
import Foundation

/// Native macOS menu bar navigator using Accessibility (`AXMenuBar`) with verbatim title matching.
public enum MenuBarNavigator {
    /// Scores how well `candidate` matches `query` (higher is better; 0 means no match).
    public static func matchMenuTitle(_ query: String, candidate: String) -> Int {
        let q = normalizeTitle(query)
        let c = normalizeTitle(candidate)
        guard !q.isEmpty, !c.isEmpty else { return 0 }

        if c == q { return 100 }

        let qLower = q.lowercased()
        let cLower = c.lowercased()
        if cLower == qLower { return 90 }

        let qFold = foldDiacritics(qLower)
        let cFold = foldDiacritics(cLower)
        if cFold == qFold { return 80 }

        if cFold.hasPrefix(qFold) { return 70 }
        if cFold.contains(qFold) { return 55 }

        return 0
    }

    /// Returns a compact verbatim listing of top-level menus and enabled items for `pid` (or frontmost app).
    public static func listMenus(forPID pid: pid_t? = nil, maxCharacters: Int = 1800) -> String {
        guard AXIsProcessTrusted() else {
            return "Accessibility permission is not granted."
        }
        let targetPID = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let targetPID else {
            return "No target application found."
        }

        let axApp = AXUIElementCreateApplication(targetPID)
        var menuBarRef: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else {
            return "Unable to read AXMenuBar."
        }
        let menuBar = menuBarRef as! AXUIElement
        guard let topMenus = axChildren(of: menuBar), !topMenus.isEmpty else {
            return "Menu bar has no items."
        }

        var sections: [String] = []
        var totalChars = 0
        for menu in topMenus {
            let title = elementTitle(menu)
            guard !title.isEmpty else { continue }
            let enabledItems = submenuItems(from: menu).compactMap { item -> String? in
                let enabled = FocusTracker.axBool(item, attribute: kAXEnabledAttribute as CFString) ?? true
                guard enabled else { return nil }
                let label = elementTitle(item)
                return label.isEmpty ? nil : label
            }
            let summary = enabledItems.isEmpty ? title : "\(title): \(enabledItems.prefix(12).joined(separator: ", "))"
            let sepLen = sections.isEmpty ? 0 : 3
            if totalChars + summary.count + sepLen > maxCharacters {
                break
            }
            sections.append(summary)
            totalChars += summary.count + sepLen
        }
        return sections.isEmpty ? "No menu items found." : sections.joined(separator: " | ")
    }

    /// Walks the target (or frontmost) app's menu bar along `path` and presses the target `AXMenuItem`.
    public static func invokeMenu(path: [String], forPID pid: pid_t? = nil) -> (ok: Bool, message: String) {
        let cleanedPath = path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedPath.isEmpty else {
            return (false, "Menu path is empty.")
        }
        guard AXIsProcessTrusted() else {
            return (false, "Accessibility permission is not granted.")
        }
        let targetPID = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let targetPID else {
            return (false, "No target application found.")
        }

        let axApp = AXUIElementCreateApplication(targetPID)
        var menuBarRef: AnyObject?
        let menuBarErr = AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef)
        guard menuBarErr == .success, let menuBarRef else {
            let appName = NSRunningApplication(processIdentifier: targetPID)?.localizedName ?? "app"
            return (false, "Unable to read AXMenuBar for \(appName).")
        }
        let menuBar = menuBarRef as! AXUIElement

        guard var currentChildren = axChildren(of: menuBar), !currentChildren.isEmpty else {
            return (false, "Menu bar has no items.")
        }

        var targetItem: AXUIElement?
        for (idx, segment) in cleanedPath.enumerated() {
            guard let best = bestMatchingElement(in: currentChildren, query: segment) else {
                return (false, "Menu item \"\(segment)\" not found at depth \(idx + 1).")
            }
            targetItem = best
            if idx + 1 < cleanedPath.count {
                let submenus = submenuItems(from: best)
                if submenus.isEmpty {
                    return (false, "Menu item \"\(segment)\" has no submenu.")
                }
                currentChildren = submenus
            }
        }

        guard let item = targetItem else {
            return (false, "No target menu item resolved.")
        }

        let pressErr = AXUIElementPerformAction(item, kAXPressAction as CFString)
        if pressErr == .success {
            return (true, "Invoked menu \(cleanedPath.joined(separator: " -> ")).")
        }
        return (false, "AXPress failed (\(pressErr.rawValue)) for \(cleanedPath.joined(separator: " -> ")).")
    }

    private static func normalizeTitle(_ title: String) -> String {
        title
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func foldDiacritics(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    private static func axChildren(of element: AXUIElement) -> [AXUIElement]? {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement] else {
            return nil
        }
        return list
    }

    private static func elementTitle(_ element: AXUIElement) -> String {
        if let t = FocusTracker.axString(element, attribute: kAXTitleAttribute as CFString), !t.isEmpty {
            return t
        }
        if let t = FocusTracker.axString(element, attribute: kAXDescriptionAttribute as CFString), !t.isEmpty {
            return t
        }
        return ""
    }

    private static func bestMatchingElement(in elements: [AXUIElement], query: String) -> AXUIElement? {
        var bestElem: AXUIElement?
        var bestScore = 0
        for elem in elements {
            let title = elementTitle(elem)
            guard !title.isEmpty else { continue }
            let score = matchMenuTitle(query, candidate: title)
            if score > bestScore {
                bestScore = score
                bestElem = elem
            }
        }
        return bestElem
    }

    private static func submenuItems(from element: AXUIElement) -> [AXUIElement] {
        var ref: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
           let children = ref as? [AXUIElement] {
            for child in children {
                let role = FocusTracker.axString(child, attribute: kAXRoleAttribute as CFString) ?? ""
                if role == (kAXMenuRole as String) {
                    return axChildren(of: child) ?? []
                }
            }
            if !children.isEmpty {
                return children
            }
        }
        return []
    }
}

/// Summarizes high-signal changes between two Accessibility snapshots (< 450 characters).
public struct AXStateDelta: Equatable, Sendable {
    public static func summarize(
        previousApp: String,
        previousWindowTitle: String,
        previousLines: [String],
        currentApp: String,
        currentWindowTitle: String,
        currentLines: [String]
    ) -> String {
        var parts: [String] = []

        if previousApp != currentApp {
            parts.append("App changed: \(previousApp) → \(currentApp)")
        }
        if previousWindowTitle != currentWindowTitle {
            parts.append("Window changed: \(previousWindowTitle) → \(currentWindowTitle)")
        }

        let prevSet = Set(previousLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let currLines = currentLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        var deltas: [String] = []
        var seenDeltas: Set<String> = []
        for line in currLines where !prevSet.contains(line) {
            if deltas.count >= 8 { break }
            let compact = compactLine(line)
            if !compact.isEmpty && seenDeltas.insert(compact).inserted {
                deltas.append(compact)
            }
        }

        if !deltas.isEmpty {
            parts.append(deltas.joined(separator: "; "))
        }

        if parts.isEmpty {
            return "No visible Accessibility state change."
        }

        let joined = parts.joined(separator: " | ")
        if joined.count <= 450 {
            return joined
        }
        let limit = 447
        return String(joined.prefix(limit)) + "..."
    }

    /// CUA-style `since` delta compression for multi-turn Accessibility context:
    /// When the same window (`previousWindowKey == currentWindowKey`) stayed stable and <= 35% of
    /// AX tree lines changed, returns a compact delta update (saving 60–85% per-turn tokens while
    /// preserving all live `[#id]` handles). Returns `nil` when a full tree refresh should be sent
    /// (first turn, window switch/resize, or major layout change).
    public static func compactTreeUpdate(
        previousWindowKey: String,
        previousLines: [String],
        currentWindowKey: String,
        currentLines: [String]
    ) -> String? {
        guard !previousWindowKey.isEmpty,
              previousWindowKey == currentWindowKey,
              previousLines.count >= 6,
              currentLines.count >= 6 else {
            return nil
        }
        let prevTrimmed = previousLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let currTrimmed = currentLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let prevSet = Set(prevTrimmed)
        let currSet = Set(currTrimmed)

        let added = currTrimmed.filter { !prevSet.contains($0) }
        let removed = prevTrimmed.filter { !currSet.contains($0) }
        let total = max(prevTrimmed.count, currTrimmed.count)
        let changeRatio = Double(added.count + removed.count) / Double(max(1, total))

        // If > 35% of the window's AX tree changed (e.g. new modal, tab switch, mode resize), send full tree.
        guard changeRatio <= 0.35 else {
            return nil
        }

        if added.isEmpty && removed.isEmpty {
            return "AX tree unchanged (same window; all prior [#id] handles remain valid)."
        }

        var lines: [String] = ["AX delta since last step (same window; unchanged [#id] handles remain valid):"]
        for line in added.prefix(24) {
            lines.append("+ \(line)")
        }
        if added.count > 24 {
            lines.append("+ ... (\(added.count - 24) more updated)")
        }
        for line in removed.prefix(12) {
            lines.append("- \(line)")
        }
        if removed.count > 12 {
            lines.append("- ... (\(removed.count - 12) more removed)")
        }
        return lines.joined(separator: "\n")
    }

    private static func compactLine(_ line: String) -> String {
        if let valRange = line.range(of: "val=\"") {
            let after = line[valRange.upperBound...]
            if let endQuote = after.firstIndex(of: "\"") {
                let extracted = String(after[..<endQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !extracted.isEmpty {
                    return extracted
                }
            }
        }
        return line
    }
}
