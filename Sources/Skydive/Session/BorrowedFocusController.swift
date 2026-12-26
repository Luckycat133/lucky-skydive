import SkydiveSupport
import AppKit
import Foundation

/// Clean-room recreation of Skydive's `BorrowedFocusNotifications`:
/// remembers which user macOS application was frontmost right before Skydive's Composer was
/// summoned, and returns keyboard/window focus back to that app the moment a prompt is submitted
/// so `type_text`, `hotkey`, `press_key`, and AX inspection target the user's real app instead of Skydive.
@MainActor
public final class BorrowedFocusController {
    public struct BorrowedTarget: Equatable, Sendable {
        public let pid: pid_t
        public let bundleIdentifier: String?
        public let localizedName: String
        public let borrowedAt: Date

        public init(pid: pid_t, bundleIdentifier: String?, localizedName: String, borrowedAt: Date = Date()) {
            self.pid = pid
            self.bundleIdentifier = bundleIdentifier
            self.localizedName = localizedName
            self.borrowedAt = borrowedAt
        }
    }

    public private(set) var currentBorrow: BorrowedTarget?
    public private(set) var lastObservedExternalApp: BorrowedTarget?
    /// Maximum age for returning borrowed focus so stale targets from hours ago are never resurrected.
    public var maxBorrowAgeSeconds: TimeInterval = 300
    private var activationObserver: NotificationObserverToken?

    public init() {
        recordIfExternal(NSWorkspace.shared.frontmostApplication, now: Date())
        activationObserver = NotificationObserverToken(
            center: NSWorkspace.shared.notificationCenter,
            forName: NSWorkspace.didActivateApplicationNotification,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            let name = app.localizedName
            let isRegular = (app.activationPolicy == .regular)
            let now = Date()
            MainActor.assumeIsolated {
                self?.recordIfExternal(pid: pid, bundleIdentifier: bundleID, localizedName: name, isRegular: isRegular, now: now)
            }
        }
    }

    private func recordIfExternal(_ app: NSRunningApplication?, now: Date) {
        guard let app else { return }
        recordIfExternal(
            pid: app.processIdentifier,
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName,
            isRegular: app.activationPolicy == .regular,
            now: now
        )
    }

    private func recordIfExternal(
        pid: pid_t,
        bundleIdentifier: String?,
        localizedName: String?,
        isRegular: Bool,
        now: Date
    ) {
        let selfBundle = Bundle.main.bundleIdentifier
        if pid == ProcessInfo.processInfo.processIdentifier ||
            (selfBundle != nil && bundleIdentifier == selfBundle) {
            return
        }
        guard isRegular else { return }
        lastObservedExternalApp = BorrowedTarget(
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            localizedName: localizedName ?? bundleIdentifier ?? "App",
            borrowedAt: now
        )
    }

    /// Snapshots the currently frontmost non-Skydive application before showing/activating Composer.
    /// Falls back to `lastObservedExternalApp` when macOS already activated Skydive before the
    /// launcher panel appeared (e.g. Dock click, Spotlight, or `open -a Skydive.app`).
    public func captureCurrentFrontmostIfExternal(now: Date = Date()) {
        if let front = NSWorkspace.shared.frontmostApplication {
            let selfBundle = Bundle.main.bundleIdentifier
            let isSelf = front.processIdentifier == ProcessInfo.processInfo.processIdentifier ||
                (selfBundle != nil && front.bundleIdentifier == selfBundle)
            if !isSelf, front.activationPolicy == .regular {
                let target = BorrowedTarget(
                    pid: front.processIdentifier,
                    bundleIdentifier: front.bundleIdentifier,
                    localizedName: front.localizedName ?? front.bundleIdentifier ?? "App",
                    borrowedAt: now
                )
                lastObservedExternalApp = target
                currentBorrow = target
                return
            }
        }

        if let last = lastObservedExternalApp,
           let running = NSRunningApplication(processIdentifier: last.pid),
           !running.isTerminated {
            currentBorrow = BorrowedTarget(
                pid: last.pid,
                bundleIdentifier: last.bundleIdentifier,
                localizedName: last.localizedName,
                borrowedAt: now
            )
        }
    }

    /// Pure decision helper determining whether a borrowed target should receive returned focus.
    nonisolated public static func shouldReturnFocus(
        borrow: BorrowedTarget?,
        currentFrontmostPID: pid_t?,
        selfPID: pid_t,
        now: Date,
        maxAge: TimeInterval
    ) -> Bool {
        guard let borrow else { return false }
        // Only return focus if Skydive itself currently holds focus; if the user already
        // clicked into another app, honor their explicit focus choice.
        guard currentFrontmostPID == selfPID else { return false }
        let age = now.timeIntervalSince(borrow.borrowedAt)
        return age >= 0 && age <= maxAge
    }

    /// Returns focus to the borrowed application if Skydive still holds focus and the borrow is fresh.
    /// Falls back to `lastObservedExternalApp` when the user clicked Skydive's floating pill directly
    /// (bypassing `captureCurrentFrontmostIfExternal`).
    /// Returns the name of the re-activated app if focus was returned.
    @discardableResult
    public func returnFocusIfAppropriate(now: Date = Date()) -> String? {
        let borrow = currentBorrow ?? lastObservedExternalApp
        currentBorrow = nil
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let selfPID = ProcessInfo.processInfo.processIdentifier
        guard Self.shouldReturnFocus(
            borrow: borrow,
            currentFrontmostPID: frontPID,
            selfPID: selfPID,
            now: now,
            maxAge: maxBorrowAgeSeconds
        ), let target = borrow else {
            return nil
        }

        if let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated {
            app.activate(options: [])
            return target.localizedName
        }
        return nil
    }

    public func clear() {
        currentBorrow = nil
    }
}
