import AppKit
import CoreGraphics
import Foundation

final class GlassClosePanel: NSPanel {
    var onCloseClicked: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 26, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = false
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false

        let container = NSView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
        container.wantsLayer = true

        let bgView: NSView
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: container.bounds)
            glass.cornerRadius = 13
            glass.tintColor = NSColor(white: 0.12, alpha: 0.35)
            bgView = glass
        } else {
            let effect = NSVisualEffectView(frame: container.bounds)
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 13
            effect.layer?.masksToBounds = true
            effect.layer?.borderWidth = 0.8
            effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
            bgView = effect
        }
        #else
        let effect = NSVisualEffectView(frame: container.bounds)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 13
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.8
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        bgView = effect
        #endif
        bgView.autoresizingMask = [.width, .height]
        container.addSubview(bgView)

        let button = NSButton(frame: container.bounds)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.title = ""
        let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss annotation")?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .bold))
        button.image = img
        button.contentTintColor = .white
        button.target = self
        button.action = #selector(handleClick)
        container.addSubview(button)

        self.contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @objc private func handleClick() {
        onCloseClicked?()
    }
}

