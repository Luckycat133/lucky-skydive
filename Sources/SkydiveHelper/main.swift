import AppKit
import Foundation
import Security
import SkydiveSupport

/// Background LaunchAgent helper mirroring `SkydiveHelper.app`.
/// Holds the global Carbon hotkey over XPC (`com.skydive.clone.agent`) and wakes/launches
/// Skydive.app when the shortcut is pressed even if the main app is not running.
final class SkydiveHelperDaemon: NSObject, NSXPCListenerDelegate, SkydiveShortcutAgentProtocol {
    private struct ClientLease {
        let id: UUID
        let connection: NSXPCConnection
        var registeredAppPath: String?
    }

    private let listener: NSXPCListener
    private let hotKey = CarbonHotKey(signature: 0x534B5944, hotKeyID: 1)
    private let lock = NSLock()
    private var activeLease: ClientLease?
    private var connectionToLeaseID: [ObjectIdentifier: UUID] = [:]
    private var activeRegistrationGeneration: UUID?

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
        guard verifyClientCodeSignature(for: newConnection) else {
            return false
        }

        let leaseID = UUID()
        let connKey = ObjectIdentifier(newConnection)

        let accepted: Bool = lock.withLock {
            if let existing = activeLease, existing.connection !== newConnection {
                // Prevent a second same-UID connection from silently hijacking an active lease.
                return false
            }
            activeLease = ClientLease(id: leaseID, connection: newConnection, registeredAppPath: nil)
            connectionToLeaseID[connKey] = leaseID
            return true
        }

        guard accepted else {
            return false
        }

        newConnection.exportedInterface = SkydiveXPCInterface.makeAgentInterface()
        newConnection.exportedObject = self
        newConnection.remoteObjectInterface = SkydiveXPCInterface.makeClientInterface()

        let cleanup: () -> Void = { [weak self, weak newConnection] in
            guard let self else { return }
            self.lock.withLock {
                if let connKey = newConnection.map(ObjectIdentifier.init) {
                    if self.connectionToLeaseID[connKey] == leaseID {
                        self.connectionToLeaseID.removeValue(forKey: connKey)
                    }
                }
                if self.activeLease?.id == leaseID {
                    self.activeLease = nil
                }
            }
        }

        newConnection.invalidationHandler = cleanup
        newConnection.interruptionHandler = cleanup
        newConnection.resume()
        return true
    }

    // MARK: - SkydiveShortcutAgentProtocol

    func registerShortcut(_ registration: ShortcutRegistration, reply: @escaping (Bool, String?) -> Void) {
        guard isCurrentConnectionAuthorized() else {
            reply(false, "Unauthorized XPC client")
            return
        }
        guard ShortcutRegistration.isValidMainAppBundlePath(registration.appBundlePath) else {
            reply(false, "Invalid main app bundle path")
            return
        }
        let currentID = currentConnectionLeaseID()
        lock.withLock {
            guard var lease = activeLease, lease.id == currentID else { return }
            lease.registeredAppPath = registration.appBundlePath
            activeLease = lease
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                reply(false, "Helper deallocated")
                return
            }
            let registrationGeneration = UUID()
            self.activeRegistrationGeneration = registrationGeneration
            var capturedProblem: String?
            self.hotKey.onProblem = { [weak self] msg in
                guard let self, self.activeRegistrationGeneration == registrationGeneration else {
                    self?.notifyClientRegistration(registered: false, problem: msg)
                    return
                }
                capturedProblem = msg
            }
            let ok = self.hotKey.register(registration.shortcut)
            if self.activeRegistrationGeneration == registrationGeneration {
                self.hotKey.onProblem = { [weak self] msg in
                    self?.notifyClientRegistration(registered: false, problem: msg)
                }
            }
            reply(ok, capturedProblem)
        }
    }

    func unregisterShortcut(reply: @escaping () -> Void) {
        guard isCurrentConnectionAuthorized() else {
            reply()
            return
        }
        let currentID = currentConnectionLeaseID()
        lock.withLock {
            guard var lease = activeLease, lease.id == currentID else { return }
            lease.registeredAppPath = nil
            activeLease = lease
        }
        DispatchQueue.main.async { [weak self] in
            self?.hotKey.unregister()
            reply()
        }
    }

    func setSuppressed(_ suppressed: Bool) {
        guard isCurrentConnectionAuthorized() else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.hotKey.suppressed = suppressed
        }
    }

    func ping(reply: @escaping (Bool) -> Void) {
        reply(isCurrentConnectionAuthorized())
    }

    // MARK: - Client Verification & Lease Guards

    private func currentConnectionLeaseID() -> UUID? {
        guard let current = NSXPCConnection.current() else { return nil }
        let key = ObjectIdentifier(current)
        return lock.withLock { connectionToLeaseID[key] }
    }

    private func isCurrentConnectionAuthorized() -> Bool {
        guard let current = NSXPCConnection.current() else { return false }
        let key = ObjectIdentifier(current)
        return lock.withLock {
            guard let lease = activeLease, let leaseID = connectionToLeaseID[key] else { return false }
            return lease.id == leaseID && lease.connection === current
        }
    }

    private func verifyClientCodeSignature(for connection: NSXPCConnection) -> Bool {
        let requirementString = "identifier \"\(SkydiveConstants.bundleIdentifier)\""
        if #available(macOS 13.0, *) {
            connection.setCodeSigningRequirement(requirementString)
        }

        var requirement: SecRequirement?
        let reqStatus = SecRequirementCreateWithString(requirementString as CFString, [], &requirement)
        guard reqStatus == errSecSuccess, let req = requirement else {
            return false
        }

        let pid = connection.processIdentifier
        guard pid > 0 else {
            return false
        }
        let attributes: [CFString: Any] = [kSecGuestAttributePid: pid]
        var codeRef: SecCode?
        let copyStatus = SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &codeRef)
        guard copyStatus == errSecSuccess, let code = codeRef else {
            return false
        }

        let validityStatus = SecCodeCheckValidity(code, [], req)
        return validityStatus == errSecSuccess
    }

    // MARK: - Hotkey Dispatch

    private func handleHotKeyPress() {
        let client = lock.withLock { activeLease?.connection }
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
        let path = lock.withLock { activeLease?.registeredAppPath }
        guard let path, ShortcutRegistration.isValidMainAppBundlePath(path) else { return }
        let url = URL(fileURLWithPath: path)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    private func notifyClientRegistration(registered: Bool, problem: String?) {
        let client = lock.withLock { activeLease?.connection }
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
