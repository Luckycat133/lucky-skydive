import Darwin
import Foundation

public enum POSIXPermissions {
    public static let privateDirectoryMode: mode_t = 0o700
    public static let privateFileMode: mode_t = 0o600

    @discardableResult
    public static func applyPrivateDirectoryPermissions(at url: URL) -> Bool {
        applyPermissions(mode: privateDirectoryMode, at: url)
    }

    @discardableResult
    public static func applyPrivateFilePermissions(at url: URL) -> Bool {
        applyPermissions(mode: privateFileMode, at: url)
    }

    @discardableResult
    public static func applyPermissions(mode: mode_t, at url: URL) -> Bool {
        let fm = FileManager.default
        let path = url.path
        guard !path.isEmpty else { return false }
        do {
            try fm.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: path)
        } catch {
            if chmod(path, mode) != 0 {
                return false
            }
        }
        return true
    }
}
