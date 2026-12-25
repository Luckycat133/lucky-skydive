import AppKit
import SwiftUI

// MARK: - Draggable Application Tile (NSDraggingSource)

@MainActor
public final class DraggableApplicationView: NSView, NSDraggingSource {
    public var applicationBundleURL: URL {
        didSet { reloadApplicationMetadata() }
    }
    public var dockSide: SystemSettingsDockSide = .right {
        didSet { updateDirectionIndicator() }
    }
    public var onDragStarted: (() -> Void)?
    public var onDragEnded: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: PermissionSidebarGuide.prefersChineseUI() ? "拖入系统设置列表" : "Drag into System Settings")
    private let directionImageView = NSImageView()
    private let gripImageView = NSImageView()

    private var dragOrigin: NSPoint?
    private var didStartDrag = false
    private var isHovered = false {
        didSet { updateAppearance() }
    }
    private var trackingAreaRef: NSTrackingArea?

    public init(
        applicationBundleURL: URL = Bundle.main.bundleURL,
        dockSide: SystemSettingsDockSide = .right,
        onDragStarted: (() -> Void)? = nil,
        onDragEnded: (() -> Void)? = nil
    ) {
        self.applicationBundleURL = applicationBundleURL
        self.dockSide = dockSide
        self.onDragStarted = onDragStarted
        self.onDragEnded = onDragEnded
        super.init(frame: NSRect(x: 0, y: 0, width: 268, height: 58))
        setupViews()
        reloadApplicationMetadata()
        updateDirectionIndicator()
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 58)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    public override func mouseDown(with event: NSEvent) {
        dragOrigin = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        NSCursor.closedHand.push()
    }

    public override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        didStartDrag = false
        NSCursor.pop()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag else { return }
        let current = convert(event.locationInWindow, from: nil)
        if let origin = dragOrigin {
            let dx = current.x - origin.x
            let dy = current.y - origin.y
            guard hypot(dx, dy) >= 3 else { return }
        }

        didStartDrag = true
        let draggingItem = NSDraggingItem(pasteboardWriter: applicationBundleURL as NSURL)
        let previewImage = renderDragPreviewImage()
        let previewSize = previewImage.size
        let previewOrigin = NSPoint(
            x: current.x - previewSize.width * 0.5,
            y: current.y - previewSize.height * 0.5
        )
        draggingItem.setDraggingFrame(NSRect(origin: previewOrigin, size: previewSize), contents: previewImage)

        beginDraggingSession(with: [draggingItem], event: event, source: self)
        onDragStarted?()
    }

    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .generic]
    }

    public func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        didStartDrag = false
        dragOrigin = nil
        NSCursor.pop()
        onDragEnded?()
    }

    private func setupViews() {
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        gripImageView.translatesAutoresizingMaskIntoConstraints = false
        gripImageView.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "Drag handle")
        gripImageView.contentTintColor = .tertiaryLabelColor

        directionImageView.translatesAutoresizingMaskIntoConstraints = false
        directionImageView.contentTintColor = NSColor(calibratedRed: 0.21, green: 0.45, blue: 0.98, alpha: 1.0)

        addSubview(iconView)
        addSubview(textStack)
        addSubview(gripImageView)
        addSubview(directionImageView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: gripImageView.leadingAnchor, constant: -8),

            directionImageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            directionImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            directionImageView.widthAnchor.constraint(equalToConstant: 18),
            directionImageView.heightAnchor.constraint(equalToConstant: 18),

            gripImageView.trailingAnchor.constraint(equalTo: directionImageView.leadingAnchor, constant: -6),
            gripImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            gripImageView.widthAnchor.constraint(equalToConstant: 14),
            gripImageView.heightAnchor.constraint(equalToConstant: 14)
        ])
    }

    private func reloadApplicationMetadata() {
        let appIcon = NSWorkspace.shared.icon(forFile: applicationBundleURL.path)
        appIcon.size = NSSize(width: 36, height: 36)
        iconView.image = appIcon
        titleLabel.stringValue = Self.displayName(for: applicationBundleURL)
    }

    private func updateDirectionIndicator() {
        let symbol = dockSide == .right ? "arrow.left.circle.fill" : "arrow.right.circle.fill"
        directionImageView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Drag toward System Settings")
    }

    private func updateAppearance() {
        let cobalt = NSColor(calibratedRed: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0)
        layer?.backgroundColor = (isHovered
            ? cobalt.withAlphaComponent(0.18)
            : cobalt.withAlphaComponent(0.11)).cgColor
        layer?.borderColor = (isHovered
            ? cobalt.withAlphaComponent(0.55)
            : cobalt.withAlphaComponent(0.32)).cgColor
    }

    private func renderDragPreviewImage() -> NSImage {
        let size = NSSize(width: 196, height: 48)
        let appIcon = NSWorkspace.shared.icon(forFile: applicationBundleURL.path)
        let name = Self.displayName(for: applicationBundleURL)

        return NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13)
            NSColor(calibratedRed: 0.14, green: 0.24, blue: 0.54, alpha: 0.92).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 1.2
            path.stroke()

            appIcon.draw(
                in: NSRect(x: 10, y: 8, width: 32, height: 32),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            (name as NSString).draw(at: NSPoint(x: 50, y: 16), withAttributes: attrs)
            return true
        }
    }

    private static func displayName(for url: URL) -> String {
        if let bundle = Bundle(url: url),
           let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
           !displayName.isEmpty {
            return displayName
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Skydive" : stem
    }
}

