import AppKit
import SwiftUI

/// Visual style for macOS 26+ native Liquid Glass surfaces (`NSGlassEffectView.Style`).
enum LiquidGlassStyle: Sendable {
    case regular
    case clear
}

/// Bridges macOS 26+ `NSGlassEffectView` (and macOS 27+ `effectIsInteractive`) to SwiftUI,
/// with a clean behind-window `NSVisualEffectView` fallback on macOS 14–15.
struct LiquidGlassBackdrop: NSViewRepresentable {
    var style: LiquidGlassStyle = .regular
    var cornerRadius: CGFloat = 22
    var isCapsule: Bool = false
    var tintColor: NSColor? = nil
    var isInteractive: Bool = false

    func makeNSView(context: Context) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let host = GlassBackdropHostView()
            apply(to: host)
            return host
        }
        #endif
        let host = VisualEffectBackdropHostView()
        applyFallback(to: host)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let host = nsView as? GlassBackdropHostView {
            apply(to: host)
            return
        }
        #endif
        if let host = nsView as? VisualEffectBackdropHostView {
            applyFallback(to: host)
        }
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private func apply(to host: GlassBackdropHostView) {
        host.isCapsule = isCapsule
        host.fixedCornerRadius = cornerRadius
        host.glassView.style = (style == .clear) ? .clear : .regular
        host.glassView.tintColor = tintColor
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            host.glassView.effectIsInteractive = isInteractive
        }
        #endif
        host.syncCornerRadius()
    }
    #endif

    private func applyFallback(to host: VisualEffectBackdropHostView) {
        host.isCapsule = isCapsule
        host.fixedCornerRadius = cornerRadius
        host.effectView.material = (style == .clear) ? .hudWindow : .popover
        if let tintColor {
            host.tintLayer.backgroundColor = tintColor.cgColor
        } else {
            host.tintLayer.backgroundColor = NSColor.clear.cgColor
        }
        host.syncCornerRadius()
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private final class GlassBackdropHostView: NSView {
    let glassView = NSGlassEffectView()
    var isCapsule = false
    var fixedCornerRadius: CGFloat = 22

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor

        glassView.translatesAutoresizingMaskIntoConstraints = true
        glassView.autoresizingMask = [.width, .height]
        glassView.frame = bounds
        addSubview(glassView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        glassView.frame = bounds
        syncCornerRadius()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func syncCornerRadius() {
        let radius = isCapsule ? min(bounds.width, bounds.height) * 0.5 : fixedCornerRadius
        if abs(glassView.cornerRadius - radius) > 0.25 {
            glassView.cornerRadius = max(0, radius)
        }
    }
}
#endif

private final class VisualEffectBackdropHostView: NSView {
    let effectView = NSVisualEffectView()
    let tintLayer = CALayer()
    var isCapsule = false
    var fixedCornerRadius: CGFloat = 22

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor

        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = true
        effectView.autoresizingMask = [.width, .height]
        effectView.frame = bounds
        effectView.layer?.addSublayer(tintLayer)
        addSubview(effectView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        tintLayer.frame = effectView.bounds
        syncCornerRadius()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func syncCornerRadius() {
        let radius = max(0, isCapsule ? min(bounds.width, bounds.height) * 0.5 : fixedCornerRadius)
        effectView.layer?.cornerRadius = radius
    }
}

/// Bridges macOS 26+ `NSGlassEffectContainerView` to SwiftUI so nearby `LiquidGlassBackdrop`
/// surfaces share a single compositor pass and smoothly merge when within `spacing`.
struct LiquidGlassContainer<Content: View>: NSViewRepresentable {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> NSView {
        let hosting = NSHostingView(rootView: content())
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.wantsLayer = true
        hosting.layer?.isOpaque = false
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let container = NSGlassEffectContainerView()
            container.spacing = spacing
            container.wantsLayer = true
            container.layer?.isOpaque = false
            container.layer?.backgroundColor = NSColor.clear.cgColor
            container.contentView = hosting
            return container
        }
        #endif
        return hosting
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let container = nsView as? NSGlassEffectContainerView {
            container.spacing = spacing
            if let hosting = container.contentView as? NSHostingView<Content> {
                hosting.rootView = content()
            }
            return
        }
        #endif
        if let hosting = nsView as? NSHostingView<Content> {
            hosting.rootView = content()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        let hosting: NSHostingView<Content>?
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let container = nsView as? NSGlassEffectContainerView {
            hosting = container.contentView as? NSHostingView<Content>
        } else {
            hosting = nsView as? NSHostingView<Content>
        }
        #else
        hosting = nsView as? NSHostingView<Content>
        #endif
        guard let hosting else { return nil }
        let fitting = hosting.fittingSize
        return CGSize(
            width: proposal.width ?? fitting.width,
            height: proposal.height ?? fitting.height
        )
    }
}

// MARK: - SwiftUI Glass View Modifiers

private struct SkydiveNativeGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let style: LiquidGlassStyle
    let cornerRadius: CGFloat?
    let isCapsule: Bool
    let tint: Color?
    let interactive: Bool

    var specularRim: Bool = true
    var shadowRadius: CGFloat = 18
    var shadowY: CGFloat = 6
    var shadowOpacity: Double = 0.14

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let base: Glass = (style == .clear) ? .clear : .regular
            let tinted: Glass = tint.map { base.tint($0) } ?? base
            let resolved: Glass = interactive ? tinted.interactive() : tinted
            content
                .glassEffect(resolved, in: shape)
                .overlay {
                    if specularRim {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.55),
                                    Color.white.opacity(0.12)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                    }
                }
                .shadow(color: Color.black.opacity(shadowOpacity), radius: shadowRadius, y: shadowY)
        } else {
            fallbackBody(content: content)
        }
        #else
        fallbackBody(content: content)
        #endif
    }

    private func fallbackBody(content: Content) -> some View {
        let resolvedNSColor = tint.map { NSColor($0) }
        return content
            .background {
                LiquidGlassBackdrop(
                    style: style,
                    cornerRadius: cornerRadius ?? 22,
                    isCapsule: isCapsule,
                    tintColor: resolvedNSColor,
                    isInteractive: interactive
                )
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.52),
                            Color.white.opacity(0.14)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(shadowOpacity), radius: shadowRadius, y: shadowY)
    }
}

