import AppKit
import CoreGraphics
import Foundation
import Observation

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
    private var activationTask: Task<Void, Never>?
    private var tccResetTask: Task<Void, Never>?
    private var accessoryWindow: SystemSettingsAccessoryWindow?
    private var arrowWindow: PermissionGuideArrowWindow?
    private var suspendedWindows: [NSWindow] = []
    private var launchGraceDeadline: Date?
    private var isTransitioningIn: Bool = false
    private var activeTransitionSourceKind: SkydivePermissionKind?
    @ObservationIgnored private let transitionController = SystemSettingsAccessoryTransitionController()
    @ObservationIgnored private var workspaceObserver: NSObjectProtocol?

    public static let pendingResumeDefaultsKey = "skydive.pendingPermissionGuideAfterRestart"
    private static let activationSettleDelays: [Duration] = [.milliseconds(220), .milliseconds(320)]
    private static let autoAdvanceDelay: Duration = .milliseconds(1100)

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

    /// Resets a stale TCC entry for the current permission via `/usr/bin/tccutil` when requested
    /// explicitly by the user from the recovery drawer (never invoked automatically).
    public func resetStaleTCCEntryForCurrentPermission() {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }
        let service: String
        switch guide.permission {
        case .screenRecording: service = "ScreenCapture"
        case .accessibility: service = "Accessibility"
        case .microphone: service = "Microphone"
        }
        let targetKind = guide.permission
        tccResetTask?.cancel()
        tccResetTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let exitCode = await Self.runTCCReset(service: service, bundleID: bundleID)
            guard !Task.isCancelled else { return }
            _ = exitCode
            self.manager?.refresh()
            self.manager?.openSystemSettings(for: targetKind)
            self.activateSystemSettings()
        }
    }

    private nonisolated static func runTCCReset(service: String, bundleID: String) async -> Int32 {
        await withTaskCancellationHandler {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, bundleID]
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus
            } catch {
                return -1
            }
        } onCancel: {
            // Best-effort cancellation hook for pending reset tasks.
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
        scheduleActivationSettleSequence()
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
        activationTask?.cancel()
        activationTask = nil
        tccResetTask?.cancel()
        tccResetTask = nil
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

    private func scheduleActivationSettleSequence() {
        activationTask?.cancel()
        activationTask = Task { @MainActor [weak self] in
            for delay in Self.activationSettleDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.isPresentingGuide else { return }
                self.activateSystemSettings()
                self.updateLayoutAndWindows(
                    settingsWin: SystemSettingsApp.frontmostSettingsWindowFrame(),
                    hasAuthWindow: SystemSettingsApp.hasAuthenticationWindow()
                )
            }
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
                try? await Task.sleep(for: .milliseconds(350))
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

        var updated = guide
        updated.offersTouchID = SystemSettingsApp.offersTouchID()
        updated.update(
            isGranted: isGranted,
            settingsWindowVisible: settingsWin != nil,
            hasAuthenticationWindow: hasAuth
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

        accessoryWindow.setFrame(geometry.accessoryFrame, display: true, animate: accessoryWindow.isVisible)
        if !accessoryWindow.isVisible {
            accessoryWindow.orderFrontRegardless()
        }

        if let arrowWindow {
            arrowWindow.setFrame(geometry.arrowFrame, display: true)
            let showArrow = guide.stage != .granted && settingsWin != nil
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
