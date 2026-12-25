import AppKit
import CoreGraphics
import Foundation
import LocalAuthentication

public enum SystemSettingsDockSide: String, Equatable, Sendable {
    case right
    case left
}

public struct SystemSettingsDockGeometry: Equatable, Sendable {
    public var accessoryFrame: CGRect
    public var arrowFrame: CGRect
    public var dockSide: SystemSettingsDockSide

    public init(accessoryFrame: CGRect, arrowFrame: CGRect, dockSide: SystemSettingsDockSide) {
        self.accessoryFrame = accessoryFrame
        self.arrowFrame = arrowFrame
        self.dockSide = dockSide
    }
}

public enum SystemSettingsApp {
    public static let bundleIdentifier = "com.apple.systempreferences"

    public static let authenticationWindowOwners: Set<String> = [
        "SecurityAgent",
        "CoreServicesUIAgent",
        "LocalAuthentication"
    ]

    public static func isSettingsContextActive(
        frontmostBundleID: String?,
        skydiveBundleID: String? = Bundle.main.bundleIdentifier,
        hasAuthWindow: Bool
    ) -> Bool {
        if hasAuthWindow { return true }
        guard let frontmostBundleID, !frontmostBundleID.isEmpty else { return false }
        if frontmostBundleID == bundleIdentifier { return true }
        if let skydiveBundleID, !skydiveBundleID.isEmpty, frontmostBundleID == skydiveBundleID {
            return true
        }
        if frontmostBundleID == "com.apple.SecurityAgent"
            || frontmostBundleID == "com.apple.LocalAuthentication.UIAgent"
            || frontmostBundleID == "com.apple.CoreServicesUIAgent" {
            return true
        }
        return false
    }

    public static func isAuthenticationWindowCandidate(
        ownerName: String,
        layer: Int,
        bounds: CGRect,
        alpha: Double,
        isSystemSettingsRunning: Bool
    ) -> Bool {
        guard isSystemSettingsRunning else { return false }
        guard !ownerName.isEmpty, layer >= 0, alpha > 0.01 else { return false }
        let matchesOwner = authenticationWindowOwners.contains(ownerName)
            || ownerName.localizedCaseInsensitiveContains("SecurityAgent")
            || ownerName.localizedCaseInsensitiveContains("LocalAuthentication")
            || ownerName.localizedCaseInsensitiveContains("CoreServicesUIAgent")
        guard matchesOwner else { return false }
        return bounds.width >= 200 && bounds.width <= 900 && bounds.height >= 100 && bounds.height <= 700
    }

    public static func offersTouchID() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    /// Converts CoreGraphics window bounds (top-left origin on primary display) into AppKit screen coordinates (bottom-left origin).
    public static func cgWindowBoundsToAppKit(_ cgBounds: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let appKitY = primaryScreenHeight - cgBounds.origin.y - cgBounds.size.height
        return CGRect(x: cgBounds.origin.x, y: appKitY, width: cgBounds.width, height: cgBounds.height)
    }

    /// Computes the docked accessory frame adjacent to System Settings (right side preferred, flipping left if constrained, clamped inside `visibleScreenFrame`).
    public static func dockedAccessoryFrame(
        settingsFrame: CGRect,
        accessorySize: CGSize,
        visibleScreenFrame: CGRect,
        gap: CGFloat = 14
    ) -> CGRect {
        dockedLayout(
            settingsFrame: settingsFrame,
            accessorySize: accessorySize,
            visibleScreenFrame: visibleScreenFrame,
            gap: gap
        ).accessoryFrame
    }

