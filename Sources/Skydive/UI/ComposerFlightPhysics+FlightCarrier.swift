import AppKit
import MetalKit
import QuartzCore
import SwiftUI

// MARK: - DockMotionBlur.metal Wiring & Real-Time Flight Carrier

/// Uniform buffer matching `MotionBlurUniforms` in `DockMotionBlur.metal`.
public struct MotionBlurUniforms: Sendable, Equatable {
    public var velocity: SIMD2<Float>
    public var shutter: Float
    public var fadeEdges: Float

    public init(velocity: SIMD2<Float> = .zero, shutter: Float = 0.88, fadeEdges: Float = 1.0) {
        self.velocity = velocity
        self.shutter = shutter
        self.fadeEdges = fadeEdges
    }

    /// Converts screen-space velocity (pt/s, AppKit y-up) into normalized UV displacement for
    /// `DockMotionBlur.metal`'s 21-tap directional Gaussian shutter blur.
    public static func from(
        screenVelocity: CGVector,
        carrierSize: CGSize,
        shutterInterval: Float = 1.0 / 28.0,
        shutter: Float = 0.88,
        fadeEdges: Float = 1.0
    ) -> MotionBlurUniforms {
        let width = max(Float(carrierSize.width), 1)
        let height = max(Float(carrierSize.height), 1)
        var uvVel = SIMD2<Float>(
            Float(screenVelocity.dx) * shutterInterval / width,
            -Float(screenVelocity.dy) * shutterInterval / height
        )
        let mag = simd_length(uvVel)
        let maxDisplacement: Float = 0.36
        if mag > maxDisplacement, mag > 1e-6 {
            uvVel *= (maxDisplacement / mag)
        }
        return MotionBlurUniforms(velocity: uvVel, shutter: shutter, fadeEdges: fadeEdges)
    }
}

/// Loads and compiles `DockMotionBlur.metal` from `Bundle.module`.
public enum DockMotionBlurShaderLoader {
    public enum LoaderError: Error, LocalizedError {
        case resourceNotFound
        case missingFunctions

        public var errorDescription: String? {
            switch self {
            case .resourceNotFound: return "DockMotionBlur.metal was not found in Bundle.module."
            case .missingFunctions: return "dockMotionBlurVertex or dockMotionBlurFragment missing from compiled library."
            }
        }
    }

    public static func shaderURL() -> URL? {
        Bundle.module.url(forResource: "DockMotionBlur", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "DockMotionBlur", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "DockMotionBlur", withExtension: "metal")
    }

