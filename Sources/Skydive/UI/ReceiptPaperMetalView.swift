import AppKit
import Metal
import MetalKit
import SwiftUI

/// Interactive 3D folding thermal receipt powered by `ReceiptPaper.metal`,
/// mirroring Skydive's onboarding interactive practice receipt.
struct ReceiptPaperMetalView: NSViewRepresentable {
    /// 0.0 = completely flat/open, 1.0 = crumpled/folded from bottom
    var foldProgress: Float
    var engineName: String
    var guardianModel: String
    var voiceEngine: String

    func makeNSView(context: Context) -> ReceiptPaperHostView {
        ReceiptPaperHostView(
            engineName: engineName,
            guardianModel: guardianModel,
            voiceEngine: voiceEngine
        )
    }

    func updateNSView(_ nsView: ReceiptPaperHostView, context: Context) {
        nsView.foldProgress = foldProgress
    }
}

final class ReceiptPaperHostView: MTKView, MTKViewDelegate {
    var foldProgress: Float = 0.0

    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var inkTexture: MTLTexture?
    private var displayedFold: Float = 0.65

    init(engineName: String, guardianModel: String, voiceEngine: String) {
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        configure(engineName: engineName, guardianModel: guardianModel, voiceEngine: voiceEngine)
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configure(engineName: "Gemini Hydrogen", guardianModel: "gemini-4-auto", voiceEngine: "Qwen3-ASR")
    }

    private func configure(engineName: String, guardianModel: String, voiceEngine: String) {
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        depthStencilPixelFormat = .depth32Float
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        preferredFramesPerSecond = 60
        enableSetNeedsDisplay = false
        isPaused = false
        delegate = self

        guard let device else { return }
        queue = device.makeCommandQueue()

        let url = Bundle.module.url(forResource: "ReceiptPaper", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "ReceiptPaper", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "ReceiptPaper", withExtension: "metal")
        guard let url,
              let source = try? String(contentsOf: url, encoding: .utf8),
              let lib = try? device.makeLibrary(source: source, options: nil),
              let vf = lib.makeFunction(name: "receiptPaperVertex"),
              let ff = lib.makeFunction(name: "receiptPaperFragment") else {
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vf
        desc.fragmentFunction = ff
        desc.colorAttachments[0].pixelFormat = colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        desc.depthAttachmentPixelFormat = depthStencilPixelFormat
        pipeline = try? device.makeRenderPipelineState(descriptor: desc)

        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .lessEqual
        depthDesc.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: depthDesc)

        inkTexture = makeReceiptInkTexture(
            device: device,
            engineName: engineName,
            guardianModel: guardianModel,
            voiceEngine: voiceEngine
        )
    }

    private func makeReceiptInkTexture(
        device: MTLDevice,
        engineName: String,
        guardianModel: String,
        voiceEngine: String
    ) -> MTLTexture? {
        let width = 520
        let height = 360
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // White paper background (shader reads `1.0 - ink.r` as black thermal ink)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Flip CGContext to top-left origin so texture row 0 matches Metal texUV.y = 0 (top of receipt)
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = nsCtx

        let titleFont = NSFont.monospacedSystemFont(ofSize: 21, weight: .bold)
        let bodyFont = NSFont.monospacedSystemFont(ofSize: 15, weight: .medium)
        let smallFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let inkColor = NSColor(white: 0.08, alpha: 1)

        func drawLine(_ text: String, y: CGFloat, font: NSFont = bodyFont, centered: Bool = false) {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: inkColor]
            let attr = NSAttributedString(string: text, attributes: attrs)
            let sz = attr.size()
            let x: CGFloat = centered ? (CGFloat(width) - sz.width) * 0.5 : 32
            attr.draw(at: CGPoint(x: x, y: y))
        }

        drawLine("SKYDIVE FLIGHT CHECK", y: 26, font: titleFont, centered: true)
        drawLine("==================================", y: 58, font: smallFont, centered: true)
        drawLine("VISION MODEL   \(engineName.prefix(19))", y: 88)
        drawLine("GUARDIAN AI    \(guardianModel.prefix(19))", y: 118)
        drawLine("VOICE INPUT    \(voiceEngine.prefix(19))", y: 148)
        drawLine("SIGNING CERT   PERSISTENT LOCAL", y: 178)
        drawLine("----------------------------------", y: 210, font: smallFont, centered: true)
        drawLine("SHORTCUT       OPTION + SPACE", y: 238)
        drawLine("HARD STOP      ESC x 2", y: 268)
        drawLine("----------------------------------", y: 298, font: smallFont, centered: true)
        drawLine("STATUS: CLEARED FOR TAKEOFF", y: 320, font: smallFont, centered: true)

        NSGraphicsContext.restoreGraphicsState()

        guard let data = ctx.data else { return nil }
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        texDesc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: texDesc) else { return nil }
        tex.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: data,
            bytesPerRow: width * 4
        )
        return tex
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let depthState, let queue, let inkTexture,
              let drawable = currentDrawable,
              let pass = currentRenderPassDescriptor,
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }

        // Smooth springy chase toward target foldProgress
        displayedFold += (foldProgress - displayedFold) * 0.14

        let paperW: Float = 260
        let paperH: Float = 172
        let foldSpan: Float = 152
        let foldAmount: Float = max(0, min(1, displayedFold)) * foldSpan

        var params = SIMD4<Float>(paperW, paperH, foldAmount, foldSpan)
        var viewport = SIMD2<Float>(10, paperH + 20)

        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setVertexBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        enc.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.setFragmentTexture(inkTexture, index: 0)

        // 64 columns (130 strip verts) × 128 rows
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 130, instanceCount: 128)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
