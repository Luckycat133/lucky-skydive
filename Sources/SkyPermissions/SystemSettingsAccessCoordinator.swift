import AppKit
import CoreGraphics
import Foundation
import LocalAuthentication
import Observation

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

        // Place the arrow cleanly in the gap between the Draggable Skydive tile and System Settings.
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
            let matchesName = ownerName == "System Settings"
                || ownerName == "System Preferences"
                || ownerName == "系统设置"
                || ownerName == "系统偏好设置"
                || ownerName == "システム設定"
                || ownerName == "시스템 설정"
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

    /// Resolves whether the live permission companion UI should render Simplified Chinese copy
    /// (respecting Skydive's `skydive.appLanguage` setting first, then macOS system language).
    public static func prefersChineseUI() -> Bool {
        if let stored = UserDefaults.standard.string(forKey: "skydive.appLanguage") {
            if stored == "zh-Hans" { return true }
            if stored == "en" || stored == "ja" || stored == "ko" { return false }
        }
        return (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("zh")
    }

    public var localizedHeadlineTitle: String {
        guard Self.prefersChineseUI() else { return headlineTitle }
        switch permission {
        case .screenRecording: return "开启录屏与系统录音"
        case .accessibility: return "开启辅助功能控制"
        case .microphone: return "开启麦克风权限"
        }
    }

    public var localizedStatusSummary: String {
        guard Self.prefersChineseUI() else { return statusSummary }
        switch stage {
        case .openingSettings:
            return "正在打开「系统设置 → 隐私与安全性」…"
        case .awaitingDragOrToggle:
            return "将下方 Skydive 拖入系统设置列表，或直接打开开关。"
        case .authentication:
            return offersTouchID
                ? "请按触控 ID 完成授权确认。"
                : "请输入管理员密码完成授权确认。"
        case .granted:
            switch permission {
            case .screenRecording: return "录屏与系统录音已开启。"
            case .accessibility: return "辅助功能控制已开启。"
            case .microphone: return "麦克风权限已开启。"
            }
        }
    }

    public var localizedSteps: [InstructionStep] {
        guard Self.prefersChineseUI() else { return steps }
        let step1Completed = stage == .authentication || stage == .granted
        let step1Active = stage == .openingSettings || stage == .awaitingDragOrToggle
        let step2Completed = stage == .granted
        let step2Active = stage == .authentication
        let step3Completed = stage == .granted
        let step3Active = stage == .granted

        let step1Title: String
        let step1Detail: String
        switch permission {
        case .screenRecording:
            step1Title = "将 Skydive 拖入「录屏与系统录音」列表"
            step1Detail = "若列表中已有 Skydive，直接打开右侧开关即可。"
        case .accessibility:
            step1Title = "将 Skydive 拖入「辅助功能」列表"
            step1Detail = "若列表中已有 Skydive，直接打开右侧开关即可。"
        case .microphone:
            step1Title = "在「麦克风」列表中开启 Skydive"
            step1Detail = "打开 Skydive 对应的开关即可启用语音对话。"
        }

        let step3Detail = permission == .screenRecording
            ? "如系统弹出「退出并重新打开」，点击后会自动回到 Skydive 继续。"
            : "确认后无需重启，Skydive 会自动继续下一步。"

        return [
            InstructionStep(id: 1, title: step1Title, detail: step1Detail, isActive: step1Active, isCompleted: step1Completed),
            InstructionStep(
                id: 2,
                title: offersTouchID ? "用触控 ID 确认修改" : "输入 Mac 密码确认",
                detail: offersTouchID ? "系统弹出验证窗口时轻触指纹即可。" : "系统弹出验证窗口时输入管理员密码。",
                isActive: step2Active,
                isCompleted: step2Completed
            ),
            InstructionStep(
                id: 3,
                title: "完成 — 自动切回 Skydive",
                detail: step3Detail,
                isActive: step3Active,
                isCompleted: step3Completed
            )
        ]
    }

    public var localizedExistingEntryRecoveryTitle: String {
        Self.prefersChineseUI() ? "已在列表里但仍然无效？" : existingEntryRecoveryTitle
    }

    public var localizedExistingEntryRecoveryMessage: String {
        Self.prefersChineseUI()
            ? "点击下方「清除旧签名记录」或在列表中选中旧项点「–」删除后，再重新拖入 Skydive。"
            : existingEntryRecoveryMessage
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

@MainActor
@Observable
public final class SystemSettingsAccessCoordinator {
    public private(set) var isPresentingGuide: Bool = false
    public private(set) var guide: PermissionSidebarGuide = PermissionSidebarGuide()
    public private(set) var settingsFrame: CGRect?
    public private(set) var dockGeometry: SystemSettingsDockGeometry?
    public private(set) var isSystemSettingsRunning: Bool = false
    public private(set) var draggableTileMidYFromTop: CGFloat = 144

    public var currentSnapshot: PermissionSnapshot {
        manager?.snapshot ?? PermissionSnapshot()
    }

    @ObservationIgnored public let rowRegistry = PermissionRowSourceRegistry()

    private weak var manager: PermissionManager?
    private var monitorTask: Task<Void, Never>?
    private var autoAdvanceTask: Task<Void, Never>?
    private var accessoryWindow: SystemSettingsAccessoryWindow?
    private var arrowWindow: PermissionGuideArrowWindow?
    private var suspendedWindows: [NSWindow] = []
    private var launchGraceDeadline: Date?
    private var recentDropDeadline: Date?
    private var isTransitioningIn: Bool = false
    private var activeTransitionSourceKind: SkydivePermissionKind?
    @ObservationIgnored private let transitionController = SystemSettingsAccessoryTransitionController()
    @ObservationIgnored private var workspaceObserver: NSObjectProtocol?

    public static let pendingResumeDefaultsKey = "skydive.pendingPermissionGuideAfterRestart"

    public init() {}

    /// Resumes the guided System Settings companion after macOS forces `Quit & Reopen`
    /// upon granting Screen Recording, seamlessly advancing to the next missing core permission.
    @discardableResult
    public func resumeGuideAfterRestartIfNeeded(manager: PermissionManager) -> Bool {
        guard UserDefaults.standard.bool(forKey: Self.pendingResumeDefaultsKey) else { return false }
        manager.refresh()
        if let nextMissing = manager.snapshot.nextMissingCorePermission {
            manager.openGuidedApproval(for: nextMissing)
            return true
        }
        UserDefaults.standard.removeObject(forKey: Self.pendingResumeDefaultsKey)
        return false
    }

    /// Uses Apple's `/usr/bin/tccutil reset` to clear any stale ad-hoc `cdhash` entry for
    /// Skydive's own bundle ID so the next drag-and-drop writes the persistent certificate requirement.
    public func resetStaleTCCEntryForCurrentPermission() {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }
        let service: String
        switch guide.permission {
        case .screenRecording: service = "ScreenCapture"
        case .accessibility: service = "Accessibility"
        case .microphone: service = "Microphone"
        }
        let targetKind = guide.permission
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, bundleID]
            try? process.run()
            process.waitUntilExit()
            await MainActor.run { [weak self] in
                self?.manager?.refresh()
                self?.manager?.openSystemSettings(for: targetKind)
                self?.activateSystemSettings()
            }
        }
    }

    public func updateDraggableTileMidY(_ midYFromTop: CGFloat) {
        guard midYFromTop.isFinite, midYFromTop > 20 else { return }
        guard abs(draggableTileMidYFromTop - midYFromTop) > 0.5 else { return }
        draggableTileMidYFromTop = midYFromTop
        if isPresentingGuide {
            updateLayoutAndWindows(settingsWin: settingsFrame)
        }
    }

    public func beginGuide(for kind: SkydivePermissionKind, manager: PermissionManager) {
        self.manager = manager
        autoAdvanceTask?.cancel()
        autoAdvanceTask = nil
        transitionController.cancel()
        isTransitioningIn = false
        activeTransitionSourceKind = kind
        launchGraceDeadline = Date().addingTimeInterval(1.5)

        let sourceRowFrame = rowRegistry.frame(for: kind)
        let initialGranted = manager.snapshot.isGranted(kind)
        let settingsWin = SystemSettingsApp.frontmostSettingsWindowFrame()
        let hasAuth = SystemSettingsApp.hasAuthenticationWindow()

        var nextGuide = PermissionSidebarGuide(
            permission: kind,
            stage: .openingSettings,
            offersTouchID: SystemSettingsApp.offersTouchID(),
            showsExistingEntryRecovery: guide.showsExistingEntryRecovery,
            isDraggingApplication: false,
            recoveryMode: guide.recoveryMode
        )
        nextGuide.update(
            isGranted: initialGranted,
            settingsWindowVisible: settingsWin != nil,
            hasAuthenticationWindow: hasAuth
        )

        guide = nextGuide
        isPresentingGuide = true
        manager.activeGuidePermission = kind
        UserDefaults.standard.set(true, forKey: Self.pendingResumeDefaultsKey)

        ensureWindowsCreated()
        suspendBlockingWindows()

        if let accessoryWindow,
           let sourceRowFrame,
           !accessoryWindow.isVisible,
           !transitionController.shouldReduceMotion {
            let geometry = computeDockGeometry(for: accessoryWindow, settingsWin: settingsWin)
            settingsFrame = settingsWin
            dockGeometry = geometry
            accessoryWindow.setFrame(geometry.accessoryFrame, display: false)
            isTransitioningIn = true

            transitionController.animateForward(
                for: kind,
                from: sourceRowFrame,
                to: geometry.accessoryFrame
            ) { [weak self] in
                guard let self else { return }
                self.isTransitioningIn = false
                guard self.isPresentingGuide else { return }
                let latestSettings = SystemSettingsApp.frontmostSettingsWindowFrame()
                let latestAuth = SystemSettingsApp.hasAuthenticationWindow()
                let landingFrame = self.dockGeometry?.accessoryFrame ?? geometry.accessoryFrame
                self.accessoryWindow?.revealFromTransition(frame: landingFrame)
                self.updateLayoutAndWindows(settingsWin: latestSettings, hasAuthWindow: latestAuth)
            }
        } else {
            updateLayoutAndWindows(settingsWin: settingsWin, hasAuthWindow: hasAuth)
        }

        startMonitoring()
        activateSystemSettings()

        // Yield activation and bring System Settings cleanly to the front beside the companion panel.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, self.isPresentingGuide else { return }
            self.activateSystemSettings()
            self.updateLayoutAndWindows(
                settingsWin: SystemSettingsApp.frontmostSettingsWindowFrame(),
                hasAuthWindow: SystemSettingsApp.hasAuthenticationWindow()
            )
            try? await Task.sleep(for: .milliseconds(320))
            guard self.isPresentingGuide else { return }
            self.activateSystemSettings()
            self.updateLayoutAndWindows(
                settingsWin: SystemSettingsApp.frontmostSettingsWindowFrame(),
                hasAuthWindow: SystemSettingsApp.hasAuthenticationWindow()
            )
        }
    }

    public func switchPermission(to kind: SkydivePermissionKind) {
        autoAdvanceTask?.cancel()
        autoAdvanceTask = nil
        if isTransitioningIn {
            transitionController.cancel()
            isTransitioningIn = false
        }
        activeTransitionSourceKind = kind
        launchGraceDeadline = Date().addingTimeInterval(1.5)

        manager?.openSystemSettings(for: kind)
        activateSystemSettings()

        let settingsWin = SystemSettingsApp.frontmostSettingsWindowFrame()
        let hasAuth = SystemSettingsApp.hasAuthenticationWindow()
        let isGranted = manager?.snapshot.isGranted(kind) ?? false

        var switched = PermissionSidebarGuide(
            permission: kind,
            stage: settingsWin != nil ? .awaitingDragOrToggle : .openingSettings,
            offersTouchID: SystemSettingsApp.offersTouchID(),
            showsExistingEntryRecovery: guide.showsExistingEntryRecovery,
            isDraggingApplication: false,
            recoveryMode: guide.recoveryMode
        )
        switched.update(
            isGranted: isGranted,
            settingsWindowVisible: settingsWin != nil,
            hasAuthenticationWindow: hasAuth
        )
        guide = switched
        manager?.activeGuidePermission = kind

        ensureWindowsCreated()
        updateLayoutAndWindows(settingsWin: settingsWin, hasAuthWindow: hasAuth)
    }

    public func setDraggingApplication(_ isDragging: Bool) {
        guide.isDraggingApplication = isDragging
        if isDragging {
            // Gently fade (NEVER orderOut the NSDraggingSource host window!) and hide the arrow
            // so the user has an unobstructed view of System Settings while dragging.
            arrowWindow?.orderOut(nil)
            accessoryWindow?.animator().alphaValue = 0.28
        } else {
            accessoryWindow?.animator().alphaValue = 1.0
            recentDropDeadline = Date().addingTimeInterval(5.5)
            tick()
        }
    }

    public func toggleExistingEntryRecovery() {
        guide.showsExistingEntryRecovery.toggle()
        guide.recoveryMode = guide.showsExistingEntryRecovery ? .existingEntry : nil
        updateLayoutAndWindows(settingsWin: settingsFrame)
    }

    public func revealApplicationInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public func focusSystemSettings() {
        launchGraceDeadline = Date().addingTimeInterval(1.5)
        manager?.openSystemSettings(for: guide.permission)
        activateSystemSettings()
        updateLayoutAndWindows(
            settingsWin: SystemSettingsApp.frontmostSettingsWindowFrame(),
            hasAuthWindow: SystemSettingsApp.hasAuthenticationWindow()
        )
    }

    public func dismissGuide(reactivateSkydive: Bool = false) {
        let dismissKind = guide.permission
        let departingAccessoryFrame: CGRect? = {
            if let midAirFrame = transitionController.currentOverlayFrame {
                return midAirFrame
            }
            if let accessoryWindow, accessoryWindow.isVisible {
                return accessoryWindow.frame
            }
            return dockGeometry?.accessoryFrame
        }()
        let returnRowFrame = rowRegistry.frame(for: dismissKind)
            ?? activeTransitionSourceKind.flatMap { rowRegistry.frame(for: $0) }

        monitorTask?.cancel()
        monitorTask = nil
        autoAdvanceTask?.cancel()
        autoAdvanceTask = nil
        transitionController.cancel()
        isTransitioningIn = false
        launchGraceDeadline = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }

        arrowWindow?.orderOut(nil)
        accessoryWindow?.orderOut(nil)
        restoreSuspendedWindows()

        isPresentingGuide = false
        guide.isDraggingApplication = false
        activeTransitionSourceKind = nil
        manager?.activeGuidePermission = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingResumeDefaultsKey)

        if reactivateSkydive {
            NSApplication.shared.activate()
            if let departingAccessoryFrame,
               let returnRowFrame,
               !transitionController.shouldReduceMotion {
                transitionController.animateReverse(
                    for: dismissKind,
                    from: departingAccessoryFrame,
                    to: returnRowFrame
                ) {}
            }
        }
    }

    private func activateSystemSettings() {
        if let app = SystemSettingsApp.runningApplication() {
            NSApplication.shared.yieldActivation(to: app)
            app.activate()
        }
    }

    private func suspendBlockingWindows() {
        for win in NSApplication.shared.windows {
            guard win.isVisible,
                  win !== accessoryWindow,
                  win !== arrowWindow,
                  win.level == .normal else { continue }
            if !suspendedWindows.contains(where: { $0 === win }) {
                suspendedWindows.append(win)
            }
            win.orderOut(nil)
        }
    }

    private func restoreSuspendedWindows() {
        let toRestore = suspendedWindows
        suspendedWindows.removeAll()
        for win in toRestore {
            win.orderFront(nil)
        }
    }

    private func startMonitoring() {
        if workspaceObserver == nil {
            workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.tick()
                }
            }
        }

        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
    }

    private func tick() {
        guard isPresentingGuide else { return }

        manager?.refresh()
        isSystemSettingsRunning = SystemSettingsApp.runningApplication() != nil
        let settingsWin = SystemSettingsApp.frontmostSettingsWindowFrame()
        let hasAuth = SystemSettingsApp.hasAuthenticationWindow()
        let isGranted = manager?.snapshot.isGranted(guide.permission) ?? false
        let waitingAfterDrop = recentDropDeadline.map { Date() < $0 } ?? false
        if isGranted {
            recentDropDeadline = nil
        }

        var updated = guide
        updated.offersTouchID = SystemSettingsApp.offersTouchID()
        updated.update(
            isGranted: isGranted,
            settingsWindowVisible: settingsWin != nil,
            hasAuthenticationWindow: hasAuth || (waitingAfterDrop && !updated.isDraggingApplication)
        )
        guide = updated

        updateLayoutAndWindows(settingsWin: settingsWin, hasAuthWindow: hasAuth)

        if updated.stage == .granted, autoAdvanceTask == nil {
            let completedPermission = updated.permission
            autoAdvanceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1100))
                guard !Task.isCancelled, let self, self.isPresentingGuide else { return }
                self.manager?.refresh()
                let snapshot = self.currentSnapshot
                if let next = PermissionSidebarGuide.nextCorePermission(after: completedPermission, snapshot: snapshot) {
                    self.switchPermission(to: next)
                } else {
                    self.dismissGuide(reactivateSkydive: true)
                }
            }
        } else if updated.stage != .granted, autoAdvanceTask != nil {
            autoAdvanceTask?.cancel()
            autoAdvanceTask = nil
        }
    }

    private func ensureWindowsCreated() {
        if accessoryWindow == nil {
            accessoryWindow = SystemSettingsAccessoryWindow(coordinator: self)
        }
        if arrowWindow == nil {
            arrowWindow = PermissionGuideArrowWindow(coordinator: self)
        }
    }

    private func updateLayoutAndWindows(settingsWin: CGRect?, hasAuthWindow: Bool? = nil) {
        settingsFrame = settingsWin

        guard let accessoryWindow else { return }
        let resolvedAuth = hasAuthWindow ?? SystemSettingsApp.hasAuthenticationWindow()
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if frontmostBundleID == SystemSettingsApp.bundleIdentifier {
            launchGraceDeadline = nil
        }
        let inGracePeriod = launchGraceDeadline.map { Date() < $0 } ?? false
        let shouldPresent = SystemSettingsApp.isSettingsContextActive(
            frontmostBundleID: frontmostBundleID,
            hasAuthWindow: resolvedAuth
        ) || inGracePeriod

        guard shouldPresent else {
            if accessoryWindow.isVisible {
                accessoryWindow.orderOut(nil)
            }
            if let arrowWindow, arrowWindow.isVisible {
                arrowWindow.orderOut(nil)
            }
            return
        }

        let geometry = computeDockGeometry(for: accessoryWindow, settingsWin: settingsWin)
        dockGeometry = geometry

        if isTransitioningIn {
            transitionController.updateDestinationFrame(geometry.accessoryFrame)
            accessoryWindow.setFrame(geometry.accessoryFrame, display: false)
            return
        }

        // Yield window level below macOS Touch ID / SecurityAgent auth sheets so the companion
        // never obscures the system authentication prompt.
        let desiredLevel: NSWindow.Level = resolvedAuth ? .normal : .floating
        if accessoryWindow.level != desiredLevel {
            accessoryWindow.level = desiredLevel
        }

        let movedFrame = accessoryWindow.frame != geometry.accessoryFrame
        if movedFrame {
            accessoryWindow.setFrame(geometry.accessoryFrame, display: true, animate: false)
        }
        if !accessoryWindow.isVisible {
            accessoryWindow.alphaValue = guide.isDraggingApplication ? 0.28 : 1.0
            accessoryWindow.orderFrontRegardless()
        }

        if let arrowWindow {
            arrowWindow.level = desiredLevel
            arrowWindow.setFrame(geometry.arrowFrame, display: true)
            let showArrow = guide.stage != .granted
                && settingsWin != nil
                && !guide.isDraggingApplication
                && !resolvedAuth
            if showArrow {
                if !arrowWindow.isVisible {
                    arrowWindow.orderFrontRegardless()
                }
            } else if arrowWindow.isVisible {
                arrowWindow.orderOut(nil)
            }
        }
    }

    private func computeDockGeometry(
        for accessoryWindow: SystemSettingsAccessoryWindow,
        settingsWin: CGRect?
    ) -> SystemSettingsDockGeometry {
        let accessorySize = accessoryWindow.preferredPanelSize()
        let visibleFrame = SystemSettingsApp.bestVisibleScreenFrame(for: settingsWin)

        let fallbackSettingsFrame = CGRect(
            x: visibleFrame.midX - 360,
            y: visibleFrame.midY - 260,
            width: 720,
            height: 520
        )
        let anchorFrame = settingsWin ?? fallbackSettingsFrame
        return SystemSettingsApp.dockedLayout(
            settingsFrame: anchorFrame,
            accessorySize: accessorySize,
            visibleScreenFrame: visibleFrame,
            draggableTileMidYFromTop: draggableTileMidYFromTop
        )
    }
}

private extension CGRect {
    var area: CGFloat {
        guard !isNull && !isEmpty else { return 0 }
        return width * height
    }
}
