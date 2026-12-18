import AppKit
import Metal
import MetalKit
import SwiftUI

struct BlossomUniforms {
    var viewportSize: SIMD2<Float>
    var time: Float
    var voiceLevel: Float
    var speechLevel: Float
    var workingLevel: Float
    var orbProgress: Float
    var breathPhase: Float
    var showsCenterMark: Float
    var accentColor: SIMD4<Float>
}

/// Native Metal-backed 7-petal Liquid-Glass Blossom renderer mirroring `Skydive.BlossomMetalView`.
struct BlossomMetalSurface: NSViewRepresentable {
    var voiceActive: Bool
    var working: Bool
    var speechLevel: Float
    var isOrb: Bool
    var showsCenterMark: Bool = true
    var accentColor: Color = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    func makeNSView(context: Context) -> BlossomHostView {
        BlossomHostView()
    }

    func updateNSView(_ nsView: BlossomHostView, context: Context) {
        nsView.targetVoice = voiceActive ? 1.0 : 0.0
        nsView.targetWorking = working ? 1.0 : 0.0
        nsView.targetSpeech = speechLevel
        nsView.targetOrb = isOrb ? 1.0 : 0.0
        nsView.showsCenterMark = showsCenterMark ? 1.0 : 0.0

        let resolved = NSColor(accentColor).usingColorSpace(.sRGB) ?? NSColor.systemBlue
        nsView.accentRGBA = SIMD4<Float>(
            Float(resolved.redComponent),
            Float(resolved.greenComponent),
            Float(resolved.blueComponent),
            Float(resolved.alphaComponent)
        )
    }
}

final class BlossomHostView: MTKView, MTKViewDelegate {
    var targetVoice: Float = 0
    var targetWorking: Float = 0
    var targetSpeech: Float = 0
    var targetOrb: Float = 1
    var showsCenterMark: Float = 1
    var accentRGBA = SIMD4<Float>(53.0 / 255.0, 102.0 / 255.0, 240.0 / 255.0, 1.0)

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var startTime: CFTimeInterval = CACurrentMediaTime()

    private var smoothedVoice: Float = 0
    private var smoothedWorking: Float = 0
    private var smoothedSpeech: Float = 0
    private var smoothedOrb: Float = 1

    override init(frame frameRect: NSRect, device: MTLDevice?) {
        let mtlDevice = device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configureMetal()
    }

    private func configureMetal() {
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        framebufferOnly = true
        preferredFramesPerSecond = 60
        enableSetNeedsDisplay = false
        isPaused = false
        delegate = self

        guard let device else { return }
        commandQueue = device.makeCommandQueue()

        let library: MTLLibrary?
        let shaderURL = Bundle.module.url(forResource: "BlossomSurface", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "BlossomSurface", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "BlossomSurface", withExtension: "metal")
        if let shaderURL,
           let source = try? String(contentsOf: shaderURL, encoding: .utf8) {
            library = try? device.makeLibrary(source: source, options: nil)
        } else {
            library = device.makeDefaultLibrary()
        }

        guard let library,
              let vfn = library.makeFunction(name: "blossomSurfaceVertex"),
              let ffn = library.makeFunction(name: "blossomSurfaceFragment") else {
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        pipelineState = try? device.makeRenderPipelineState(descriptor: desc)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipelineState,
              let commandQueue,
              let drawable = currentDrawable,
              let passDesc = currentRenderPassDescriptor,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else {
            return
        }

        let lerp: Float = 0.14
        smoothedVoice += (targetVoice - smoothedVoice) * lerp
        smoothedWorking += (targetWorking - smoothedWorking) * lerp
        smoothedSpeech += (targetSpeech - smoothedSpeech) * 0.26
        smoothedOrb += (targetOrb - smoothedOrb) * 0.16

        let elapsed = Float(CACurrentMediaTime() - startTime)
        var uniforms = BlossomUniforms(
            viewportSize: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            time: elapsed,
            voiceLevel: smoothedVoice,
            speechLevel: smoothedSpeech,
            workingLevel: smoothedWorking,
            orbProgress: smoothedOrb,
            breathPhase: elapsed * 2.2,
            showsCenterMark: showsCenterMark,
            accentColor: accentRGBA
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<BlossomUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}
