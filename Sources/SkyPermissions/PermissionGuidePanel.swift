import AppKit
import SwiftUI

public struct PermissionGuidePanel: View {
    @Bindable public var manager: PermissionManager
    public var includeMicrophone: Bool

    public init(manager: PermissionManager, includeMicrophone: Bool = true) {
        self.manager = manager
        self.includeMicrophone = includeMicrophone
    }

    private var visibleKinds: [SkydivePermissionKind] {
        includeMicrophone ? SkydivePermissionKind.allCases : [.screenRecording, .accessibility]
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(visibleKinds) { kind in
                PermissionRowCard(
                    kind: kind,
                    isGranted: manager.snapshot.isGranted(kind),
                    isInProgress: manager.activeGuidePermission == kind,
                    onRequest: { manager.request(kind) },
                    onFocusGuide: { manager.openGuidedApproval(for: kind) },
                    onOpenSettings: { manager.openSystemSettings(for: kind) }
                )
                .background(
                    PermissionRowScreenFrameProbe(
                        kind: kind,
                        registry: manager.guideCoordinator.rowRegistry
                    )
                )
            }

            if let nextCore = manager.nextMissingCorePermission {
                HStack(spacing: 10) {
                    Button {
                        if let active = manager.activeGuidePermission {
                            manager.openGuidedApproval(for: active)
                        } else {
                            manager.openGuidedApproval(for: nextCore)
                        }
                    } label: {
                        Label(
                            manager.isGuideActive
                                ? "Focus Guided Setup in System Settings"
                                : "Launch Guided Setup beside System Settings",
                            systemImage: "sidebar.right"
                        )
                        .font(.system(size: 12, weight: .semibold))
                    }
                    .skydiveSecondaryGlassButton()
                    .controlSize(.small)

                    Spacer(minLength: 0)

                    if manager.isGuideActive {
                        Button("Hide Guide") {
                            manager.dismissGuide(reactivateSkydive: false)
                        }
                        .skydiveSecondaryGlassButton()
                        .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }
        }
        .onAppear {
            manager.refresh()
            manager.startPolling(interval: .milliseconds(750))
        }
        .onDisappear {
            manager.stopPolling()
        }
    }
}

private struct PermissionRowCard: View {
    let kind: SkydivePermissionKind
    let isGranted: Bool
    let isInProgress: Bool
    let onRequest: () -> Void
    let onFocusGuide: () -> Void
    let onOpenSettings: () -> Void

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill((isGranted ? Color.green : cobalt).opacity(0.20))
                    .frame(width: 40, height: 40)
                Image(systemName: isGranted ? "checkmark.circle.fill" : kind.symbolName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isGranted ? Color.green : Color(red: 0.48, green: 0.76, blue: 1.0))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(kind.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if isGranted {
                Label("Allowed", systemImage: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.16), in: Capsule())
            } else if isInProgress {
                Button(action: onFocusGuide) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting in Settings…")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(Color(red: 0.48, green: 0.78, blue: 1.0))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(cobalt.opacity(0.18), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(cobalt.opacity(0.45), lineWidth: 0.9)
                    )
                }
                .buttonStyle(.plain)
                .help("Re-focus System Settings & Guide")
            } else {
                HStack(spacing: 6) {
                    Button("Allow", action: onRequest)
                        .skydiveProminentGlassButton(tint: cobalt)
                        .controlSize(.small)

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                    }
                    .skydiveSecondaryGlassButton()
                    .controlSize(.small)
                    .help("Open System Settings")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .permissionCardSurface()
    }
}

public extension View {
    @ViewBuilder
    func skydiveSecondaryGlassButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .buttonStyle(.glass)
        } else {
            self
                .buttonStyle(.bordered)
        }
        #else
        self
            .buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder
    func skydiveProminentGlassButton(
        tint: Color = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)
    ) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .buttonStyle(.glassProminent)
                .tint(tint)
        } else {
            self
                .buttonStyle(.borderedProminent)
                .tint(tint)
        }
        #else
        self
            .buttonStyle(.borderedProminent)
            .tint(tint)
        #endif
    }
}

private extension View {
    @ViewBuilder
    func permissionCardSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: PermissionRowTransitionGeometry.defaultSourceCornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .glassEffect(.regular, in: shape)
                .clipShape(shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.85)
                )
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
                )
        }
        #else
        self
            .background(.regularMaterial, in: shape)
            .overlay(
                shape
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
            )
        #endif
    }
}

// MARK: - Live Screen-Space Frame Probe

/// Lightweight non-interactive `NSViewRepresentable` that reports a permission row's live
/// AppKit screen-space `CGRect` into `PermissionRowSourceRegistry` for cross-window transitions.
public struct PermissionRowScreenFrameProbe: NSViewRepresentable {
    public let kind: SkydivePermissionKind
    public let registry: PermissionRowSourceRegistry

    public init(kind: SkydivePermissionKind, registry: PermissionRowSourceRegistry) {
        self.kind = kind
        self.registry = registry
    }

    public func makeNSView(context: Context) -> PermissionRowScreenFrameProbeView {
        let view = PermissionRowScreenFrameProbeView()
        view.configure(kind: kind, registry: registry)
        return view
    }

    public func updateNSView(_ nsView: PermissionRowScreenFrameProbeView, context: Context) {
        nsView.configure(kind: kind, registry: registry)
        nsView.reportCurrentScreenFrame()
    }
}

@MainActor
public final class PermissionRowScreenFrameProbeView: NSView {
    private var kind: SkydivePermissionKind = .screenRecording
    private weak var registry: PermissionRowSourceRegistry?
    private var windowObservers: [NSObjectProtocol] = []

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let observers = windowObservers
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        removeWindowObservers()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installWindowObservers(for: window)
        reportCurrentScreenFrame()
    }

    public override func layout() {
        super.layout()
        reportCurrentScreenFrame()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reportCurrentScreenFrame()
    }

    public override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        reportCurrentScreenFrame()
    }

    func configure(kind: SkydivePermissionKind, registry: PermissionRowSourceRegistry) {
        self.kind = kind
        self.registry = registry
    }

    func reportCurrentScreenFrame() {
        guard let window, window.isVisible, bounds.width > 1, bounds.height > 1 else { return }
        let rectInWindow = convert(bounds, to: nil)
        let screenRect = window.convertToScreen(rectInWindow)
        registry?.register(frame: screenRect, for: kind)
    }

    private func installWindowObservers(for targetWindow: NSWindow?) {
        removeWindowObservers()
        guard let targetWindow else { return }
        let names: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didChangeScreenNotification
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: targetWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reportCurrentScreenFrame()
                }
            }
            windowObservers.append(token)
        }
    }

    private func removeWindowObservers() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }
}
