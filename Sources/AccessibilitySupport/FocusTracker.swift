import AppKit
import ApplicationServices
import Carbon
import Foundation

public struct FocusedAppSnapshot: Codable, Equatable, Sendable {
    public let bundleIdentifier: String?
    public let applicationName: String
    public let pid: Int32
    public let windowTitle: String?
    public let windowFrame: CGRect?
    public let selectedText: String?
    public let focusedElementRole: String?
    public let focusedElementTitle: String?
    public let isSecureInputEnabled: Bool

    public init(
        bundleIdentifier: String?,
        applicationName: String,
        pid: Int32,
        windowTitle: String?,
        windowFrame: CGRect?,
        selectedText: String?,
        focusedElementRole: String?,
        focusedElementTitle: String?,
        isSecureInputEnabled: Bool
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.pid = pid
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.selectedText = selectedText
        self.focusedElementRole = focusedElementRole
        self.focusedElementTitle = focusedElementTitle
        self.isSecureInputEnabled = isSecureInputEnabled
    }
}

public enum FocusTracker {
    public static func captureCurrentFocus() -> FocusedAppSnapshot? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let name = app.localizedName ?? "Unknown"
        let bundleID = app.bundleIdentifier
        let secureInput = IsSecureEventInputEnabled()

        guard AXIsProcessTrusted() else {
            return FocusedAppSnapshot(
                bundleIdentifier: bundleID,
                applicationName: name,
                pid: pid,
                windowTitle: nil,
                windowFrame: nil,
                selectedText: nil,
                focusedElementRole: nil,
                focusedElementTitle: nil,
                isSecureInputEnabled: secureInput
            )
        }

        let axApp = AXUIElementCreateApplication(pid)

        var focusedWindowTitle: String?
        var focusedWindowFrame: CGRect?
        if let win = axElement(axApp, attribute: kAXFocusedWindowAttribute as CFString) {
            focusedWindowTitle = axString(win, attribute: kAXTitleAttribute as CFString)
            focusedWindowFrame = axFrame(win)
        }

        var selectedText: String?
        var focusedRole: String?
        var focusedTitle: String?
        if let focused = axElement(axApp, attribute: kAXFocusedUIElementAttribute as CFString) {
            focusedRole = axString(focused, attribute: kAXRoleAttribute as CFString)
            focusedTitle = axString(focused, attribute: kAXTitleAttribute as CFString)
                ?? axString(focused, attribute: kAXDescriptionAttribute as CFString)
            if let sel = axString(focused, attribute: kAXSelectedTextAttribute as CFString), !sel.isEmpty {
                selectedText = String(sel.prefix(1024))
            }
        }

        return FocusedAppSnapshot(
            bundleIdentifier: bundleID,
            applicationName: name,
            pid: pid,
            windowTitle: focusedWindowTitle,
            windowFrame: focusedWindowFrame,
            selectedText: selectedText,
            focusedElementRole: focusedRole,
            focusedElementTitle: focusedTitle,
            isSecureInputEnabled: secureInput
        )
    }

    static func axElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    static func axString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    static func axBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success else { return nil }
        if let num = value as? NSNumber { return num.boolValue }
        return nil
    }

    static func axFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: AnyObject?
        var sizeRef: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = sizeRef, CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else { return nil }

        var point = CGPoint.zero
        var size = CGSize.zero
        let posValue = unsafeBitCast(posVal, to: AXValue.self)
        let sizeValue = unsafeBitCast(sizeVal, to: AXValue.self)
        guard AXValueGetValue(posValue, .cgPoint, &point),
              AXValueGetValue(sizeValue, .cgSize, &size)
        else { return nil }

        return CGRect(origin: point, size: size)
    }
}