    public static func loadSource() throws -> String {
        guard let url = shaderURL() else {
            throw LoaderError.resourceNotFound
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        let source = try loadSource()
        return try device.makeLibrary(source: source, options: nil)
    }

    public static func makeRenderPipeline(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws -> MTLRenderPipelineState {
        let library = try makeLibrary(device: device)
        guard
            let vertexFn = library.makeFunction(name: "dockMotionBlurVertex"),
            let fragmentFn = library.makeFunction(name: "dockMotionBlurFragment")
        else {
            throw LoaderError.missingFunctions
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// Real-time `MTKView` driving `DockMotionBlur.metal` (`dockMotionBlurVertex` + `dockMotionBlurFragment`)
/// over an uploaded 6-petal icy-cyan cloud Blossom `MTLTexture` during Dock-to-screen flights.
@MainActor
public final class DockMotionBlurMetalView: MTKView, MTKViewDelegate {
    public var uniforms = MotionBlurUniforms()
    /// Normalized scale (0.35…1.0) applied to the centered Metal viewport so the flying Blossom
    /// smoothly interpolates between Dock tile size and Launcher Blossom size.
    public var blossomScale: CGFloat = 1.0
    /// Optional per-frame hook invoked right before encoding, keeping window position and GPU
    /// velocity uniforms synchronized at display refresh rate.
    public var onBeforeDraw: (() -> Void)?

    public var isPipelineReady: Bool {
        pipelineState != nil && blossomTexture != nil
    }

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var blossomTexture: MTLTexture?

    public override init(frame frameRect: NSRect, device: MTLDevice?) {
        let mtlDevice = device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
    }

    public required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configureMetal()
    }

    private func configureMetal() {
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        framebufferOnly = true
        preferredFramesPerSecond = 120
        enableSetNeedsDisplay = false
        isPaused = true
        delegate = self

        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        pipelineState = try? DockMotionBlurShaderLoader.makeRenderPipeline(device: device, pixelFormat: colorPixelFormat)
        blossomTexture = SixPetalBlossomArtwork.makeMetalTexture(device: device, pixelSize: 256)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        onBeforeDraw?()

        guard
            let pipelineState,
            let blossomTexture,
            let commandQueue,
            let drawable = currentDrawable,
            let passDescriptor = currentRenderPassDescriptor,
            let cmdBuf = commandQueue.makeCommandBuffer(),
            let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDescriptor)
        else {
            return
        }

        let clampedScale = Double(max(0.25, min(1.15, blossomScale)))
        let pxSize = drawableSize
        guard pxSize.width > 1, pxSize.height > 1 else {
            encoder.endEncoding()
            return
        }
        let vw = pxSize.width * clampedScale
        let vh = pxSize.height * clampedScale
        encoder.setViewport(MTLViewport(
            originX: (pxSize.width - vw) * 0.5,
            originY: (pxSize.height - vh) * 0.5,
            width: vw,
            height: vh,
            znear: 0,
            zfar: 1
        ))

        var u = uniforms
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&u, length: MemoryLayout<MotionBlurUniforms>.stride, index: 0)
        encoder.setFragmentTexture(blossomTexture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

// MARK: - Dock Anchor & Flight Trajectory

public enum DockEdge: String, Sendable, Equatable {
    case bottom
    case left
    case right
}

public struct DockAnchorResolution: Sendable, Equatable {
    public let tileRect: CGRect
    public let edge: DockEdge
    public let isLiveAXTile: Bool

    public init(tileRect: CGRect, edge: DockEdge, isLiveAXTile: Bool) {
        self.tileRect = tileRect
        self.edge = edge
        self.isLiveAXTile = isLiveAXTile
    }
}

/// Resolves the Dock edge and Skydive's real Dock tile screen `CGRect` via Accessibility,
/// with a graceful screen-edge fallback when AX isn't granted or Skydive runs in `.accessory` mode.
@MainActor
public enum ComposerDockAnchor {
    /// Converts a CoreGraphics / Accessibility top-left-origin rectangle to AppKit bottom-left
    /// screen coordinates anchored to the primary display height.
    public nonisolated static func axRectToAppKit(_ axRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: axRect.origin.x,
            y: primaryScreenHeight - axRect.origin.y - axRect.size.height,
            width: axRect.size.width,
            height: axRect.size.height
        )
    }

    public static func detectDockEdge(on screen: NSScreen? = nil) -> DockEdge {
        if let raw = UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation")?.lowercased(),
           let parsed = DockEdge(rawValue: raw) {
            return parsed
        }
        guard let target = screen ?? NSScreen.screens.first ?? NSScreen.main else {
            return .bottom
        }
        let frame = target.frame
        let visible = target.visibleFrame
        if visible.minX - frame.minX > 8 { return .left }
        if frame.maxX - visible.maxX > 8 { return .right }
        return .bottom
    }

    public static func fallbackTileRect(edge: DockEdge, on screen: NSScreen? = nil) -> CGRect {
        let target = screen ?? NSScreen.main ?? NSScreen.screens.first
        let frame = target?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let side: CGFloat = 64
        switch edge {
        case .bottom:
            return CGRect(x: frame.midX - side / 2, y: frame.minY + 12, width: side, height: side)
        case .left:
            return CGRect(x: frame.minX + 12, y: frame.midY - side / 2, width: side, height: side)
        case .right:
            return CGRect(x: frame.maxX - side - 12, y: frame.midY - side / 2, width: side, height: side)
        }
    }

    /// Locates Skydive's Dock tile in AppKit screen coordinates.
    public static func resolve(appName: String = "Skydive", on screen: NSScreen? = nil) -> DockAnchorResolution {
        let edge = detectDockEdge(on: screen)
        guard
            NSApp?.activationPolicy() == .regular,
            AXIsProcessTrusted(),
            let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else {
            return DockAnchorResolution(
                tileRect: fallbackTileRect(edge: edge, on: screen),
                edge: edge,
                isLiveAXTile: false
            )
        }

        let dockElement = AXUIElementCreateApplication(dockApp.processIdentifier)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        let bundleName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? appName

        if let axRect = findDockItemRect(
            in: dockElement,
            matchingNames: [appName, bundleName],
            matchingURL: bundleURL
        ) {
            let appKitRect = axRectToAppKit(axRect, primaryScreenHeight: primaryHeight)
            return DockAnchorResolution(tileRect: appKitRect, edge: edge, isLiveAXTile: true)
        }

        return DockAnchorResolution(
            tileRect: fallbackTileRect(edge: edge, on: screen),
            edge: edge,
            isLiveAXTile: false
        )
    }

    /// Computes the Launcher panel's Blossom/capsule target rect in AppKit screen coordinates.
    public static func launcherBlossomTargetRect(
        session: DesktopSession,
        anchor: ComposerPlacementAnchor = .stored,
        on screen: NSScreen? = nil
    ) -> CGRect {
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)
        let panelWidth: CGFloat = 520
        let contentInset: CGFloat = 36
        let originX = anchor.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset)
        let midX = originX + panelWidth * 0.5
        let topEdge = visible.maxY - CGFloat(session.preferences.composerTopOffset)
        let side: CGFloat = 84
        return CGRect(x: midX - side * 0.5, y: topEdge - side * 0.72, width: side, height: side)
    }

    private static func findDockItemRect(
        in root: AXUIElement,
        matchingNames names: [String],
        matchingURL targetURL: URL
    ) -> CGRect? {
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var visited = 0
        let maxNodes = 400

        while !queue.isEmpty && visited < maxNodes {
            let (element, depth) = queue.removeFirst()
            visited += 1

            let role = copyStringAttribute(element, kAXRoleAttribute)
            let subrole = copyStringAttribute(element, kAXSubroleAttribute)
            if role == "AXDockItem" || subrole == "AXApplicationDockItem" {
                let title = copyStringAttribute(element, kAXTitleAttribute)
                let url = copyURLAttribute(element, kAXURLAttribute)?.standardizedFileURL
                let nameMatch = title.map { candidate in
                    names.contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
                } ?? false
                let urlMatch = (url != nil && url == targetURL)
                if nameMatch || urlMatch {
                    if let pos = copyPointAttribute(element, kAXPositionAttribute),
                       let size = copySizeAttribute(element, kAXSizeAttribute),
                       size.width > 8, size.height > 8 {
                        return CGRect(origin: pos, size: size)
                    }
                }
            }

            guard depth < 4 else { continue }
            var rawChildren: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &rawChildren) == .success,
               let children = rawChildren as? [AXUIElement] {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private static func copyStringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyURLAttribute(_ element: AXUIElement, _ attr: String) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
        if let url = value as? URL { return url }
        if let str = value as? String { return URL(string: str) }
        return nil
    }

    private static func copyPointAttribute(_ element: AXUIElement, _ attr: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeBitCast(ref, to: AXValue.self)
        guard AXValueGetType(axVal) == .cgPoint else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &pt) ? pt : nil
    }

    private static func copySizeAttribute(_ element: AXUIElement, _ attr: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeBitCast(ref, to: AXValue.self)
        guard AXValueGetType(axVal) == .cgSize else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &size) ? size : nil
    }
}

/// Pure spring-eased arc trajectory for Dock-to-screen and screen-to-Dock Blossom flights.
public struct DockFlightTrajectory: Sendable {
    public struct Sample: Sendable {
        public let center: CGPoint
        public let blossomSize: CGFloat
        public let velocity: CGVector
        public let progress: Double
        public let finished: Bool
    }

