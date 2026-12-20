import AppKit
import MetalKit
import QuartzCore
import SwiftUI

// MARK: - SubmittedInk.metal Wiring & GPU Dissolve Sweep (`SubmitMotion`)

/// Uniform buffer matching `SubmittedInkUniforms` in `SubmittedInk.metal`.
public struct SubmittedInkUniforms: Sendable, Equatable {
    public var time: Float
    public var _pad0: Float = 0
    public var center: SIMD2<Float>
    public var rightExtent: Float
    public var sourceHeight: Float
    public var headerHeight: Float
    public var widthScale: Float
    public var layout: SIMD3<Float>

    public init(
        time: Float = 0,
        center: SIMD2<Float> = SIMD2<Float>(0.5, 0.24),
        rightExtent: Float = 0.75,
        sourceHeight: Float = 42,
        headerHeight: Float = 32,
        widthScale: Float = 0.62,
        layout: SIMD3<Float> = SIMD3<Float>(340, 42, 21)
    ) {
        self.time = time
        self.center = center
        self.rightExtent = rightExtent
        self.sourceHeight = sourceHeight
        self.headerHeight = headerHeight
        self.widthScale = widthScale
        self.layout = layout
    }
}

/// Loads and compiles `SubmittedInk.metal` from `Bundle.module`.
public enum SubmittedInkShaderLoader {
    public enum LoaderError: Error, LocalizedError {
        case resourceNotFound
        case missingFunctions

        public var errorDescription: String? {
            switch self {
            case .resourceNotFound: return "SubmittedInk.metal was not found in Bundle.module."
            case .missingFunctions: return "submittedInkVertex or submittedInkFragment missing from compiled library."
            }
        }
    }

    public static func shaderURL() -> URL? {
        Bundle.module.url(forResource: "SubmittedInk", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "SubmittedInk", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "SubmittedInk", withExtension: "metal")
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
            let vertexFn = library.makeFunction(name: "submittedInkVertex"),
            let fragmentFn = library.makeFunction(name: "submittedInkFragment")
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

/// Real-time `MTKView` driving `SubmittedInk.metal` (`submittedInkVertex` + `submittedInkFragment`)
/// over a rasterized snapshot of the submitted prompt string when the user presses Return.
@MainActor
public final class SubmittedInkMetalView: MTKView, MTKViewDelegate {
    public var uniforms = SubmittedInkUniforms()

    public var isPipelineReady: Bool {
        pipelineState != nil
    }

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var sourceTexture: MTLTexture?
    private var animationStartTime: CFTimeInterval = 0
    private var animationDuration: CFTimeInterval = 0.42
    private var isPlaying = false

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
        isHidden = true
        delegate = self

        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        pipelineState = try? SubmittedInkShaderLoader.makeRenderPipeline(device: device, pixelFormat: colorPixelFormat)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public func playDissolve(text: String, duration: CFTimeInterval = 0.42) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !trimmed.isEmpty,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            let device,
            pipelineState != nil,
            bounds.width > 8,
            bounds.height > 8
        else {
            stopDissolve()
            return
        }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        guard let (tex, rightExtent) = makePromptTexture(device: device, text: trimmed, size: bounds.size, scale: scale) else {
            stopDissolve()
            return
        }

        sourceTexture = tex
        animationDuration = max(0.18, duration)
        animationStartTime = CACurrentMediaTime()
        uniforms = SubmittedInkUniforms(
            time: 0,
            center: SIMD2<Float>(0.5, 0.24),
            rightExtent: rightExtent,
            sourceHeight: Float(bounds.height),
            headerHeight: 32.0,
            widthScale: 0.62,
            layout: SIMD3<Float>(Float(bounds.width), Float(bounds.height), Float(bounds.height * 0.5))
        )
        isPlaying = true
        isHidden = false
        isPaused = false
    }

    public func stopDissolve() {
        isPlaying = false
        isPaused = true
        isHidden = true
        sourceTexture = nil
    }

    private func makePromptTexture(
        device: MTLDevice,
        text: String,
        size: CGSize,
        scale: CGFloat
    ) -> (MTLTexture, Float)? {
        let pxW = max(16, Int(ceil(size.width * scale)))
        let pxH = max(16, Int(ceil(size.height * scale)))
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: pxW * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ),
            let data = ctx.data
        else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.scaleBy(x: scale, y: scale)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrStr.size()
        let drawRect = CGRect(
            x: 20,
            y: max(4, (size.height - min(size.height - 8, textSize.height)) * 0.5),
            width: max(40, size.width - 68),
            height: min(size.height - 8, max(20, textSize.height))
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        attrStr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: pxW,
            height: pxH,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, pxW, pxH),
            mipmapLevel: 0,
            withBytes: data,
            bytesPerRow: pxW * 4
        )

        let rightExtent = Float(min(1.0, max(0.18, (20.0 + min(drawRect.width, textSize.width)) / max(1.0, size.width))))
        return (texture, rightExtent)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard isPlaying else { return }
        let elapsed = CACurrentMediaTime() - animationStartTime
        let progress = Float(max(0.0, min(1.0, elapsed / animationDuration)))
        uniforms.time = progress

