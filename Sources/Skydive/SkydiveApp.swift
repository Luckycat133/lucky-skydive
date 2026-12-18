import AppKit
import SkydiveSupport
import SwiftUI

@main
struct SkydiveMainApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = SkydiveApplicationDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class SkydiveApplicationDelegate: NSObject, NSApplicationDelegate {
    private let session = DesktopSession()
    private var launcherController: LauncherPanelController?
    private var menuBarController: ComposerMenuBarController?

    private var settingsWindow: NSWindow?
    private var inspectorWindow: NSWindow?
    private var notesWindow: NSWindow?
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launcher = LauncherPanelController(
            session: session,
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onOpenInspector: { [weak self] in self?.openInspectorWindow() },
            onOpenNotes: { [weak self] in self?.openNotesWindow() }
        )
        self.launcherController = launcher

        let menuBar = ComposerMenuBarController(
            session: session,
            onToggleLauncher: { [weak self] in self?.launcherController?.toggle() },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onOpenInspector: { [weak self] in self?.openInspectorWindow() },
            onOpenNotes: { [weak self] in self?.openNotesWindow() },
            onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() }
        )
        self.menuBarController = menuBar

        session.agentLink.onLauncherShortcut = { [weak self] in
            self?.launcherController?.toggle()
        }

        session.bootstrap()

        if !session.preferences.hasCompletedOnboarding {
            openOnboardingWindow()
        } else {
            launcher.show(expand: true)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launcherController?.show(expand: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.stopEverything(reason: "Application terminated")
        session.agentLink.unregisterAll()
    }

    // MARK: - Auxiliary Windows

    func openSettingsWindow() {
        if let win = settingsWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SkydiveSettingsView(
            session: session,
            onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() }
        )
        let win = makeUtilityWindow(title: "Skydive Settings", rootView: view, size: NSSize(width: 740, height: 540))
        settingsWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openInspectorWindow() {
        if let win = inspectorWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = WebSocketLogWindowView(session: session)
        let win = makeUtilityWindow(title: "Skydive Session Inspector", rootView: view, size: NSSize(width: 780, height: 500))
        inspectorWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openNotesWindow() {
        if let win = notesWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SkydiveNotesWindowView(session: session)
        let win = makeUtilityWindow(title: "Skydive Memory & Notes", rootView: view, size: NSSize(width: 740, height: 480))
        notesWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openOnboardingWindow() {
        if let win = onboardingWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SkydiveOnboardingView(session: session) { [weak self] in
            self?.onboardingWindow?.close()
            self?.onboardingWindow = nil
            self?.launcherController?.show(expand: true)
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
        win.contentView = NSHostingView(rootView: view)
        win.center()
        onboardingWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeUtilityWindow<V: View>(title: String, rootView: V, size: NSSize) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: rootView)
        win.center()
        return win
    }
}