    public let startCenter: CGPoint
    public let endCenter: CGPoint
    public let startSize: CGFloat
    public let endSize: CGFloat
    public let duration: CFTimeInterval
    public let arcLift: CGFloat

    public init(from startRect: CGRect, to endRect: CGRect, duration: CFTimeInterval) {
        self.startCenter = CGPoint(x: startRect.midX, y: startRect.midY)
        self.endCenter = CGPoint(x: endRect.midX, y: endRect.midY)
        self.startSize = max(44, min(startRect.width, startRect.height))
        self.endSize = max(44, min(endRect.width, endRect.height))
        self.duration = max(0.12, duration)

        let dx = endCenter.x - startCenter.x
        let dy = endCenter.y - startCenter.y
        let dist = hypot(dx, dy)
        // Subtle lateral curve scaled by chord length so flights look buoyant rather than linear.
        let sign: CGFloat = dx >= 0 ? -1 : 1
        self.arcLift = sign * min(46, dist * 0.065)
    }

    public func sample(elapsed: CFTimeInterval, previousCenter: CGPoint, dt: CGFloat) -> Sample {
        let rawT = max(0.0, min(1.0, elapsed / duration))
        // Spring-eased curve: brisk launch, smooth deceleration with crisp settle.
        let power = 3.1
        let oneMinusT = max(0.0, 1.0 - rawT)
        let eased = 1.0 - pow(oneMinusT, power)
        let arc = sin(.pi * rawT) * Double(arcLift)

        let dx = endCenter.x - startCenter.x
        let dy = endCenter.y - startCenter.y
        let len = max(1, hypot(dx, dy))
        let perpX = -dy / len
        let perpY = dx / len

        let center = CGPoint(
            x: startCenter.x + dx * CGFloat(eased) + perpX * CGFloat(arc),
            y: startCenter.y + dy * CGFloat(eased) + perpY * CGFloat(arc)
        )
        let blossomSize = startSize + (endSize - startSize) * CGFloat(eased)

        // Exact analytic tangent velocity along the curved arc (eliminates frame-drop jitter
        // and delivers crisp directional motion blur streaks from launch through deceleration).
        let velocity: CGVector
        if rawT >= 1.0 {
            velocity = .zero
        } else {
            let dEasedDt = power * pow(oneMinusT, power - 1.0) / duration
            let dArcDt = (.pi * cos(.pi * rawT) * Double(arcLift)) / duration
            velocity = CGVector(
                dx: dx * CGFloat(dEasedDt) + perpX * CGFloat(dArcDt),
                dy: dy * CGFloat(dEasedDt) + perpY * CGFloat(dArcDt)
            )
        }
        _ = previousCenter
        _ = dt
        return Sample(
            center: center,
            blossomSize: blossomSize,
            velocity: velocity,
            progress: rawT,
            finished: rawT >= 1.0
        )
    }
}

/// Transparent borderless `NSPanel` hosting `DockMotionBlurMetalView` that flies the 6-petal
/// Blossom along a spring-eased arc between the macOS Dock tile and `LauncherPanel` at 60–120fps,
/// feeding instantaneous velocity into `DockMotionBlur.metal` for real directional shutter blur.
@MainActor
public final class DockFlightCarrierPanel {
    public static let shared = DockFlightCarrierPanel()

