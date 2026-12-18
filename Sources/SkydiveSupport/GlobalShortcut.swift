import AppKit
import Carbon
import Foundation

public struct GlobalShortcut: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var key: String

    public init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// Default Skydive activation shortcut: Option + Space
    public static let defaultLauncher = GlobalShortcut(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(optionKey),
        key: "Space"
    )

    /// Default stop shortcut: Control + Option + Escape (in addition to double-Escape)
    public static let defaultStop = GlobalShortcut(
        keyCode: UInt32(kVK_Escape),
        modifiers: UInt32(controlKey | optionKey),
        key: "Esc"
    )

    public var displayString: String {
        var parts: [String] = []
        if (modifiers & UInt32(controlKey)) != 0 { parts.append("⌃") }
        if (modifiers & UInt32(optionKey)) != 0 { parts.append("⌥") }
        if (modifiers & UInt32(shiftKey)) != 0 { parts.append("⇧") }
        if (modifiers & UInt32(cmdKey)) != 0 { parts.append("⌘") }
        parts.append(key.isEmpty ? Self.keyName(for: keyCode) : key)
        return parts.joined()
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return "Key\(keyCode)"
        }
    }
}

/// Registers a system-wide Carbon global hotkey without requiring Accessibility permission.
public final class CarbonHotKey {
    public var onPress: (() -> Void)?
    public var onRegistrationChange: ((Bool) -> Void)?
    public var onProblem: ((String) -> Void)?

    public var suppressed: Bool = false
    public private(set) var shortcut: GlobalShortcut?
    public private(set) var isRegistered: Bool = false

    private let signature: OSType
    private let hotKeyID: UInt32
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    public init(signature: OSType = 0x534B5944 /* 'SKYD' */, hotKeyID: UInt32 = 1) {
        self.signature = signature
        self.hotKeyID = hotKeyID
    }

    deinit {
        unregister()
    }

    @discardableResult
    public func register(_ newShortcut: GlobalShortcut) -> Bool {
        unregister()
        shortcut = newShortcut

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let userData, let eventRef else { return noErr }
                let instance = Unmanaged<CarbonHotKey>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyEventID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyEventID
                )
                if status == noErr,
                   hotKeyEventID.signature == instance.signature,
                   hotKeyEventID.id == instance.hotKeyID,
                   !instance.suppressed {
                    DispatchQueue.main.async {
                        instance.onPress?()
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )

        guard installStatus == noErr else {
            let msg = "Failed to install Carbon event handler (OSStatus \(installStatus))"
            onProblem?(msg)
            onRegistrationChange?(false)
            return false
        }

        let hkID = EventHotKeyID(signature: signature, id: hotKeyID)
        let regStatus = RegisterEventHotKey(
            newShortcut.keyCode,
            newShortcut.modifiers,
            hkID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        if regStatus != noErr {
            unregister()
            let msg = "\(newShortcut.displayString) is already in use or unavailable (OSStatus \(regStatus)). Choose another shortcut."
            onProblem?(msg)
            onRegistrationChange?(false)
            return false
        }

        isRegistered = true
        onRegistrationChange?(true)
        return true
    }

    public func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        if isRegistered {
            isRegistered = false
            onRegistrationChange?(false)
        }
    }
}