extension View {
    func skydiveGlass<S: InsettableShape>(
        in shape: S,
        style: LiquidGlassStyle = .regular,
        cornerRadius: CGFloat? = nil,
        tint: Color? = nil,
        interactive: Bool = false,
        specularRim: Bool = true,
        shadowRadius: CGFloat = 18,
        shadowY: CGFloat = 6,
        shadowOpacity: Double = 0.14
    ) -> some View {
        let isCapsuleShape = (S.self == Capsule.self || S.self == Circle.self)
        return modifier(
            SkydiveNativeGlassModifier(
                shape: shape,
                style: style,
                cornerRadius: cornerRadius,
                isCapsule: isCapsuleShape,
                tint: tint,
                interactive: interactive,
                specularRim: specularRim,
                shadowRadius: shadowRadius,
                shadowY: shadowY,
                shadowOpacity: shadowOpacity
            )
        )
    }

    func skydiveGlassCapsule(
        style: LiquidGlassStyle = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        specularRim: Bool = true,
        shadowRadius: CGFloat = 18,
        shadowY: CGFloat = 6,
        shadowOpacity: Double = 0.14
    ) -> some View {
        skydiveGlass(
            in: Capsule(),
            style: style,
            tint: tint,
            interactive: interactive,
            specularRim: specularRim,
            shadowRadius: shadowRadius,
            shadowY: shadowY,
            shadowOpacity: shadowOpacity
        )
    }

    func skydiveGlassCircle(
        style: LiquidGlassStyle = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        specularRim: Bool = true,
        shadowRadius: CGFloat = 12,
        shadowY: CGFloat = 4,
        shadowOpacity: Double = 0.12
    ) -> some View {
        skydiveGlass(
            in: Circle(),
            style: style,
            tint: tint,
            interactive: interactive,
            specularRim: specularRim,
            shadowRadius: shadowRadius,
            shadowY: shadowY,
            shadowOpacity: shadowOpacity
        )
    }

    func skydiveGlassRoundedRect(
        cornerRadius: CGFloat,
        style: LiquidGlassStyle = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        specularRim: Bool = true,
        shadowRadius: CGFloat = 18,
        shadowY: CGFloat = 6,
        shadowOpacity: Double = 0.14
    ) -> some View {
        skydiveGlass(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            style: style,
            cornerRadius: cornerRadius,
            tint: tint,
            interactive: interactive,
            specularRim: specularRim,
            shadowRadius: shadowRadius,
            shadowY: shadowY,
            shadowOpacity: shadowOpacity
        )
    }
}
