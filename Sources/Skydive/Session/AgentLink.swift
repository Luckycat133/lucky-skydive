import AppKit
import Foundation
import SkydiveSupport

/// Manages global shortcut registration via `SkydiveHelper` XPC when installed,
/// falling back cleanly to in-process `CarbonHotKey` registration.
@MainActor
public final class AgentLink: NSObject {
    public var onLauncherShortcut: (() -> Void)?
    public var onStopShortcut: (() -> Void)?
    public var onProblem: ((String) -> Void)?

    private let launcherHotKey = CarbonHotKey(signature: 0x534B5944, hotKeyID: 1)
    private let stopHotKey = CarbonHotKey(signature: 0x534B5944, hotKeyID: 2)
    private var xpcConnection: NSXPCConnection?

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
        syncWithHelperIfAvailable(launcher: launcher)
    }

    public func unregisterAll() {
        launcherHotKey.unregister()
        stopHotKey.unregister()
        xpcConnection?.invalidate()
        xpcConnection = nil
    }

    private func syncWithHelperIfAvailable(launcher: GlobalShortcut) {
        let conn = NSXPCConnection(machServiceName: SkydiveConstants.helperMachServiceName, options: [])
        conn.remoteObjectInterface = SkydiveXPCInterface.makeAgentInterface()
        conn.exportedInterface = SkydiveXPCInterface.makeClientInterface()
        conn.exportedObject = self
        conn.invalidationHandler = { [weak self] in
            Task { @MainActor in
                self?.xpcConnection = nil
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