    /// Computes both the docked accessory panel frame and the pointing arrow overlay frame.
    public static func dockedLayout(
        settingsFrame: CGRect,
        accessorySize: CGSize,
        visibleScreenFrame: CGRect,
        gap: CGFloat = 14,
        draggableTileMidYFromTop: CGFloat = 144
    ) -> SystemSettingsDockGeometry {
        let rightCandidateX = settingsFrame.maxX + gap
        let leftCandidateX = settingsFrame.minX - gap - accessorySize.width

        let dockSide: SystemSettingsDockSide
        let rawX: CGFloat

        if rightCandidateX + accessorySize.width <= visibleScreenFrame.maxX {
            dockSide = .right
            rawX = rightCandidateX
        } else if leftCandidateX >= visibleScreenFrame.minX {
            dockSide = .left
            rawX = leftCandidateX
        } else {
            let rightSpace = visibleScreenFrame.maxX - settingsFrame.maxX
            let leftSpace = settingsFrame.minX - visibleScreenFrame.minX
            if rightSpace >= leftSpace {
                dockSide = .right
                rawX = rightCandidateX
            } else {
                dockSide = .left
                rawX = leftCandidateX
            }
        }

        let minX = visibleScreenFrame.minX
        let maxX = max(visibleScreenFrame.minX, visibleScreenFrame.maxX - accessorySize.width)
        let clampedX = min(max(rawX, minX), maxX)

        let rawY = settingsFrame.maxY - accessorySize.height
        let minY = visibleScreenFrame.minY
        let maxY = max(visibleScreenFrame.minY, visibleScreenFrame.maxY - accessorySize.height)
        let clampedY = min(max(rawY, minY), maxY)

        let accessoryFrame = CGRect(
            x: clampedX,
            y: clampedY,
            width: accessorySize.width,
            height: accessorySize.height
        )

        let arrowSize = CGSize(width: 44, height: 36)
        let tileCenterY = min(
            max(accessoryFrame.maxY - draggableTileMidYFromTop, accessoryFrame.minY + 36),
            accessoryFrame.maxY - 36
        )
        let arrowX: CGFloat
        switch dockSide {
        case .right:
            arrowX = accessoryFrame.minX - arrowSize.width + 6
        case .left:
            arrowX = accessoryFrame.maxX - 6
        }
        let arrowFrame = CGRect(
            x: min(max(arrowX, visibleScreenFrame.minX), max(visibleScreenFrame.minX, visibleScreenFrame.maxX - arrowSize.width)),
            y: tileCenterY - arrowSize.height * 0.5,
            width: arrowSize.width,
            height: arrowSize.height
        )

        return SystemSettingsDockGeometry(
            accessoryFrame: accessoryFrame,
            arrowFrame: arrowFrame,
            dockSide: dockSide
        )
    }

    @MainActor
    public static func runningApplication() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
    }

    @MainActor
    public static func bestVisibleScreenFrame(for settingsFrame: CGRect?) -> CGRect {
        let screens = NSScreen.screens
        if let settingsFrame, !screens.isEmpty {
            let center = CGPoint(x: settingsFrame.midX, y: settingsFrame.midY)
            if let containing = screens.first(where: { $0.frame.contains(center) }) {
                return containing.visibleFrame
            }
            if let intersecting = screens.max(by: {
                $0.frame.intersection(settingsFrame).area < $1.frame.intersection(settingsFrame).area
            }), !intersecting.frame.intersection(settingsFrame).isEmpty {
                return intersecting.visibleFrame
            }
        }
        return NSScreen.main?.visibleFrame
            ?? screens.first?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    @MainActor
    public static func frontmostSettingsWindowFrame() -> CGRect? {
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        let primaryScreenHeight = NSScreen.screens.first?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 900
        let settingsPID = runningApplication()?.processIdentifier

        for info in windowList {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0 else { continue }

            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let matchesPID = settingsPID != nil && ownerPID == settingsPID
            let matchesName = ownerName == "System Settings" || ownerName == "System Preferences"
            guard matchesPID || matchesName else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict),
                  cgBounds.width >= 300,
                  cgBounds.height >= 250 else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            return cgWindowBoundsToAppKit(cgBounds, primaryScreenHeight: primaryScreenHeight)
        }

        return nil
    }

    @MainActor
    public static func hasAuthenticationWindow() -> Bool {
        let settingsRunning = runningApplication() != nil
        guard settingsRunning else { return false }
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        for info in windowList {
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            if isAuthenticationWindowCandidate(
                ownerName: ownerName,
                layer: layer,
                bounds: cgBounds,
                alpha: alpha,
                isSystemSettingsRunning: settingsRunning
            ) {
                return true
            }
        }

        return false
    }
}