    private static let carrierSide: CGFloat = 208
    private static let blossomTextureFillFraction: CGFloat = 0.56

    private var panel: NSPanel?
    private var metalView: DockMotionBlurMetalView?
    private var trajectory: DockFlightTrajectory?
    private var flightStartTime: CFTimeInterval = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var lastCenter: CGPoint = .zero
    private var arrivalDockState: DockFlightState?
    private var completion: (@MainActor () -> Void)?
    private var flightGeneration: Int = 0

    public var isFlying: Bool { trajectory != nil }

    private init() {}

    public func flyTakeoff(
        from dockRect: CGRect,
        to launcherRect: CGRect,
        onArrival: @escaping @MainActor () -> Void
    ) {
        DockFlightCoordinator.shared.setState(.away)
        startFlight(
            from: dockRect,
            to: launcherRect,
            duration: 0.34,
            arrivalState: .away,
            onArrival: onArrival
        )
    }

    public func flyLanding(
        from launcherRect: CGRect,
        to dockRect: CGRect,
        onArrival: @escaping @MainActor () -> Void
    ) {
        DockFlightCoordinator.shared.setState(.landing)
        startFlight(
            from: launcherRect,
            to: dockRect,
            duration: 0.30,
            arrivalState: .seated,
            onArrival: onArrival
        )
    }

