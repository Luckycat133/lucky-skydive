import AppKit
import Foundation
import os
import ServiceManagement
import SkydiveSupport

/// Manages global shortcut registration via `SkydiveHelper` XPC when installed,
/// falling back cleanly to in-process `CarbonHotKey` registration. When running from a
/// bundled `.app`, the helper LaunchAgent is registered through `SMAppService`.
@MainActor
public final class AgentLink: NSObject {
    public var onLauncherShortcut: (() -> Void)?
    public var onStopShortcut: (() -> Void)?
    public var onProblem: ((String) -> Void)?

    /// Human-readable `SMAppService` registration state of the `SkydiveHelper` LaunchAgent.
    public private(set) var helperRegistrationStatus: String = "Not checked"

    static let helperPlistName = "SkydiveHelper.plist"

    private let launcherHotKey = CarbonHotKey(signature: 0x534B5944, hotKeyID: 1)
    private let stopHotKey = CarbonHotKey(signature: 0x534B5944, hotKeyID: 2)
    private var xpcConnection: NSXPCConnection?
    private var didAttemptHelperRegistration = false
    private var lastLauncherShortcut: GlobalShortcut?
    private let logger = Logger(subsystem: "com.skydive.clone", category: "AgentLink")

    public override init() {
        super.init()
        launcherHotKey.onPress = { [weak self] in
            self?.onLauncherShortcut?()
        }
        launcherHotKey.onProblem = { [weak self] msg in
            self?.onProblem?(msg)
        }
        stopHotKey.onPress = { [weak self] in
            self?.onStopShortcut?()
        }
    }

    public func register(launcher: GlobalShortcut, stop: GlobalShortcut) {
        _ = launcherHotKey.register(launcher)
        _ = stopHotKey.register(stop)
        lastLauncherShortcut = launcher
        if !didAttemptHelperRegistration {
            didAttemptHelperRegistration = true
            registerLaunchAgentIfBundled()
        }
        syncWithHelperIfAvailable(launcher: launcher)
    }

    /// Registers the bundled `SkydiveHelper` LaunchAgent via `SMAppService`. No-op (with a
    /// logged status) for SwiftPM/dev runs that are not inside a `.app` bundle carrying
    /// `Contents/Library/LaunchAgents/SkydiveHelper.plist`. Never throws.
    @discardableResult
    public func registerLaunchAgentIfBundled() -> String {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            return updateHelperStatus("Skipped: not running from an .app bundle (development run)")
        }
        let plistURL = bundleURL
            .appendingPathComponent("Contents/Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent(Self.helperPlistName)
        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            return updateHelperStatus("Skipped: \(Self.helperPlistName) is not bundled")
        }

        let service = SMAppService.agent(plistName: Self.helperPlistName)
        switch service.status {
        case .enabled:
            return updateHelperStatus("Enabled")
        case .requiresApproval:
            return updateHelperStatus("Requires approval in System Settings → General → Login Items")
        case .notRegistered, .notFound:
            break
        @unknown default:
            break
        }

        do {
            try service.register()
        } catch {
            if service.status == .requiresApproval {
                return updateHelperStatus("Requires approval in System Settings → General → Login Items")
            }
            return updateHelperStatus("Registration failed: \(error.localizedDescription)", isError: true)
        }

        switch service.status {
        case .enabled:
            // Give launchd a moment to spawn the helper, then hand the shortcut over to it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, let launcher = self.lastLauncherShortcut else { return }
                self.syncWithHelperIfAvailable(launcher: launcher)
            }
            return updateHelperStatus("Enabled (newly registered)")
        case .requiresApproval:
            return updateHelperStatus("Requires approval in System Settings → General → Login Items")
        case .notRegistered:
            return updateHelperStatus("Not registered")
        case .notFound:
            return updateHelperStatus("Not found: launchd could not locate \(Self.helperPlistName)", isError: true)
        @unknown default:
            return updateHelperStatus("Unknown status")
        }
    }

    @discardableResult
    private func updateHelperStatus(_ status: String, isError: Bool = false) -> String {
        helperRegistrationStatus = status
        if isError {
            logger.error("SkydiveHelper LaunchAgent: \(status, privacy: .public)")
        } else {
            logger.info("SkydiveHelper LaunchAgent: \(status, privacy: .public)")
        }
        return status
    }

    public func unregisterAll() {
        launcherHotKey.unregister()
        stopHotKey.unregister()
        xpcConnection?.invalidate()
        xpcConnection = nil
    }

    private func syncWithHelperIfAvailable(launcher: GlobalShortcut) {
        xpcConnection?.invalidate()
        xpcConnection = nil
        let conn = NSXPCConnection(machServiceName: SkydiveConstants.helperMachServiceName, options: [])
        conn.remoteObjectInterface = SkydiveXPCInterface.makeAgentInterface()
        conn.exportedInterface = SkydiveXPCInterface.makeClientInterface()
        conn.exportedObject = self
        conn.invalidationHandler = { [weak self, weak conn] in
            Task { @MainActor in
                // Only clear if this is still the current connection (not a replaced one).
                guard let self, self.xpcConnection === conn else { return }
                self.xpcConnection = nil
            }
        }
        conn.resume()
        self.xpcConnection = conn

        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            // Helper not installed; in-process CarbonHotKey remains active.
        }) as? SkydiveShortcutAgentProtocol else {
            return
        }

        let reg = ShortcutRegistration(shortcut: launcher, appBundlePath: Bundle.main.bundlePath)
        proxy.registerShortcut(reg) { [weak self] registered, problem in
            if registered {
                Task { @MainActor [weak self] in
                    // Yield in-process registration to helper to avoid double-triggering
                    self?.launcherHotKey.unregister()
                }
            } else if let problem {
                Task { @MainActor [weak self] in
                    self?.onProblem?(problem)
                }
            }
        }
    }
}

extension AgentLink: SkydiveShortcutClientProtocol {
    public nonisolated func shortcutPressed() {
        Task { @MainActor in
            self.onLauncherShortcut?()
        }
    }

    public nonisolated func shortcutRegistrationChanged(_ registered: Bool, problem: String?) {
        if let problem {
            Task { @MainActor in
                self.onProblem?(problem)
            }
        }
    }
}