private extension CGRect {
    var area: CGFloat {
        guard !isNull && !isEmpty else { return 0 }
        return width * height
    }
}

public struct PermissionSidebarGuide: Equatable, Sendable {
    public enum Stage: String, Equatable, Sendable, CaseIterable {
        case openingSettings
        case awaitingDragOrToggle
        case authentication
        case granted
    }

    public enum Recovery: String, Equatable, Sendable {
        case existingEntry
    }

    public struct InstructionStep: Identifiable, Equatable, Sendable {
        public let id: Int
        public let title: String
        public let detail: String
        public let isActive: Bool
        public let isCompleted: Bool

        public init(id: Int, title: String, detail: String, isActive: Bool, isCompleted: Bool) {
            self.id = id
            self.title = title
            self.detail = detail
            self.isActive = isActive
            self.isCompleted = isCompleted
        }
    }

    public var permission: SkydivePermissionKind
    public var stage: Stage
    public var offersTouchID: Bool
    public var showsExistingEntryRecovery: Bool
    public var isDraggingApplication: Bool
    public var recoveryMode: Recovery?

    public static func prefersChineseUI() -> Bool {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
    }

    public init(
        permission: SkydivePermissionKind = .screenRecording,
        stage: Stage = .openingSettings,
        offersTouchID: Bool = true,
        showsExistingEntryRecovery: Bool = false,
        isDraggingApplication: Bool = false,
        recoveryMode: Recovery? = nil
    ) {
        self.permission = permission
        self.stage = stage
        self.offersTouchID = offersTouchID
        self.showsExistingEntryRecovery = showsExistingEntryRecovery
        self.isDraggingApplication = isDraggingApplication
        self.recoveryMode = recoveryMode
    }

    public mutating func update(
        isGranted: Bool,
        settingsWindowVisible: Bool,
        hasAuthenticationWindow: Bool
    ) {
        if isGranted {
            stage = .granted
        } else if hasAuthenticationWindow {
            stage = .authentication
        } else if settingsWindowVisible || stage != .openingSettings {
            stage = .awaitingDragOrToggle
        } else {
            stage = .openingSettings
        }
    }

    public var headlineTitle: String {
        switch permission {
        case .screenRecording: return "Allow Screen Recording"
        case .accessibility: return "Allow Accessibility"
        case .microphone: return "Allow Microphone"
        }
    }

    public var statusSummary: String {
        switch stage {
        case .openingSettings:
            return "Opening Privacy & Security in System Settings…"
        case .awaitingDragOrToggle:
            return "Drag Skydive into the list or toggle it ON."
        case .authentication:
            return offersTouchID
                ? "Approve with Touch ID to finish enabling Skydive."
                : "Enter your Mac password to finish enabling Skydive."
        case .granted:
            return "\(permission.title) is enabled."
        }
    }

    public var authenticationTitle: String {
        offersTouchID ? "Confirm with Touch ID" : "Enter your Mac password"
    }

    public var authenticationDetail: String {
        offersTouchID
            ? "Touch the sensor when macOS asks to modify privacy settings."
            : "Type your administrator password when macOS prompts."
    }

    public var existingEntryRecoveryTitle: String {
        "Already listed but still blocked?"
    }

    public var existingEntryRecoveryMessage: String {
        "Select the old Skydive row, click – to clear the previous signature, then drag Skydive in again."
    }

    public var localizedExistingEntryRecoveryTitle: String {
        Self.prefersChineseUI() ? "已列出但仍被阻止？" : existingEntryRecoveryTitle
    }

