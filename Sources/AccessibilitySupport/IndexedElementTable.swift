import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Compact interactive macOS Accessibility element entry for grounded coordinate inspection.
public struct IndexedUIElement: Equatable, Sendable {
    public let role: String
    public let title: String
    public let frame: CGRect
    public let isEnabled: Bool

    public init(role: String, title: String, frame: CGRect, isEnabled: Bool = true) {
        self.role = role
        self.title = title
        self.frame = frame
        self.isEnabled = isEnabled
    }
}

/// Builds a token-efficient `[r1]..[rN]` Accessibility element reference table scoped to an
/// optional desktop-point region, helping local and free VLMs click dense UI controls accurately.
public enum IndexedElementTable {
    public static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXCheckBox",
        "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXMenuButton", "AXMenuItem",
        "AXLink", "AXTab", "AXSlider", "AXDisclosureTriangle", "AXStaticText",
        "AXCell", "AXRow", "AXOutlineRow", "AXToolbarButton", "AXSegmentedControl"
    ]

    /// Strips control characters/newlines and caps length so untrusted macOS UI labels cannot inject lines.
    public static func sanitizeLabel(_ raw: String, maxLength: Int = 64) -> String {
        let cleaned = raw.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return " "
            }
            return Character(scalar)
        }
        let collapsed = String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(maxLength - 1)) + "…"
    }

    /// Formats interactive elements (optionally filtered to those overlapping `inRegion`) into
    /// a compact `[rN]` table capped at `maxCount` rows. When `pictureMapping` is provided,
    /// `center=(cx,cy)` and `size=WxH` are projected into exact screenshot picture pixels.
    public static func format(
        elements: [IndexedUIElement],
        inRegion region: CGRect? = nil,
        pictureMapping: AXPictureMapping? = nil,
        maxCount: Int = 24
    ) -> String {
        guard maxCount > 0 else { return "" }
        let filtered: [IndexedUIElement]
        if let region, !region.isNull, region.width > 0, region.height > 0 {
            filtered = elements.filter { el in
                el.frame.width > 0 && el.frame.height > 0 && el.frame.intersects(region)
            }
        } else {
            filtered = elements.filter { $0.frame.width > 0 && $0.frame.height > 0 }
        }
        guard !filtered.isEmpty else { return "" }

        let capped = filtered.prefix(maxCount)
        var lines: [String] = []
        lines.reserveCapacity(capped.count)
        for (idx, el) in capped.enumerated() {
            let shortRole = el.role.hasPrefix("AX") ? String(el.role.dropFirst(2)) : el.role
            let safeRole = sanitizeLabel(shortRole, maxLength: 24)
            let safeTitle = sanitizeLabel(el.title, maxLength: 56)
            let mapped = pictureMapping?.mapDesktopRect(el.frame) ?? el.frame
            let cx = Int(mapped.midX.rounded())
            let cy = Int(mapped.midY.rounded())
            let w = Int(mapped.width.rounded())
            let h = Int(mapped.height.rounded())
            let disabledSuffix = el.isEnabled ? "" : " [disabled]"
            let titlePart = safeTitle.isEmpty ? "" : " \"\(safeTitle)\""
            lines.append("[r\(idx + 1)] \(safeRole)\(titlePart) center=(\(cx),\(cy)) size=\(w)x\(h)\(disabledSuffix)")
        }
        return lines.joined(separator: "\n")
    }

    /// Captures interactive Accessibility elements from the frontmost macOS application window
    /// overlapping `region` (in desktop points). Returns an empty array cleanly if AX permission
    /// is not granted or in headless CI environments.
    public static func captureForFrontmostApp(
        inRegion region: CGRect? = nil,
        maxCount: Int = 24
    ) -> [IndexedUIElement] {
        guard AXIsProcessTrusted(), maxCount > 0 else { return [] }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return [] }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)

        var focusedWin: CFTypeRef?
        let rootElement: AXUIElement
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWin) == .success,
           let winRef = focusedWin,
           CFGetTypeID(winRef) == AXUIElementGetTypeID() {
            rootElement = unsafeBitCast(winRef, to: AXUIElement.self)
        } else {
            rootElement = appElement
        }

        var collected: [IndexedUIElement] = []
        var visited = 0
        let maxVisit = 240

        func walk(_ element: AXUIElement, depth: Int) {
            if depth > 7 || visited >= maxVisit || collected.count >= maxCount * 2 {
                return
            }
            visited += 1

            let role = copyStringAttr(element, kAXRoleAttribute as CFString) ?? ""
            let title = copyStringAttr(element, kAXTitleAttribute as CFString)
                ?? copyStringAttr(element, kAXDescriptionAttribute as CFString)
                ?? copyStringAttr(element, kAXHelpAttribute as CFString)
                ?? ""
            let enabled = copyBoolAttr(element, kAXEnabledAttribute as CFString) ?? true
            let frame = copyFrame(element)

            if let frame, frame.width >= 4, frame.height >= 4,
               interactiveRoles.contains(role) || !title.isEmpty {
                if region == nil || region?.intersects(frame) == true {
                    collected.append(IndexedUIElement(role: role, title: title, frame: frame, isEnabled: enabled))
                }
            }

            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else {
                return
            }
            for child in children.prefix(32) {
                walk(child, depth: depth + 1)
                if visited >= maxVisit || collected.count >= maxCount * 2 {
                    break
                }
            }
        }

        walk(rootElement, depth: 0)
        return Array(collected.prefix(maxCount))
    }

    private static func copyStringAttr(_ element: AXUIElement, _ attr: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyBoolAttr(_ element: AXUIElement, _ attr: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &value) == .success else { return nil }
        return value as? Bool
    }

    private static func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        let posValue = unsafeBitCast(posVal, to: AXValue.self)
        let sizeValue = unsafeBitCast(sizeVal, to: AXValue.self)
        guard AXValueGetValue(posValue, .cgPoint, &point),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