public struct HostedDraggableApplicationView: NSViewRepresentable {
    public var applicationBundleURL: URL
    public var dockSide: SystemSettingsDockSide
    public var onDragStarted: (() -> Void)?
    public var onDragEnded: (() -> Void)?

    public init(
        applicationBundleURL: URL = Bundle.main.bundleURL,
        dockSide: SystemSettingsDockSide = .right,
        onDragStarted: (() -> Void)? = nil,
        onDragEnded: (() -> Void)? = nil
    ) {
        self.applicationBundleURL = applicationBundleURL
        self.dockSide = dockSide
        self.onDragStarted = onDragStarted
        self.onDragEnded = onDragEnded
    }

    public func makeNSView(context: Context) -> DraggableApplicationView {
        DraggableApplicationView(
            applicationBundleURL: applicationBundleURL,
            dockSide: dockSide,
            onDragStarted: onDragStarted,
            onDragEnded: onDragEnded
        )
    }

    public func updateNSView(_ nsView: DraggableApplicationView, context: Context) {
        if nsView.applicationBundleURL != applicationBundleURL {
            nsView.applicationBundleURL = applicationBundleURL
        }
        if nsView.dockSide != dockSide {
            nsView.dockSide = dockSide
        }
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
    }
}

// MARK: - Docked Floating Accessory Panel

@MainActor
public final class SystemSettingsAccessoryWindow: NSPanel {
    private let hostingView: NSHostingView<SystemSettingsAccessoryContentView>
    public static let panelWidth: CGFloat = 304
    public static let cornerRadius: CGFloat = PermissionRowTransitionGeometry.defaultDestinationCornerRadius

    public init(coordinator: SystemSettingsAccessCoordinator) {
        let rootView = SystemSettingsAccessoryContentView(coordinator: coordinator)
        self.hostingView = NSHostingView(rootView: rootView)

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 420))
        container.wantsLayer = true
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        contentView = container
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public func preferredPanelSize() -> CGSize {
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let height = min(max(fitting.height, 340), 560)
        return CGSize(width: Self.panelWidth, height: height)
    }

    /// Positions and reveals the interactive panel immediately at the landing frame of a flying transition.
    public func revealFromTransition(frame: CGRect) {
        setFrame(frame, display: true, animate: false)
        alphaValue = 1.0
        if !isVisible {
            orderFrontRegardless()
        }
    }
}

// MARK: - Animated Directional Hint Arrow Window

@MainActor
public final class PermissionGuideArrowWindow: NSPanel {
    public init(coordinator: SystemSettingsAccessCoordinator) {
        let rootView = PermissionGuideArrowOverlayView(coordinator: coordinator)
        let hostingView = NSHostingView(rootView: rootView)

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 44, height: 36),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        contentView = hostingView
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

private struct PermissionGuideArrowOverlayView: View {
    @Bindable var coordinator: SystemSettingsAccessCoordinator
    @State private var pulse = false

    private var dockSide: SystemSettingsDockSide {
        coordinator.dockGeometry?.dockSide ?? .right
    }

