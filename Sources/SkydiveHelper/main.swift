import AppKit
import Foundation
import SkydiveSupport

/// Background LaunchAgent helper mirroring `SkydiveHelper.app`.
/// Holds the global Carbon hotkey over XPC (`com.skydive.clone.agent`) and wakes/launches
/// Skydive.app when the shortcut is pressed even if the main app is not running.
final class SkydiveHelperDaemon: NSObject, NSXPCListenerDelegate, SkydiveShortcutAgentProtocol {
    private let listener: NSXPCListener
    private let hotKey = CarbonHotKey(signature: 0x534B5944, hotKeyID: 1)
    private let lock = NSLock()
    private var activeClient: NSXPCConnection?
    private var registeredAppPath: String?

    override init() {
        self.listener = NSXPCListener(machServiceName: SkydiveConstants.helperMachServiceName)
        super.init()
        listener.delegate = self

        hotKey.onPress = { [weak self] in
            self?.handleHotKeyPress()
        }
        hotKey.onProblem = { [weak self] msg in
            self?.notifyClientRegistration(registered: false, problem: msg)
        }
    }

    func start() {
        listener.resume()
    }

    // MARK: - NSXPCListenerDelegate

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard newConnection.effectiveUserIdentifier == geteuid() else {
            return false
        }
        newConnection.exportedInterface = SkydiveXPCInterface.makeAgentInterface()
        newConnection.exportedObject = self
        newConnection.remoteObjectInterface = SkydiveXPCInterface.makeClientInterface()
        newConnection.invalidationHandler = { [weak self] in
            self?.lock.withLock {
                if self?.activeClient === newConnection {
                    self?.activeClient = nil
                }
            }
        }
        lock.withLock {
            activeClient = newConnection
        }
        newConnection.resume()
        return true
    }

    // MARK: - SkydiveShortcutAgentProtocol

    func registerShortcut(_ registration: ShortcutRegistration, reply: @escaping (Bool, String?) -> Void) {
        guard ShortcutRegistration.isValidMainAppBundlePath(registration.appBundlePath) else {
            reply(false, "Invalid main app bundle path")
            return
        }
        lock.withLock {
            registeredAppPath = registration.appBundlePath
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                reply(false, "Helper deallocated")
                return
            }
            var capturedProblem: String?
            self.hotKey.onProblem = { msg in capturedProblem = msg }
            let ok = self.hotKey.register(registration.shortcut)
            self.hotKey.onProblem = { [weak self] msg in
                self?.notifyClientRegistration(registered: false, problem: msg)
            }
            reply(ok, capturedProblem)
        }
    }

    func unregisterShortcut(reply: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            self?.hotKey.unregister()
            reply()
        }
    }

    func setSuppressed(_ suppressed: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.hotKey.suppressed = suppressed
        }
    }

    func ping(reply: @escaping (Bool) -> Void) {
        reply(true)
    }

    // MARK: - Hotkey Dispatch

    private func handleHotKeyPress() {
        let client = lock.withLock { activeClient }
        if let client,
           let proxy = client.remoteObjectProxyWithErrorHandler({ [weak self] _ in
               self?.launchMainAppIfNeeded()
           }) as? SkydiveShortcutClientProtocol {
            proxy.shortcutPressed()
        } else {
            launchMainAppIfNeeded()
        }
    }

    private func launchMainAppIfNeeded() {
        let path = lock.withLock { registeredAppPath }
        guard let path, ShortcutRegistration.isValidMainAppBundlePath(path) else { return }
        let url = URL(fileURLWithPath: path)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    private func notifyClientRegistration(registered: Bool, problem: String?) {
        let client = lock.withLock { activeClient }
        if let proxy = client?.remoteObjectProxy as? SkydiveShortcutClientProtocol {
            proxy.shortcutRegistrationChanged(registered, problem: problem)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let daemon = SkydiveHelperDaemon()
daemon.start()
app.run()
