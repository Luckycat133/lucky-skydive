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

public struct AccessibilityTreePresentation: Sendable {
    public let text: String
    public let focus: FocusedAppSnapshot?
    public let nodeCount: Int

    public init(text: String, focus: FocusedAppSnapshot?, nodeCount: Int) {
        self.text = text
        self.focus = focus
        self.nodeCount = nodeCount
    }
}

/// Captures, prunes, flattens, and formats the macOS Accessibility tree for model context.
/// Mirrors Skydive's `ComputerUseCore.UIElementTreeTransformation` pipeline.
public final class UIElementTreeInspector {
    public struct Limits: Sendable {
        public var maxDepth: Int
        public var maxNodes: Int
        public var maxCharacters: Int

        public init(maxDepth: Int = 7, maxNodes: Int = 180, maxCharacters: Int = 5500) {
            self.maxDepth = maxDepth
            self.maxNodes = maxNodes
            self.maxCharacters = maxCharacters
        }
    }

    private let limits: Limits

    public init(limits: Limits = Limits()) {
        self.limits = limits
    }

    public func captureFrontmostPresentation() -> AccessibilityTreePresentation {
        let focus = FocusTracker.captureCurrentFocus()
        guard let focus, AXIsProcessTrusted() else {
            return AccessibilityTreePresentation(
                text: focus.map { "Frontmost App: \($0.applicationName)" } ?? "Accessibility unavailable.",
                focus: focus,
                nodeCount: 0
            )
        }

        let axApp = AXUIElementCreateApplication(focus.pid)
        let rootElement = FocusTracker.axElement(axApp, attribute: kAXFocusedWindowAttribute as CFString) ?? axApp
        let focusedElement = FocusTracker.axElement(axApp, attribute: kAXFocusedUIElementAttribute as CFString)

        var nextID = 1
        let rawTree = buildNode(element: rootElement, focused: focusedElement, depth: 0, nextID: &nextID)
        let pruned = rawTree.flatMap { pruneAndFlatten($0) }

        var lines: [String] = []
        lines.append("App: \(focus.applicationName) (\(focus.bundleIdentifier ?? "unknown"))")
        if let title = focus.windowTitle, !title.isEmpty {
            lines.append("Window: \(title)")
        }
        if let frame = focus.windowFrame {
            lines.append("WindowFrame: \(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.maxX)),\(Int(frame.maxY))")
        }
        if let selected = focus.selectedText, !selected.isEmpty {
            lines.append("SelectedText: \"\(selected.replacingOccurrences(of: "\n", with: " "))\"")
        }
        if focus.isSecureInputEnabled {
            lines.append("SecureInput: ACTIVE (password/sensitive field focused)")
        }

        if let root = pruned {
            lines.append("Elements:")
            renderLines(node: root, indent: 0, into: &lines)
        }

        var full = lines.joined(separator: "\n")
        if full.count > limits.maxCharacters {
            full = String(full.prefix(limits.maxCharacters)) + "\n... [truncated]"
        }
        return AccessibilityTreePresentation(text: full, focus: focus, nodeCount: nextID - 1)
    }

    private func buildNode(
        element: AXUIElement,
        focused: AXUIElement?,
        depth: Int,
        nextID: inout Int
    ) -> UIElementRenderNode? {
        guard depth <= limits.maxDepth, nextID <= limits.maxNodes else { return nil }

        let role = FocusTracker.axString(element, attribute: kAXRoleAttribute as CFString) ?? "AXUnknown"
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

        var children: [UIElementRenderNode] = []
        if depth < limits.maxDepth, nextID <= limits.maxNodes {
            var childrenRef: AnyObject?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let axChildren = childrenRef as? [AXUIElement] {
                for child in axChildren.prefix(40) {
                    if nextID > limits.maxNodes { break }
                    if let childNode = buildNode(element: child, focused: focused, depth: depth + 1, nextID: &nextID) {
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

    private func renderLines(node: UIElementRenderNode, indent: Int, into lines: inout [String]) {
        let pad = String(repeating: "  ", count: min(indent, 6))
        var parts: [String] = ["[\(node.id)] \(node.role.replacingOccurrences(of: "AX", with: ""))"]
        if !node.title.isEmpty {
            parts.append("\"\(node.title.replacingOccurrences(of: "\n", with: " "))\"")
        }
        if let val = node.value, !val.isEmpty, val != node.title {
            parts.append("val=\"\(val.replacingOccurrences(of: "\n", with: " "))\"")
        }
        if let f = node.frame, f.width > 1, f.height > 1 {
            parts.append("@(\(Int(f.midX)),\(Int(f.midY)) \(Int(f.width))x\(Int(f.height)))")
        }
        if node.isFocused { parts.append("[FOCUSED]") }
        if !node.isEnabled { parts.append("[disabled]") }

        lines.append(pad + parts.joined(separator: " "))
        for child in node.children {
            renderLines(node: child, indent: indent + 1, into: &lines)
        }
    }
}