    private var isDragging: Bool {
        coordinator.guide.isDraggingApplication
    }

    var body: some View {
        let symbol = dockSide == .right ? "arrowshape.left.fill" : "arrowshape.right.fill"
        let travel: CGFloat = dockSide == .right ? -5 : 5

        Image(systemName: symbol)
            .font(.system(size: isDragging ? 22 : 19, weight: .bold))
            .foregroundStyle(
                LinearGradient(
                    colors: [
                        Color(red: 0.34, green: 0.80, blue: 1.0),
                        Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .shadow(color: Color(red: 0.25, green: 0.65, blue: 1.0).opacity(0.65), radius: 8)
            .offset(x: pulse ? travel : 0)
            .scaleEffect(pulse ? 1.08 : 0.94)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}

// MARK: - SwiftUI Accessory Content & Sidebar Instructions

private struct SystemSettingsAccessoryContentView: View {
    @Bindable var coordinator: SystemSettingsAccessCoordinator

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    private var dockSide: SystemSettingsDockSide {
        coordinator.dockGeometry?.dockSide ?? .right
    }

    var body: some View {
        let guide = coordinator.guide
        let snapshot = coordinator.currentSnapshot

        VStack(alignment: .leading, spacing: 14) {
            // Header bar: Back button + core permission progress pills
            HStack(spacing: 8) {
                PermissionGuideBackButton {
                    coordinator.dismissGuide(reactivateSkydive: true)
                }

                Spacer(minLength: 4)

                CorePermissionPill(
                    label: PermissionSidebarGuide.prefersChineseUI() ? "录屏" : "Screen",
                    symbol: "rectangle.dashed.badge.record",
                    isGranted: snapshot.screenRecording,
                    isActive: guide.permission == .screenRecording
                ) {
                    coordinator.switchPermission(to: .screenRecording)
                }

                CorePermissionPill(
                    label: PermissionSidebarGuide.prefersChineseUI() ? "控制" : "Control",
                    symbol: "accessibility",
                    isGranted: snapshot.accessibility,
                    isActive: guide.permission == .accessibility
                ) {
                    coordinator.switchPermission(to: .accessibility)
                }
            }

            // Permission hero row
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((guide.stage == .granted ? Color.green : cobalt).opacity(0.22))
                        .frame(width: 40, height: 40)
                    Image(systemName: guide.stage == .granted ? "checkmark.circle.fill" : guide.permission.symbolName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(guide.stage == .granted ? Color.green : Color(red: 0.48, green: 0.78, blue: 1.0))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(guide.localizedHeadlineTitle)
                        .font(.system(size: 14.5, weight: .bold))
                    Text(guide.localizedStatusSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(guide.stage == .granted ? .green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if guide.stage == .granted {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.green)
                    Text(PermissionSidebarGuide.prefersChineseUI() ? "授权已确认 — 正在自动继续…" : "Access confirmed — continuing automatically…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            } else {
                // Real NSDraggingSource tile to drag Skydive.app directly onto System Settings
                HostedDraggableApplicationView(
                    applicationBundleURL: Bundle.main.bundleURL,
                    dockSide: dockSide,
                    onDragStarted: { coordinator.setDraggingApplication(true) },
                    onDragEnded: { coordinator.setDraggingApplication(false) }
                )
                .frame(height: 58)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named("accessoryPanel")).midY
                } action: { _, newMidY in
                    coordinator.updateDraggableTileMidY(newMidY)
                }
            }

            SidebarInstructions(
                guide: guide,
                onToggleRecovery: { coordinator.toggleExistingEntryRecovery() },
                onRevealInFinder: { coordinator.revealApplicationInFinder() },
                onResetStaleEntry: { coordinator.resetStaleTCCEntryForCurrentPermission() }
            )
        }
        .padding(16)
        .frame(width: SystemSettingsAccessoryWindow.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .coordinateSpace(name: "accessoryPanel")
        .accessoryLiquidGlassSurface()
    }
}

public struct PermissionGuideBackButton: View {
    public var action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10.5, weight: .bold))
                Text(PermissionSidebarGuide.prefersChineseUI() ? "返回" : "Back")
                    .font(.system(size: 11.5, weight: .semibold))
            }
        }
        .skydiveSecondaryGlassButton()
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .help(PermissionSidebarGuide.prefersChineseUI() ? "关闭引导并返回 Skydive" : "Close guide and return to Skydive")
    }
}

private struct CorePermissionPill: View {
    let label: String
    let symbol: String
    let isGranted: Bool
    let isActive: Bool
    let action: () -> Void

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    var body: some View {
        if isActive {
            pillButton
                .skydiveProminentGlassButton(tint: cobalt)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        } else {
            pillButton
                .skydiveSecondaryGlassButton()
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
    }

    private var pillButton: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isGranted ? "checkmark.circle.fill" : symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        isGranted
                            ? (isActive ? Color(red: 0.65, green: 1.0, blue: 0.76) : Color.green)
                            : (isActive ? Color.white : Color.secondary)
                    )
                Text(label)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? Color.white : Color.primary)
            }
        }
    }
}

