import AppKit
import SwiftUI

/// Borderless floating HUD panel mirroring `Skydive.LauncherPanel`.
@MainActor
public final class LauncherPanelController {
    private let session: DesktopSession
    private var panel: FloatingComposerPanel?
    private let onOpenSettings: () -> Void
    private let onOpenInspector: () -> Void
    private let onOpenNotes: () -> Void

    public init(
        session: DesktopSession,
        onOpenSettings: @escaping () -> Void,
        onOpenInspector: @escaping () -> Void,
        onOpenNotes: @escaping () -> Void
    ) {
        self.session = session
        self.onOpenSettings = onOpenSettings
        self.onOpenInspector = onOpenInspector
        self.onOpenNotes = onOpenNotes
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public func show(expand: Bool = true) {
        if panel == nil {
            createPanel()
        }
        if expand {
            session.glassForm = .expanded
        }
        positionAtTopCenter()
        panel?.orderFrontRegardless()
        panel?.makeKey()
        NSApp.activate(ignoringOtherApps: false)
        session.isComposerVisible = true
    }

    public func hide() {
        panel?.orderOut(nil)
        session.isComposerVisible = false
    }

    public func toggle() {
        if isVisible && session.glassForm == .expanded {
            hide()
        } else {
            show(expand: true)
            if session.preferences.opensWithVoice && !session.isVoiceActive {
                session.startVoiceMode()
            }
        }
    }

    public func reposition() {
        positionAtTopCenter()
    }

    private func createPanel() {
        let contentView = GlassComposerView(
            session: session,
            onOpenSettings: onOpenSettings,
            onOpenInspector: onOpenInspector,
            onOpenNotes: onOpenNotes,
            onHidePanel: { [weak self] in self?.hide() }
        )
        let hosting = NSHostingView(rootView: contentView)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let win = FloatingComposerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 420),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = .floating
        win.isMovableByWindowBackground = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        win.isReleasedWhenClosed = false
        win.contentView = hosting

        self.panel = win
    }

    private func positionAtTopCenter() {
        guard let panel else { return }
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let visible = screen.visibleFrame
        let width: CGFloat = 600
        let height: CGFloat = 420
        let topOffset = CGFloat(session.preferences.composerTopOffset)
        let originX = visible.midX - width / 2
        let originY = visible.maxY - height - topOffset
        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
    }
}

private final class FloatingComposerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
