import AppKit
import ApplicationServices
import Foundation

// MARK: - SkydiveWindowPin & WindowPinResolver

/// Represents a pinned target window (`CGWindowID` + app/title/bounds metadata) for focused capture
/// and live bounds tracking while excluding Skydive's own HUD.
public struct SkydiveWindowPin: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: CGWindowID { windowID }

    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let ownerName: String
    public let ownerBundleIdentifier: String?
    public let windowTitle: String
    public let bounds: CGRect
    public let pinnedAt: Date

    public init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        ownerBundleIdentifier: String? = nil,
        windowTitle: String,
        bounds: CGRect,
        pinnedAt: Date = Date()
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.ownerBundleIdentifier = ownerBundleIdentifier
        self.windowTitle = windowTitle
        self.bounds = bounds
        self.pinnedAt = pinnedAt
    }

    /// Returns an updated pin carrying refreshed live screen bounds (and optional updated title).
    public func updating(bounds newBounds: CGRect, windowTitle newTitle: String? = nil) -> SkydiveWindowPin {
        SkydiveWindowPin(
            windowID: windowID,
            ownerPID: ownerPID,
            ownerName: ownerName,
            ownerBundleIdentifier: ownerBundleIdentifier,
            windowTitle: newTitle ?? windowTitle,
            bounds: newBounds,
            pinnedAt: pinnedAt
        )
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(windowID)
        hasher.combine(ownerPID)
        hasher.combine(ownerName)
        hasher.combine(ownerBundleIdentifier)
        hasher.combine(windowTitle)
        hasher.combine(bounds.origin.x)
        hasher.combine(bounds.origin.y)
        hasher.combine(bounds.size.width)
        hasher.combine(bounds.size.height)
        hasher.combine(pinnedAt)
    }
}

/// Resolves live window bounds and discovers pinnable on-screen windows via `CGWindowListCopyWindowInfo`
/// (which requires no extra Accessibility or Screen Recording permissions for bounds queries).
public enum WindowPinResolver {
    /// Resolves the current on-screen bounds (CoreGraphics global coordinates, top-left origin)
    /// for a pinned window, or `nil` if the window has closed or is no longer on-screen.
    public static func resolveLiveBounds(for pin: SkydiveWindowPin) -> CGRect? {
        resolveLiveBounds(windowID: pin.windowID)
    }

    /// Resolves the current on-screen bounds for `windowID`, or `nil` if closed/off-screen.
    public static func resolveLiveBounds(windowID: CGWindowID) -> CGRect? {
        guard windowID != kCGNullWindowID else { return nil }
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionIncludingWindow],
            windowID
        ) as? [[String: Any]] else {
            return nil
        }
        return parseBounds(from: infoList, matchingWindowID: windowID)
    }

    /// Pure, testable parser extracting bounds for `windowID` from a `CGWindowListCopyWindowInfo` list.
    public static func parseBounds(
        from windowInfoList: [[String: Any]],
        matchingWindowID windowID: CGWindowID
    ) -> CGRect? {
        for entry in windowInfoList {
            guard let num = entry[kCGWindowNumber as String] as? NSNumber,
                  CGWindowID(num.uint32Value) == windowID else {
                continue
            }
            if let onScreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !onScreen {
                return nil
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                return nil
            }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width > 1, rect.height > 1 else {
                return nil
            }
            return rect
        }
        return nil
    }

    /// Lists normal-layer on-screen windows eligible for pinning, excluding Skydive's own HUD by default.
    public static func listPinnableWindows(
        excludingOwnProcess: Bool = true,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [SkydiveWindowPin] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        let parsed = parsePinnableWindows(from: infoList, excludingOwnProcess: excludingOwnProcess, ownPID: ownPID)
        // Exclude background/accessory overlay windows (e.g., transparent CUA/HUD overlays at layer 0)
        // so single-window capture always targets real user application windows.
        return parsed.filter { pin in
            guard let app = NSRunningApplication(processIdentifier: pin.ownerPID) else { return false }
            return app.activationPolicy == .regular
        }
    }

    /// Pure, testable parser converting raw `CGWindowListCopyWindowInfo` dictionaries into `[SkydiveWindowPin]`.
    public static func parsePinnableWindows(
        from windowInfoList: [[String: Any]],
        excludingOwnProcess: Bool = true,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        now: Date = Date()
    ) -> [SkydiveWindowPin] {
        var results: [SkydiveWindowPin] = []
        var bundleIDCache: [pid_t: String?] = [:]
        for entry in windowInfoList {
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0 else {
                continue
            }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.int32Value)
            if excludingOwnProcess && pid == ownPID {
                continue
            }
            guard let idNum = entry[kCGWindowNumber as String] as? NSNumber else { continue }
            let windowID = CGWindowID(idNum.uint32Value)
            guard windowID != kCGNullWindowID else { continue }
            if let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                continue
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else { continue }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width >= 60, rect.height >= 40 else {
                continue
            }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? "Unknown"
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            let bundleID: String?
            if let cached = bundleIDCache[pid] {
                bundleID = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                bundleIDCache[pid] = resolved
                bundleID = resolved
            }
            results.append(SkydiveWindowPin(
                windowID: windowID,
                ownerPID: pid,
                ownerName: ownerName,
                ownerBundleIdentifier: bundleID,
                windowTitle: title,
                bounds: rect,
                pinnedAt: now
            ))
        }
        return results
    }

    /// Pins the frontmost eligible window (excluding Skydive's own HUD by default).
    public static func pinFrontmostWindow(
        excludingOwnProcess: Bool = true,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> SkydiveWindowPin? {
        let windows = listPinnableWindows(excludingOwnProcess: excludingOwnProcess, ownPID: ownPID)
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           (!excludingOwnProcess || frontPID != ownPID),
           let frontWin = windows.first(where: { $0.ownerPID == frontPID }) {
            return frontWin
        }
        return windows.first
    }
}

/// Captures, prunes, flattens, and formats the macOS Accessibility tree for model context.
/// Mirrors Skydive's `ComputerUseCore.UIElementTreeTransformation` pipeline.