public struct SidebarInstructions: View {
    public var guide: PermissionSidebarGuide
    public var onToggleRecovery: () -> Void
    public var onRevealInFinder: () -> Void
    public var onResetStaleEntry: () -> Void

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    public init(
        guide: PermissionSidebarGuide,
        onToggleRecovery: @escaping () -> Void,
        onRevealInFinder: @escaping () -> Void,
        onResetStaleEntry: @escaping () -> Void = {}
    ) {
        self.guide = guide
        self.onToggleRecovery = onToggleRecovery
        self.onRevealInFinder = onRevealInFinder
        self.onResetStaleEntry = onResetStaleEntry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(guide.localizedSteps) { step in
                HStack(alignment: .top, spacing: 9) {
                    stepBadge(for: step)

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(step.title)
                                .font(.system(size: 12, weight: step.isActive ? .semibold : .medium))
                                .foregroundStyle(step.isActive || step.isCompleted ? .primary : .secondary)

                            if step.id == 2 && guide.stage == .authentication {
                                Image(systemName: guide.offersTouchID ? "touchid" : "lock.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.34, green: 0.80, blue: 1.0))
                                    .symbolEffect(.pulse, isActive: true)
                            }
                        }

                        Text(step.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    step.isActive
                        ? cobalt.opacity(0.14)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }

            Divider()
                .opacity(0.45)

            VStack(alignment: .leading, spacing: 6) {
                Button(action: onToggleRecovery) {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(guide.localizedExistingEntryRecoveryTitle)
                            .font(.system(size: 11, weight: .semibold))
                        Spacer(minLength: 4)
                        Image(systemName: guide.showsExistingEntryRecovery ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if guide.showsExistingEntryRecovery {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(guide.localizedExistingEntryRecoveryMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            Button(action: onResetStaleEntry) {
                                Label(PermissionSidebarGuide.prefersChineseUI() ? "清除旧签名记录" : "Clear Stale Entry", systemImage: "arrow.counterclockwise")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .skydiveSecondaryGlassButton()
                            .controlSize(.mini)

                            Button(action: onRevealInFinder) {
                                Label(PermissionSidebarGuide.prefersChineseUI() ? "在访达中显示" : "Reveal App", systemImage: "folder")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .skydiveSecondaryGlassButton()
                            .controlSize(.mini)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func stepBadge(for step: PermissionSidebarGuide.InstructionStep) -> some View {
        ZStack {
            Circle()
                .fill(
                    step.isCompleted
                        ? Color.green.opacity(0.22)
                        : (step.isActive ? cobalt.opacity(0.28) : Color.primary.opacity(0.09))
                )
                .frame(width: 20, height: 20)

            if step.isCompleted {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.green)
            } else {
                Text("\(step.id)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(step.isActive ? Color(red: 0.48, green: 0.80, blue: 1.0) : .secondary)
            }
        }
        .padding(.top, 1)
    }
}

private extension View {
    @ViewBuilder
    func accessoryLiquidGlassSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: SystemSettingsAccessoryWindow.cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.32),
                    in: shape
                )
                .glassEffect(.regular, in: shape)
                .clipShape(shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.9)
                )
        } else {
            self
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.32),
                    in: shape
                )
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 1.0)
                )
        }
        #else
        self
            .background(
                Color(nsColor: .windowBackgroundColor).opacity(0.32),
                in: shape
            )
            .background(.regularMaterial, in: shape)
            .overlay(
                shape
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 1.0)
            )
        #endif
    }
}
