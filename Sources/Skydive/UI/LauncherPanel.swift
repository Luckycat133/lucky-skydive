import AppKit
import SwiftUI

/// Borderless top-anchored floating Liquid-Glass HUD panel mirroring `Skydive.LauncherPanel`.
@MainActor
public final class LauncherPanelController {
    private let session: DesktopSession
    private var panel: FloatingComposerPanel?
    private var hostingView: NSHostingView<GlassComposerView>?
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
            onHidePanel: { [weak self] in self?.hide() },
            onContentHeightChanged: { [weak self] newHeight in
                self?.resizeKeepingTopAnchored(contentHeight: newHeight)
            }
        )
        let hosting = NSHostingView(rootView: contentView)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = hosting

        let win = FloatingComposerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 120),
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

    private func resizeKeepingTopAnchored(contentHeight: CGFloat) {
        guard let panel else { return }
        let targetHeight = max(92, min(580, ceil(contentHeight) + 6))
        guard abs(panel.frame.height - targetHeight) > 1.0 else { return }
        let topEdge = panel.frame.maxY
        var nextFrame = panel.frame
        nextFrame.size.height = targetHeight
        nextFrame.origin.y = topEdge - targetHeight
        panel.setFrame(nextFrame, display: true, animate: false)
    }

    private func positionAtTopCenter() {
        guard let panel else { return }
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let visible = screen.visibleFrame
        let fitting = hostingView?.fittingSize ?? NSSize(width: 540, height: 120)
        let width = max(520, fitting.width)
        let height = max(92, min(560, fitting.height))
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
