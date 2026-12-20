import AppKit
import ApplicationServices
import Foundation

/// Native macOS menu bar navigator using Accessibility (`AXMenuBar`) with bilingual EN/ZH alias matching.
public enum MenuBarNavigator {
    private static let bilingualAliases: [String: Set<String>] = [
        "file": ["file", "文件"],
        "文件": ["file", "文件"],
        "edit": ["edit", "编辑"],
        "编辑": ["edit", "编辑"],
        "view": ["view", "显示", "视图"],
        "显示": ["view", "显示", "视图"],
        "视图": ["view", "显示", "视图"],
        "window": ["window", "窗口"],
        "窗口": ["window", "窗口"],
        "new": ["new", "新建"],
        "新建": ["new", "新建"],
        "open": ["open", "打开"],
        "打开": ["open", "打开"],
        "save": ["save", "保存"],
        "保存": ["save", "保存"],
        "close": ["close", "关闭"],
        "关闭": ["close", "关闭"],
        "copy": ["copy", "拷贝", "复制"],
        "拷贝": ["copy", "拷贝", "复制"],
        "复制": ["copy", "拷贝", "复制"],
        "paste": ["paste", "粘贴"],
        "粘贴": ["paste", "粘贴"],
        "select all": ["select all", "全选"],
        "全选": ["select all", "全选"],
        "undo": ["undo", "撤销"],
        "撤销": ["undo", "撤销"],
        "scientific": ["scientific", "科学型"],
        "科学型": ["scientific", "科学型"],
        "basic": ["basic", "基本"],
        "基本": ["basic", "基本"]
    ]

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

        if let qAliases = bilingualAliases[qFold] ?? bilingualAliases[qLower] {
            if qAliases.contains(cFold) || qAliases.contains(cLower) {
                return 65
            }
            if qAliases.contains(where: { cFold.contains($0) || cLower.contains($0) }) {
                return 45
            }
        }

        return 0
    }

    /// Walks the frontmost app's menu bar along `path` and presses the target `AXMenuItem`.
    public static func invokeMenu(path: [String]) -> (ok: Bool, message: String) {
        let cleanedPath = path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedPath.isEmpty else {
            return (false, "Menu path is empty.")
        }
        guard AXIsProcessTrusted() else {
            return (false, "Accessibility permission is not granted.")
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return (false, "No frontmost application found.")
        }

        let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)
        var menuBarRef: AnyObject?
        let menuBarErr = AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef)
        guard menuBarErr == .success, let menuBarRef else {
            return (false, "Unable to read AXMenuBar for \(frontApp.localizedName ?? "app").")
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
