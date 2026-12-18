import AppKit
import Foundation

/// Native macOS status bar menu mirroring `Skydive.ComposerMenuBar`.
@MainActor
public final class ComposerMenuBarController: NSObject {
    private let session: DesktopSession
    private let statusItem: NSStatusItem
    private let onToggleLauncher: () -> Void
    private let onOpenSettings: () -> Void
    private let onOpenInspector: () -> Void
    private let onOpenNotes: () -> Void
    private let onOpenOnboarding: () -> Void
    private let onOpenPracticeLab: () -> Void

    public init(
        session: DesktopSession,
        onToggleLauncher: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenInspector: @escaping () -> Void,
        onOpenNotes: @escaping () -> Void,
        onOpenOnboarding: @escaping () -> Void,
        onOpenPracticeLab: @escaping () -> Void = {}
    ) {
        self.session = session
        self.onToggleLauncher = onToggleLauncher
        self.onOpenSettings = onOpenSettings
        self.onOpenInspector = onOpenInspector
        self.onOpenNotes = onOpenNotes
        self.onOpenOnboarding = onOpenOnboarding
        self.onOpenPracticeLab = onOpenPracticeLab
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusItem()
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Skydive")
            button.image?.isTemplate = true
        }
        rebuildMenu()
    }

    public func rebuildMenu() {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: "Show / Hide Composer (\(session.preferences.launcherShortcut.displayString))",
            action: #selector(handleToggleLauncher),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let voiceItem = NSMenuItem(
            title: session.isVoiceActive ? "Stop Voice Mode" : "Start Voice Mode",
            action: #selector(handleToggleVoice),
            keyEquivalent: "v"
        )
        voiceItem.keyEquivalentModifierMask = [.command, .shift]
        voiceItem.target = self
        menu.addItem(voiceItem)

        let stopItem = NSMenuItem(
            title: "Stop Session (Esc × 2)",
            action: #selector(handleStop),
            keyEquivalent: ""
        )
        stopItem.target = self
        menu.addItem(stopItem)

        let clearItem = NSMenuItem(
            title: "Clear Screen Annotations",
            action: #selector(handleClearAnnotations),
            keyEquivalent: "k"
        )
        clearItem.keyEquivalentModifierMask = [.command, .shift]
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let inspectorItem = NSMenuItem(title: "Session Inspector & Timing Log…", action: #selector(handleOpenInspector), keyEquivalent: "l")
        inspectorItem.keyEquivalentModifierMask = [.command, .option]
        inspectorItem.target = self
        menu.addItem(inspectorItem)

        let notesItem = NSMenuItem(title: "Memory & Task Notes…", action: #selector(handleOpenNotes), keyEquivalent: "m")
        notesItem.keyEquivalentModifierMask = [.command, .option]
        notesItem.target = self
        menu.addItem(notesItem)

        let practiceItem = NSMenuItem(title: "Practice Lab (5 Mini-Apps)…", action: #selector(handleOpenPracticeLab), keyEquivalent: "p")
        practiceItem.keyEquivalentModifierMask = [.command, .option]
        practiceItem.target = self
        menu.addItem(practiceItem)

        let onboardingItem = NSMenuItem(title: "Setup & Permissions Guide…", action: #selector(handleOpenOnboarding), keyEquivalent: "")
        onboardingItem.target = self
        menu.addItem(onboardingItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit Skydive", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleToggleLauncher() { onToggleLauncher() }
    @objc private func handleToggleVoice() { session.toggleVoiceMode(); rebuildMenu() }
    @objc private func handleStop() { session.stopEverything(reason: "Stopped from menu bar") }
    @objc private func handleClearAnnotations() { session.clearAnnotations() }
    @objc private func handleOpenInspector() { onOpenInspector() }
    @objc private func handleOpenNotes() { onOpenNotes() }
    @objc private func handleOpenPracticeLab() { onOpenPracticeLab() }
    @objc private func handleOpenOnboarding() { onOpenOnboarding() }
    @objc private func handleOpenSettings() { onOpenSettings() }
    @objc private func handleQuit() {
        session.stopEverything(reason: "App quit")
        NSApp.terminate(nil)
    }
}
