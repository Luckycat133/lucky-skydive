import Foundation

@objc(SkydiveShortcutRegistration)
public final class ShortcutRegistration: NSObject, NSSecureCoding {
    public static var supportsSecureCoding: Bool { true }

    public let keyCode: UInt32
    public let modifiers: UInt32
    public let keyName: String
    public let appBundlePath: String

    public init(shortcut: GlobalShortcut, appBundlePath: String) {
        self.keyCode = shortcut.keyCode
        self.modifiers = shortcut.modifiers
        self.keyName = shortcut.key
        self.appBundlePath = appBundlePath
        super.init()
    }

    public required init?(coder: NSCoder) {
        self.keyCode = UInt32(coder.decodeInt32(forKey: "keyCode"))
        self.modifiers = UInt32(coder.decodeInt32(forKey: "modifiers"))
        self.keyName = coder.decodeObject(of: NSString.self, forKey: "keyName") as String? ?? ""
        self.appBundlePath = coder.decodeObject(of: NSString.self, forKey: "appBundlePath") as String? ?? ""
        super.init()
    }

    public func encode(with coder: NSCoder) {
        coder.encode(Int32(bitPattern: keyCode), forKey: "keyCode")
        coder.encode(Int32(bitPattern: modifiers), forKey: "modifiers")
        coder.encode(keyName as NSString, forKey: "keyName")
        coder.encode(appBundlePath as NSString, forKey: "appBundlePath")
    }

    public var shortcut: GlobalShortcut {
        GlobalShortcut(keyCode: keyCode, modifiers: modifiers, key: keyName)
    }

    public static func isValidMainAppBundlePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.count <= 1024 else { return false }
        guard path.hasPrefix("/") else { return false }
        let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardizedPath.hasSuffix(".app") else { return false }
        let url = URL(fileURLWithPath: standardizedPath, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true,
              values.isSymbolicLink != true else {
            return false
        }
        guard let bundleIdentifier = Bundle(url: url)?.bundleIdentifier,
              bundleIdentifier == SkydiveConstants.bundleIdentifier else {
            return false
        }
        return true
    }
}

@objc(SkydiveShortcutAgent)
public protocol SkydiveShortcutAgentProtocol {
    func registerShortcut(_ registration: ShortcutRegistration, reply: @escaping (Bool, String?) -> Void)
    func unregisterShortcut(reply: @escaping () -> Void)
    func setSuppressed(_ suppressed: Bool)
    func ping(reply: @escaping (Bool) -> Void)
}

@objc(SkydiveShortcutClient)
public protocol SkydiveShortcutClientProtocol {
    func shortcutPressed()
    func shortcutRegistrationChanged(_ registered: Bool, problem: String?)
}

public enum SkydiveXPCInterface {
    public static func makeAgentInterface() -> NSXPCInterface {
        let iface = NSXPCInterface(with: SkydiveShortcutAgentProtocol.self)
        let allowed = NSSet(array: [ShortcutRegistration.self, NSString.self]) as? Set<AnyHashable> ?? Set()
        iface.setClasses(allowed, for: #selector(SkydiveShortcutAgentProtocol.registerShortcut(_:reply:)), argumentIndex: 0, ofReply: false)
        return iface
    }

    public static func makeClientInterface() -> NSXPCInterface {
        NSXPCInterface(with: SkydiveShortcutClientProtocol.self)
    }
}
