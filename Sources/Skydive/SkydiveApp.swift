import AppKit
import SkydiveSupport
import SwiftUI

@main
struct SkydiveMainApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = SkydiveApplicationDelegate()
        app.delegate = delegate
        let showInDock = UserDefaults.standard.object(forKey: "skydive.showInDock") as? Bool ?? true
        app.setActivationPolicy(showInDock ? .regular : .accessory)
        app.run()
    }
}

@MainActor
final class SkydiveApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let session = DesktopSession()
    private var launcherController: LauncherPanelController?
    private var menuBarController: ComposerMenuBarController?

    private var settingsWindow: NSWindow?
    private var inspectorWindow: NSWindow?
    private var notesWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var practiceLabWindow: NSWindow?
    private var dockSwipeMonitor: ComposerDockSwipeMonitor?
    private var isAnimatingFlight = false
    private var hasShownComposerAtLeastOnce = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        let launcher = LauncherPanelController(
            session: session,
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onOpenInspector: { [weak self] in self?.openInspectorWindow() },
            onOpenNotes: { [weak self] in self?.openNotesWindow() },
            onOpenHistory: { [weak self] in self?.openHistory() }
        )
        self.launcherController = launcher

        let menuBar = ComposerMenuBarController(
            session: session,
            onToggleLauncher: { [weak self] in self?.toggleComposer() },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onOpenInspector: { [weak self] in self?.openInspectorWindow() },
            onOpenNotes: { [weak self] in self?.openNotesWindow() },
            onOpenHistory: { [weak self] in self?.openHistory() },
            onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() },
            onOpenPracticeLab: { [weak self] in self?.openPracticeLabWindow() }
        )
        self.menuBarController = menuBar

        session.agentLink.onLauncherShortcut = { [weak self] in
            self?.toggleComposer()
        }

        session.bootstrap()
        observeComposerVisibility()
        observeAppLanguage()

        let swipeMonitor = ComposerDockSwipeMonitor(
            isComposerVisible: { [weak self] in self?.launcherController?.isVisible ?? false },
            onSwipeUpLaunch: { [weak self] in self?.showComposer(expand: true) }
        )
        swipeMonitor.start()
        self.dockSwipeMonitor = swipeMonitor

        if !session.preferences.hasCompletedOnboarding {
            openOnboardingWindow()
        } else {
            showComposer(expand: true)
        }

        // If macOS forced Quit & Reopen after Screen Recording approval, automatically resume
        // the guided System Settings companion on the next missing core permission (Accessibility).
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self else { return }
            _ = self.session.permissions.guideCoordinator.resumeGuideAfterRestartIfNeeded(manager: self.session.permissions)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showComposer(expand: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        dockSwipeMonitor?.stop()
        DockFlightCarrierPanel.shared.cancelFlight()
        DockFlightCoordinator.shared.setState(.seated)
        session.stopEverything(reason: "Application terminated")
        session.agentLink.unregisterAll()
    }

    // MARK: - Composer Dock Flight Presentation

    func showComposer(expand: Bool = true, immediate: Bool = false) {
        guard let launcherController else { return }
        if immediate || launcherController.isVisible {
            DockFlightCarrierPanel.shared.cancelFlight()
            isAnimatingFlight = false
            launcherController.show(expand: expand)
            DockFlightCoordinator.shared.setState(.away)
            hasShownComposerAtLeastOnce = true
            return
        }

        let screen = activeTargetScreen()
        let dockAnchor = ComposerDockAnchor.resolve(on: screen)
        let targetRect = ComposerDockAnchor.launcherBlossomTargetRect(session: session, on: screen)

        isAnimatingFlight = true
        hasShownComposerAtLeastOnce = true
        DockFlightCoordinator.shared.setState(.away)
        DockFlightCarrierPanel.shared.flyTakeoff(from: dockAnchor.tileRect, to: targetRect) { [weak self] in
            guard let self else { return }
            self.launcherController?.show(expand: expand && !self.session.isVoiceActive)
            self.isAnimatingFlight = false
        }
    }

    func hideComposer() {
        guard let launcherController, launcherController.isVisible else { return }
        let screen = activeTargetScreen()
        let startRect = ComposerDockAnchor.launcherBlossomTargetRect(session: session, on: screen)
        let dockAnchor = ComposerDockAnchor.resolve(on: screen)

        isAnimatingFlight = true
        launcherController.hide()
        DockFlightCoordinator.shared.setState(.landing)
        DockFlightCarrierPanel.shared.flyLanding(from: startRect, to: dockAnchor.tileRect) { [weak self] in
            DockFlightCoordinator.shared.setState(.seated)
            self?.isAnimatingFlight = false
        }
    }

    func toggleComposer() {
        let isVisible = launcherController?.isVisible ?? false
        if isVisible && session.glassForm == .expanded {
            hideComposer()
        } else {
            let willStartVoice = session.preferences.opensWithVoice && !session.isVoiceActive
            if willStartVoice {
                session.glassForm = .collapsed
                // Present the top capsule panel immediately (zero Dock-flight deferral and zero
                // main-thread audio stall) before starting microphone capture asynchronously.
                showComposer(expand: false, immediate: true)
                session.startVoiceMode()
            } else {
                showComposer(expand: true)
            }
        }
    }

    private func activeTargetScreen() -> NSScreen? {
        let mouseLoc = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func observeAppLanguage() {
        _ = withObservationTracking {
            session.preferences.appLanguage
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.installMainMenu()
                self?.menuBarController?.rebuildMenu()
                self?.observeAppLanguage()
            }
        }
    }

    private func observeComposerVisibility() {
        _ = withObservationTracking {
            session.isComposerVisible
        } onChange: { [weak self] in
            Task { @MainActor in self?.handleComposerVisibilityChange() }
        }
    }

    private func handleComposerVisibilityChange() {
        let visible = withObservationTracking {
            session.isComposerVisible
        } onChange: { [weak self] in
            Task { @MainActor in self?.handleComposerVisibilityChange() }
        }
        guard !isAnimatingFlight else { return }
        if !visible && hasShownComposerAtLeastOnce {
            let screen = activeTargetScreen()
            let startRect = ComposerDockAnchor.launcherBlossomTargetRect(session: session, on: screen)
            let dockAnchor = ComposerDockAnchor.resolve(on: screen)
            isAnimatingFlight = true
            DockFlightCoordinator.shared.setState(.landing)
            DockFlightCarrierPanel.shared.flyLanding(from: startRect, to: dockAnchor.tileRect) { [weak self] in
                DockFlightCoordinator.shared.setState(.seated)
                self?.isAnimatingFlight = false
            }
        } else if visible && (launcherController?.isVisible ?? false) {
            hasShownComposerAtLeastOnce = true
            DockFlightCoordinator.shared.setState(.away)
        }
    }

    // MARK: - Auxiliary Windows

    private func bringWindowToActiveSpace(_ win: NSWindow) {
        if !win.isOnActiveSpace {
            win.orderOut(nil)
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openSettingsWindow() {
        if let win = settingsWindow {
            bringWindowToActiveSpace(win)
            return
        }
        let view = SkydiveSettingsView(
            session: session,
            onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() }
        )
        let win = makeUtilityWindow(
            title: "Skydive Settings",
            rootView: view,
            size: NSSize(width: 820, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            titleVisibility: .hidden,
            titlebarAppearsTransparent: true,
            toolbarStyle: .unified
        )
        win.minSize = NSSize(width: 780, height: 560)
        settingsWindow = win
        bringWindowToActiveSpace(win)
    }

    func openInspectorWindow() {
        if let win = inspectorWindow {
            bringWindowToActiveSpace(win)
            return
        }
        let view = WebSocketLogWindowView(session: session)
        let win = makeUtilityWindow(title: "Skydive Session Inspector", rootView: view, size: NSSize(width: 860, height: 540))
        inspectorWindow = win
        bringWindowToActiveSpace(win)
    }

    func openNotesWindow() {
        if let win = notesWindow {
            bringWindowToActiveSpace(win)
            return
        }
        let view = SkydiveNotesWindowView(session: session)
        let win = makeUtilityWindow(title: "Skydive Memory & Notes", rootView: view, size: NSSize(width: 740, height: 480))
        notesWindow = win
        bringWindowToActiveSpace(win)
    }

    func openHistory() {
        if let win = historyWindow {
            bringWindowToActiveSpace(win)
            return
        }
        let view = ConversationHistoryView(
            session: session,
            onReusePrompt: { [weak self] in self?.showComposer(expand: true) }
        )
        let win = makeUtilityWindow(title: "Skydive History & Queue", rootView: view, size: NSSize(width: 760, height: 540))
        historyWindow = win
        bringWindowToActiveSpace(win)
    }

    func openOnboardingWindow() {
        if let win = onboardingWindow {
            bringWindowToActiveSpace(win)
            return
        }
        let view = SkydiveOnboardingView(session: session) { [weak self] in
            self?.onboardingWindow?.close()
            self?.onboardingWindow = nil
            self?.showComposer(expand: true)
        }
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 640, height: 580)),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Welcome to Skydive"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.delegate = self
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        win.contentView = hosting
        win.center()
        onboardingWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openPracticeLabWindow() {
        if let win = practiceLabWindow {
            bringWindowToActiveSpace(win)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 880, height: 640)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Skydive Practice Lab"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.delegate = self
        win.contentView = NSHostingView(rootView: PracticeLabWindowView())
        win.center()
        practiceLabWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === onboardingWindow {
            closing.contentView = nil
            onboardingWindow = nil
        } else if closing === practiceLabWindow {
            closing.contentView = nil
            practiceLabWindow = nil
        }
    }

    // MARK: - Native App & Edit Menu (Cmd+C/V/X/A, Cmd+, Settings)

    private func installMainMenu() {
        let lang = session.preferences.appLanguage
        func t(_ key: String) -> String { L10n.t(key, lang: lang) }

        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Skydive")
        appMenu.addItem(withTitle: t("menu.settings"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: t("menu.history"), action: #selector(menuOpenHistory), keyEquivalent: "y")
        appMenu.addItem(withTitle: t("menu.notes"), action: #selector(menuOpenNotes), keyEquivalent: "m")
        appMenu.addItem(withTitle: t("menu.inspector"), action: #selector(menuOpenInspector), keyEquivalent: "i")
        appMenu.addItem(withTitle: t("menu.practiceLab"), action: #selector(menuOpenPracticeLab), keyEquivalent: "p")
        appMenu.addItem(withTitle: t("menu.onboarding"), action: #selector(menuOpenOnboarding), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: t("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: t("menu.edit"))
        editMenu.addItem(withTitle: t("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: t("menu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: t("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: t("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: t("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: t("menu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        for item in appMenu.items where item.target == nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        NSApp.mainMenu = mainMenu
    }

    @objc private func menuOpenSettings() { openSettingsWindow() }
    @objc private func menuOpenHistory() { openHistory() }
    @objc private func menuOpenNotes() { openNotesWindow() }
    @objc private func menuOpenInspector() { openInspectorWindow() }
    @objc private func menuOpenPracticeLab() { openPracticeLabWindow() }
    @objc private func menuOpenOnboarding() { openOnboardingWindow() }

    private func makeUtilityWindow<V: View>(
        title: String,
        rootView: V,
        size: NSSize,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable],
        titleVisibility: NSWindow.TitleVisibility = .visible,
        titlebarAppearsTransparent: Bool = false,
        toolbarStyle: NSWindow.ToolbarStyle = .automatic
    ) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.titleVisibility = titleVisibility
        win.titlebarAppearsTransparent = titlebarAppearsTransparent
        win.toolbarStyle = toolbarStyle
        win.isReleasedWhenClosed = false
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.contentView = NSHostingView(rootView: rootView)
        win.center()
        return win
    }
}