    public func cancelFlight() {
        flightGeneration &+= 1
        trajectory = nil
        arrivalDockState = nil
        completion = nil
        metalView?.isPaused = true
        metalView?.uniforms = MotionBlurUniforms(velocity: .zero, shutter: 0, fadeEdges: 0)
        panel?.orderOut(nil)
    }

    private func startFlight(
        from startRect: CGRect,
        to endRect: CGRect,
        duration: CFTimeInterval,
        arrivalState: DockFlightState,
        onArrival: @escaping @MainActor () -> Void
    ) {
        cancelFlight()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            DockFlightCoordinator.shared.setState(arrivalState)
            onArrival()
            return
        }

        ensurePanel()
        guard let panel, let metalView else {
            DockFlightCoordinator.shared.setState(arrivalState)
            onArrival()
            return
        }

        let traj = DockFlightTrajectory(from: startRect, to: endRect, duration: duration)
        let now = CACurrentMediaTime()
        trajectory = traj
        flightStartTime = now
        lastFrameTime = now
        lastCenter = traj.startCenter
        arrivalDockState = arrivalState
        completion = onArrival
        flightGeneration &+= 1
        let gen = flightGeneration

        positionCarrier(centeredAt: traj.startCenter, blossomSize: traj.startSize)
        // Seed the opening frame with initial launch velocity so takeoff streaks cleanly on frame 1.
        let initialSample = traj.sample(elapsed: 0, previousCenter: traj.startCenter, dt: 1.0 / 120.0)
        let initialQuadSide = max(64, Self.carrierSide * metalView.blossomScale)
        metalView.uniforms = MotionBlurUniforms.from(
            screenVelocity: initialSample.velocity,
            carrierSize: CGSize(width: initialQuadSide, height: initialQuadSide),
            shutterInterval: 1.0 / 22.0,
            shutter: 0.72,
            fadeEdges: 1.0
        )
        metalView.onBeforeDraw = { [weak self] in
            self?.stepFlight(expectedGeneration: gen)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        metalView.isPaused = false
    }

    private func stepFlight(expectedGeneration: Int) {
        guard expectedGeneration == flightGeneration, let traj = trajectory, let metalView else { return }

        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.05, max(0.001, now - lastFrameTime)))
        lastFrameTime = now

        let sample = traj.sample(elapsed: now - flightStartTime, previousCenter: lastCenter, dt: dt)
        lastCenter = sample.center

        positionCarrier(centeredAt: sample.center, blossomSize: sample.blossomSize)
        // Smooth shutter envelope: crisp ramp-in on launch, rich streak through mid-arc,
        // and clean taper over the final 24% so the Blossom lands razor-sharp.
        let launchRamp = Float(min(1.0, 0.55 + sample.progress / 0.08 * 0.45))
        let settleFade = Float(max(0.0, min(1.0, (1.0 - sample.progress) / 0.24)))
        let effectiveQuadSide = max(64, Self.carrierSide * metalView.blossomScale)
        metalView.uniforms = MotionBlurUniforms.from(
            screenVelocity: sample.velocity,
            carrierSize: CGSize(width: effectiveQuadSide, height: effectiveQuadSide),
            shutterInterval: 1.0 / 22.0,
            shutter: 0.96 * launchRamp * settleFade,
            fadeEdges: 1.0
        )

        if sample.finished {
            let finalState = arrivalDockState
            let arrival = completion
            cancelFlight()
            if let finalState {
                DockFlightCoordinator.shared.setState(finalState)
            }
            arrival?()
        }
    }

    private func positionCarrier(centeredAt center: CGPoint, blossomSize: CGFloat) {
        guard let panel, let metalView else { return }
        let origin = CGPoint(x: center.x - Self.carrierSide * 0.5, y: center.y - Self.carrierSide * 0.5)
        panel.setFrameOrigin(origin)
        let visualDiameterInFullQuad = Self.carrierSide * Self.blossomTextureFillFraction
        metalView.blossomScale = max(0.35, min(1.15, blossomSize / max(1, visualDiameterInFullQuad)))
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: Self.carrierSide, height: Self.carrierSide)
        let win = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false

        let view = DockMotionBlurMetalView(frame: NSRect(origin: .zero, size: rect.size))
        view.autoresizingMask = [.width, .height]
        win.contentView = view

        self.panel = win
        self.metalView = view
    }
}