        guard
            let pipelineState,
            let sourceTexture,
            let commandQueue,
            let drawable = currentDrawable,
            let passDescriptor = currentRenderPassDescriptor,
            let cmdBuf = commandQueue.makeCommandBuffer(),
            let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDescriptor)
        else {
            stopDissolve()
            return
        }

        var u = uniforms
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SubmittedInkUniforms>.stride, index: 0)
        encoder.setFragmentTexture(sourceTexture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()

        if progress >= 1.0 {
            stopDissolve()
        }
    }
}

/// SwiftUI bridge hosting `SubmittedInkMetalView` over the composer capsule.
struct SubmittedInkOverlayView: NSViewRepresentable {
    var text: String
    var trigger: Int

    final class Coordinator {
        var lastTrigger: Int = 0
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SubmittedInkMetalView {
        SubmittedInkMetalView()
    }

    func updateNSView(_ nsView: SubmittedInkMetalView, context: Context) {
        if trigger != context.coordinator.lastTrigger {
            context.coordinator.lastTrigger = trigger
            nsView.playDissolve(text: text)
        }
    }
}

// MARK: - Dock Swipe-Up Gesture (`ComposerDockSwipe`)

/// Lightweight trackpad swipe-up monitor near the macOS Dock edge when Skydive is docked and
/// the Composer is hidden. Uses `.scrollWheel` events only (requires zero extra privacy permissions)
/// and automatically tears down monitors on `stop()` / `deinit`.
@MainActor
public final class ComposerDockSwipeMonitor {
    private let isComposerVisible: () -> Bool
    private let onSwipeUpLaunch: () -> Void

    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var localMonitor: Any?

    private var accumulatedInwardDelta: CGFloat = 0
    private var lastEventTime: CFTimeInterval = 0
    private var lastTriggerTime: CFTimeInterval = 0

    private let triggerThreshold: CGFloat = 42
    private let gestureTimeout: CFTimeInterval = 0.45
    private let cooldownSeconds: CFTimeInterval = 0.80

    public init(
        isComposerVisible: @escaping () -> Bool,
        onSwipeUpLaunch: @escaping () -> Void
    ) {
        self.isComposerVisible = isComposerVisible
        self.onSwipeUpLaunch = onSwipeUpLaunch
    }

    deinit {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    public func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            Task { @MainActor in
                self?.handleScrollWheel(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            Task { @MainActor in
                self?.handleScrollWheel(event)
            }
            return event
        }
    }

    public func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        accumulatedInwardDelta = 0
    }

    private func handleScrollWheel(_ event: NSEvent) {
        guard NSApp?.activationPolicy() == .regular else { return }
        guard !isComposerVisible() else {
            accumulatedInwardDelta = 0
            return
        }
        guard event.hasPreciseScrollingDeltas, event.momentumPhase == [] else { return }

        let now = CACurrentMediaTime()
        if now - lastTriggerTime < cooldownSeconds {
            return
        }

        if event.phase == .ended || event.phase == .cancelled {
            accumulatedInwardDelta = 0
            return
        }

        if event.phase == .began || now - lastEventTime > gestureTimeout {
            accumulatedInwardDelta = 0
        }
        lastEventTime = now

        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            return
        }

        let anchor = ComposerDockAnchor.resolve(on: screen)
        guard isPointerInDockLaunchZone(mouse, anchor: anchor, screen: screen) else {
            return
        }

        let inwardDelta = inwardSwipeDelta(for: event, edge: anchor.edge)
        guard inwardDelta > 0 else {
            if inwardDelta < -8 {
                accumulatedInwardDelta = 0
            }
            return
        }

        accumulatedInwardDelta += inwardDelta
        if accumulatedInwardDelta >= triggerThreshold {
            accumulatedInwardDelta = 0
            lastTriggerTime = now
            onSwipeUpLaunch()
        }
    }

    private func isPointerInDockLaunchZone(_ point: CGPoint, anchor: DockAnchorResolution, screen: NSScreen) -> Bool {
        if anchor.isLiveAXTile {
            let expanded = anchor.tileRect.insetBy(dx: -28, dy: -32)
            return expanded.contains(point)
        }
        let frame = screen.frame
        let edgeBand: CGFloat = 96
        switch anchor.edge {
        case .bottom:
            return point.y <= frame.minY + edgeBand
        case .left:
            return point.x <= frame.minX + edgeBand
        case .right:
            return point.x >= frame.maxX - edgeBand
        }
    }

    private func inwardSwipeDelta(for event: NSEvent, edge: DockEdge) -> CGFloat {
        switch edge {
        case .bottom:
            // Convert scrollingDeltaY into physical upward finger travel regardless of Natural Scrolling.
            return event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        case .left:
            return event.isDirectionInvertedFromDevice ? -event.scrollingDeltaX : event.scrollingDeltaX
        case .right:
            return event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        }
    }
}