    public var localizedExistingEntryRecoveryMessage: String {
        Self.prefersChineseUI()
            ? "选中旧的 Skydive 条目，点击 – 清除之前的签名，然后重新拖入 Skydive。"
            : existingEntryRecoveryMessage
    }

    public var localizedHeadlineTitle: String {
        if Self.prefersChineseUI() {
            switch stage {
            case .openingSettings: return "正在打开系统设置"
            case .awaitingDragOrToggle: return "授权 \(permission.title)"
            case .authentication: return "确认 \(permission.title)"
            case .granted: return "\(permission.title) 已授权"
            }
        }
        switch stage {
        case .openingSettings: return "Opening System Settings"
        case .awaitingDragOrToggle: return "Enable \(permission.title)"
        case .authentication: return "Confirm \(permission.title)"
        case .granted: return "\(permission.title) Enabled"
        }
    }

    public var localizedStatusSummary: String {
        if Self.prefersChineseUI() {
            switch stage {
            case .openingSettings:
                return "正在打开系统设置中的「隐私与安全性」…"
            case .awaitingDragOrToggle:
                return "将 Skydive 拖入列表，或打开开关。"
            case .authentication:
                return offersTouchID
                    ? "使用触控 ID 完成授权。"
                    : "输入 Mac 密码完成授权。"
            case .granted:
                return "\(permission.title) 已启用。"
            }
        }
        return statusSummary
    }

    public var localizedSteps: [InstructionStep] {
        if !Self.prefersChineseUI() {
            return steps
        }
        let step1Completed = stage == .authentication || stage == .granted
        let step1Active = stage == .openingSettings || stage == .awaitingDragOrToggle
        let step2Completed = stage == .granted
        let step2Active = stage == .authentication
        let step3Completed = stage == .granted
        let step3Active = stage == .granted

        return [
            InstructionStep(
                id: 1,
                title: "将 Skydive 拖入系统设置",
                detail: "如果已在列表中，直接打开开关。",
                isActive: step1Active,
                isCompleted: step1Completed
            ),
            InstructionStep(
                id: 2,
                title: offersTouchID ? "使用触控 ID 确认" : "输入 Mac 密码",
                detail: offersTouchID
                    ? "系统提示修改隐私设置时轻触传感器。"
                    : "系统提示时输入管理员密码。",
                isActive: step2Active,
                isCompleted: step2Completed
            ),
            InstructionStep(
                id: 3,
                title: "完成 — Skydive 自动恢复",
                detail: "确认授权后无需重启。",
                isActive: step3Active,
                isCompleted: step3Completed
            )
        ]
    }

    public var steps: [InstructionStep] {
        let step1Completed = stage == .authentication || stage == .granted
        let step1Active = stage == .openingSettings || stage == .awaitingDragOrToggle
        let step2Completed = stage == .granted
        let step2Active = stage == .authentication
        let step3Completed = stage == .granted
        let step3Active = stage == .granted

        return [
            InstructionStep(
                id: 1,
                title: "Drag Skydive into System Settings",
                detail: "Or switch Skydive ON if it already appears in the list.",
                isActive: step1Active,
                isCompleted: step1Completed
            ),
            InstructionStep(
                id: 2,
                title: authenticationTitle,
                detail: authenticationDetail,
                isActive: step2Active,
                isCompleted: step2Completed
            ),
            InstructionStep(
                id: 3,
                title: "Done — Skydive resumes automatically",
                detail: "No restart needed once macOS confirms access.",
                isActive: step3Active,
                isCompleted: step3Completed
            )
        ]
    }

    public static func nextCorePermission(
        after current: SkydivePermissionKind,
        snapshot: PermissionSnapshot
    ) -> SkydivePermissionKind? {
        let corePermissions: [SkydivePermissionKind] = [.screenRecording, .accessibility]
        for candidate in corePermissions where candidate != current {
            if !snapshot.isGranted(candidate) {
                return candidate
            }
        }
        return nil
    }
}
