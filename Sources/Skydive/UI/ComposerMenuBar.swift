import AppKit
import Foundation

/// Native macOS status bar menu mirroring `Skydive.ComposerMenuBar`, dynamically localized via `L10n`.
@MainActor
public final class ComposerMenuBarController: NSObject, NSMenuDelegate {
    private let session: DesktopSession
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let onToggleLauncher: () -> Void
    private let onOpenSettings: () -> Void
    private let onOpenInspector: () -> Void
    private let onOpenNotes: () -> Void
    private let onOpenHistory: () -> Void
    private let onOpenOnboarding: () -> Void
    private let onOpenPracticeLab: () -> Void

    public init(
        session: DesktopSession,
        onToggleLauncher: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenInspector: @escaping () -> Void,
        onOpenNotes: @escaping () -> Void,
        onOpenHistory: @escaping () -> Void = {},
        onOpenOnboarding: @escaping () -> Void,
        onOpenPracticeLab: @escaping () -> Void = {}
    ) {
        self.session = session
        self.onToggleLauncher = onToggleLauncher
        self.onOpenSettings = onOpenSettings
        self.onOpenInspector = onOpenInspector
        self.onOpenNotes = onOpenNotes
        self.onOpenHistory = onOpenHistory
        self.onOpenOnboarding = onOpenOnboarding
        self.onOpenPracticeLab = onOpenPracticeLab
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusItem()
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            button.image = Self.makeSkydiveMenuBarTemplateImage()
            button.image?.isTemplate = true
        }
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    /// Renders a crisp 18×18pt monochrome template icon of Skydive's 6-petal cloud Blossom
    /// with a knocked-out diving dart, adapting natively to macOS Light and Dark menu bars.
    public static func makeSkydiveMenuBarTemplateImage(pointSize: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = min(rect.width, rect.height) * 0.44
            let blossom = SixPetalBlossomArtwork.makePetalMaskPath(center: center, radius: radius)

            // Soft-cornered diving dart matching `BlossomSurface.metal`
            let p0 = CGPoint(x: center.x - 0.17 * radius, y: center.y + 0.21 * radius)
            let p1 = CGPoint(x: center.x + 0.27 * radius, y: center.y + 0.02 * radius)
            let p2 = CGPoint(x: center.x - 0.05 * radius, y: center.y - 0.23 * radius)
            let dart = CGMutablePath()
            let cornerR = radius * 0.075
            let mid01 = CGPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
            dart.move(to: mid01)
            dart.addArc(tangent1End: p1, tangent2End: p2, radius: cornerR)
            dart.addArc(tangent1End: p2, tangent2End: p0, radius: cornerR)
            dart.addArc(tangent1End: p0, tangent2End: p1, radius: cornerR)
            dart.closeSubpath()

            let combined = CGMutablePath()
            combined.addPath(blossom)
            combined.addPath(dart)
            ctx.addPath(combined)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Skydive"
        return image
    }

    public func rebuildMenu() {
        let lang = session.preferences.appLanguage
        func t(_ key: String) -> String { L10n.t(key, lang: lang) }

        menu.removeAllItems()

        let toggleItem = NSMenuItem(
            title: "\(t("menu.showHide")) (\(session.preferences.launcherShortcut.displayString))",
            action: #selector(handleToggleLauncher),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let voiceItem = NSMenuItem(
            title: session.isVoiceActive ? t("menu.stopVoice") : t("menu.startVoice"),
            action: #selector(handleToggleVoice),
            keyEquivalent: "v"
        )
        voiceItem.keyEquivalentModifierMask = [.command, .shift]
        voiceItem.target = self
        menu.addItem(voiceItem)

        let stopItem = NSMenuItem(
            title: t("menu.stopSession"),
            action: #selector(handleStop),
            keyEquivalent: ""
        )
        stopItem.target = self
        menu.addItem(stopItem)

        let newChatItem = NSMenuItem(
            title: t("menu.newConversation"),
            action: #selector(handleNewConversation),
            keyEquivalent: "n"
        )
        newChatItem.keyEquivalentModifierMask = [.command, .shift]
        newChatItem.target = self
        menu.addItem(newChatItem)

        if session.annotationCount > 0 {
            let clearItem = NSMenuItem(
                title: t("menu.clearAnnotations"),
                action: #selector(handleClearAnnotations),
                keyEquivalent: "k"
            )
            clearItem.keyEquivalentModifierMask = [.command, .shift]
            clearItem.target = self
            menu.addItem(clearItem)
        }

        menu.addItem(.separator())

        let historyItem = NSMenuItem(title: t("menu.history"), action: #selector(handleOpenHistory), keyEquivalent: "h")
        historyItem.keyEquivalentModifierMask = [.command, .option]
        historyItem.target = self
        menu.addItem(historyItem)

        let notesItem = NSMenuItem(title: t("menu.notes"), action: #selector(handleOpenNotes), keyEquivalent: "m")
        notesItem.keyEquivalentModifierMask = [.command, .option]
        notesItem.target = self
        menu.addItem(notesItem)

        if session.preferences.showsDeveloperSettings {
            let inspectorItem = NSMenuItem(title: t("menu.inspector"), action: #selector(handleOpenInspector), keyEquivalent: "l")
            inspectorItem.keyEquivalentModifierMask = [.command, .option]
            inspectorItem.target = self
            menu.addItem(inspectorItem)
        }

        let practiceItem = NSMenuItem(title: t("menu.practiceLab"), action: #selector(handleOpenPracticeLab), keyEquivalent: "p")
        practiceItem.keyEquivalentModifierMask = [.command, .option]
        practiceItem.target = self
        menu.addItem(practiceItem)

        let onboardingItem = NSMenuItem(title: t("menu.onboarding"), action: #selector(handleOpenOnboarding), keyEquivalent: "")
        onboardingItem.target = self
        menu.addItem(onboardingItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: t("menu.settings"), action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: t("menu.quit"), action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleToggleLauncher() { onToggleLauncher() }
    @objc private func handleToggleVoice() { session.toggleVoiceMode(); rebuildMenu() }
    @objc private func handleStop() { session.stopEverything(reason: "Stopped from menu bar") }
    @objc private func handleNewConversation() { session.startNewConversation() }
    @objc private func handleClearAnnotations() { session.clearAnnotations() }
    @objc private func handleOpenInspector() { onOpenInspector() }
    @objc private func handleOpenNotes() { onOpenNotes() }
    @objc private func handleOpenHistory() { onOpenHistory() }
    @objc private func handleOpenPracticeLab() { onOpenPracticeLab() }
    @objc private func handleOpenOnboarding() { onOpenOnboarding() }
    @objc private func handleOpenSettings() { onOpenSettings() }
    @objc private func handleQuit() {
        session.stopEverything(reason: "App quit")
        NSApp.terminate(nil)
    }
}
