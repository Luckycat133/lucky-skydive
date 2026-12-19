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
    /// Maximum age for returning borrowed focus so stale targets from hours ago are never resurrected.
    public var maxBorrowAgeSeconds: TimeInterval = 300

    public init() {}

    /// Snapshots the currently frontmost non-Skydive application before showing/activating Composer.
    public func captureCurrentFrontmostIfExternal(now: Date = Date()) {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let selfBundle = Bundle.main.bundleIdentifier
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier ||
            (selfBundle != nil && front.bundleIdentifier == selfBundle) {
            return
        }
        guard front.activationPolicy == .regular else { return }
        currentBorrow = BorrowedTarget(
            pid: front.processIdentifier,
            bundleIdentifier: front.bundleIdentifier,
            localizedName: front.localizedName ?? front.bundleIdentifier ?? "App",
            borrowedAt: now
        )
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
    /// Returns the name of the re-activated app if focus was returned.
    @discardableResult
    public func returnFocusIfAppropriate(now: Date = Date()) -> String? {
        let borrow = currentBorrow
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
