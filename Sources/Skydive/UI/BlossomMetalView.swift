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
    var orbProgress: Float // 0 = capsule, 1 = 6-petal cloud blossom
    var breathPhase: Float
    var showsCenterMark: Float
    var spinAngle: Float
    var accentColor: SIMD4<Float>
}

/// Pure, frame-stepped physics model for the Blossom HUD (`Skydive.BlossomMotion`).
///
/// It never touches the shader: its output drives the Metal viewport (lean offset and squash/stretch)
/// and the clocks fed into `BlossomUniforms` (swirl rotation, settling deceleration, and breathing).
struct BlossomMotion {
    enum Activity: Equatable, Sendable {
        case disabled
        case thinking
        case settling
    }

    struct Input {
        /// Pointer position relative to the blossom center, in units of the blossom radius
        /// (+x right, +y down). `nil` when the pointer is unknown or off-window.
        var pointer: SIMD2<Float>?
        var pointerPressed: Bool
        var voice: Float
        var speech: Float
        var working: Float
        /// 0 = capsule, 1 = blossom/orb. Spatial motion is scaled by this so capsules never clip.
        var orb: Float
        var reduceMotion: Bool
    }

    struct Output {
        /// Lean offset as a fraction of the view size (+y down).
        var offset: SIMD2<Float>
        /// Anisotropic scale applied to the viewport (1 = rest).
        var scale: SIMD2<Float>
        /// Continuous blossom rotation angle in radians.
        var spin: Float
        var breathPhase: Float
    }

    // Tuned so offset + squash stay inside the 12% transparent margin around the blossom silhouette.
    static let maxLean: Float = 0.028
    static let maxSquash: Float = 0.055
    static let influenceRadius: Float = 2.6

    private(set) var lean = SIMD2<Float>(repeating: 0)
    private var leanVelocity = SIMD2<Float>(repeating: 0)
    private(set) var squash = SIMD2<Float>(repeating: 0)
    private var squashVelocity = SIMD2<Float>(repeating: 0)
    private(set) var activity: Activity = .disabled
    private(set) var swirlBoost: Float = 0
    private(set) var spin: Float = 0
    private var angularVelocity: Float = 0
    private var settleTargetAngle: Float = 0
    private(set) var breathPhase: Float = 0

    private static let petalSymmetryPeriod: Float = .pi / 3.0

    mutating func step(dt rawDT: Float, input: Input) -> Output {
        let dt = min(max(rawDT, 0), 1.0 / 20.0)
        let orbWeight = input.orb * input.orb

        var leanTarget = SIMD2<Float>(repeating: 0)
        var squashTarget = SIMD2<Float>(repeating: 0)

        if !input.reduceMotion, let pointer = input.pointer, orbWeight > 0.01 {
            let distance = simd_length(pointer)
            let proximity = max(0, 1 - distance / Self.influenceRadius)
            let eased = proximity * proximity * (3 - 2 * proximity)
            let direction = distance > 1e-4 ? pointer / distance : SIMD2<Float>(repeating: 0)

            // Tilt: lean toward a nearby pointer and foreshorten slightly along that axis.
            leanTarget = direction * (Self.maxLean * eased)
            let axis = SIMD2<Float>(abs(direction.x), abs(direction.y))
            squashTarget = -axis * (Self.maxSquash * 0.35 * eased)

            // Wall squash: once the pointer is inside the silhouette (or pressing), the blossom flattens
            // away from it like jelly against a wall, preserving apparent volume on the cross axis.
            let inside = max(0, 1 - distance)
            let press: Float = input.pointerPressed && distance < 1.1 ? 1 : 0
            let wall = min(1, inside * 1.4 + press * 0.85)
            if wall > 0 {
                let along = Self.maxSquash * wall
                squashTarget += -axis * along + SIMD2<Float>(axis.y, axis.x) * (along * 0.6)
                leanTarget -= direction * (Self.maxLean * 0.5 * wall)
            }
        }

        // Gentle idle breathing: a slow uniform swell only while nothing else is happening.
        let idle = max(0, 1 - max(input.voice, input.working))
        if !input.reduceMotion {
            let swell = 0.012 * idle * sin(breathPhase)
            squashTarget += SIMD2<Float>(repeating: swell)
        }

        leanTarget *= orbWeight
        squashTarget *= orbWeight

        // Slightly underdamped springs for a liquid, jelly-like response.
        Self.spring(&lean, velocity: &leanVelocity, target: leanTarget, stiffness: 140, damping: 15, dt: dt)
        Self.spring(&squash, velocity: &squashVelocity, target: squashTarget, stiffness: 210, damping: 16, dt: dt)
        lean = simd_clamp(lean, SIMD2(repeating: -Self.maxLean * 1.4), SIMD2(repeating: Self.maxLean * 1.4))
        squash = simd_clamp(squash, SIMD2(repeating: -Self.maxSquash * 1.4), SIMD2(repeating: Self.maxSquash * 1.4))

        // Rotation phase state machine (.disabled -> .thinking -> .settling -> .disabled):
        // smoothly accelerates while active and gracefully decelerates onto the nearest
        // 6-petal resting orientation instead of snapping when a task completes.
        let isActive = input.working > 0.12 || input.voice > 0.12 || input.speech > 0.12
        let motionScale: Float = input.reduceMotion ? 0.4 : 1

        if isActive {
            activity = .thinking
            let boostTarget: Float = input.reduceMotion ? 0 : (input.working * 1.6 + input.voice * 0.65)
            swirlBoost += (boostTarget - swirlBoost) * min(1, dt * 2.8)
            let spinRate = (0.20 + 0.62 * input.working + 0.35 * input.speech + 0.14 * input.voice) * (1 + swirlBoost) * motionScale
            angularVelocity = spinRate
            spin = (spin + spinRate * dt).truncatingRemainder(dividingBy: 2 * .pi * 1024)
        } else {
            if activity == .thinking {
                activity = .settling
                let coastAhead = max(0.05, angularVelocity * 0.24)
                settleTargetAngle = ceil((spin + coastAhead) / Self.petalSymmetryPeriod) * Self.petalSymmetryPeriod
            }

            if activity == .settling {
                swirlBoost += (0 - swirlBoost) * min(1, dt * 4.0)
                let stiffness: Float = input.reduceMotion ? 36.0 : 20.0
                let damping: Float = 2.0 * sqrt(stiffness) // critically damped settle without overshoot
                let accel = (settleTargetAngle - spin) * stiffness - angularVelocity * damping
                angularVelocity += accel * dt
                spin += angularVelocity * dt

                if abs(settleTargetAngle - spin) < 0.002 && abs(angularVelocity) < 0.015 {
                    spin = 0
                    angularVelocity = 0
                    swirlBoost = 0
                    activity = .disabled
                }
            } else {
                swirlBoost = 0
                angularVelocity = 0
                spin = 0
            }
        }

        let breathRate: Float = input.reduceMotion
            ? 0.8
            : 1.45 + 0.75 * input.voice + 1.2 * input.speech
        // 2π·20 is a common period of every breath harmonic the shader uses (×1, ×1.15, ×0.9): seamless wrap.
        breathPhase = (breathPhase + breathRate * dt).truncatingRemainder(dividingBy: 2 * .pi * 20)

        return Output(offset: lean, scale: SIMD2<Float>(repeating: 1) + squash, spin: spin, breathPhase: breathPhase)
    }

    private static func spring(
        _ value: inout SIMD2<Float>,
        velocity: inout SIMD2<Float>,
        target: SIMD2<Float>,
        stiffness: Float,
        damping: Float,
        dt: Float
    ) {
        let acceleration = (target - value) * stiffness - velocity * damping
        velocity += acceleration * dt
        value += velocity * dt
    }
}

/// Native Metal-backed 6-petal Liquid-Glass Blossom renderer mirroring `Skydive.BlossomMetalView`.
struct BlossomMetalSurface: NSViewRepresentable {
    var voiceActive: Bool
    var working: Bool
    var speechLevel: Float
    var isOrb: Bool
    var showsCenterMark: Bool = true
    var accentColor: Color = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)
    /// Enables `BlossomMotion` pointer tilt / wall-squash. Swirl and breathing physics always run.
    var reactsToPointer: Bool = true

    func makeNSView(context: Context) -> BlossomHostView {
        BlossomHostView()
    }

    func updateNSView(_ nsView: BlossomHostView, context: Context) {
        nsView.targetVoice = voiceActive ? 1.0 : 0.0
        nsView.targetWorking = working ? 1.0 : 0.0
        nsView.targetSpeech = speechLevel
        nsView.targetOrb = isOrb ? 1.0 : 0.0
        nsView.showsCenterMark = showsCenterMark ? 1.0 : 0.0
        nsView.reactsToPointer = reactsToPointer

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
    var reactsToPointer = true

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?

    private var smoothedVoice: Float = 0
    private var smoothedWorking: Float = 0
    private var smoothedSpeech: Float = 0
    private var smoothedOrb: Float = 1

    private var motion = BlossomMotion()
    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()
    private var pigmentTime: Float = 0
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var accessibilityObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect, device: MTLDevice?) {
        let mtlDevice = device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
        observeReduceMotion()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configureMetal()
        observeReduceMotion()
    }

    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    private func observeReduceMotion() {
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
    }

    /// Pointer position relative to the blossom center in blossom-radius units (+y down), polled each frame
    /// so proximity works even before the pointer enters the view and no mouse events are intercepted.
    private func pointerInBlossomSpace() -> SIMD2<Float>? {
        guard reactsToPointer, let window, bounds.width > 1, bounds.height > 1 else { return nil }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(inWindow, from: nil)
        let radius = Float(min(bounds.width, bounds.height)) * 0.5 * 0.88
        guard radius > 1 else { return nil }
        let dx = Float(local.x - bounds.midX) / radius
        let dyUp = Float(local.y - bounds.midY) / radius
        return SIMD2<Float>(dx, isFlipped ? dyUp : -dyUp)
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

        let now = CACurrentMediaTime()
        let dt = Float(now - lastFrameTime)
        lastFrameTime = now
        let clampedDT = min(max(dt, 0), 1.0 / 20.0)
        pigmentTime = (pigmentTime + clampedDT).truncatingRemainder(dividingBy: 2 * .pi * 1024)

        let pointer = pointerInBlossomSpace()
        let pressed = pointer != nil && (NSEvent.pressedMouseButtons & 1) != 0
        let frame = motion.step(dt: dt, input: BlossomMotion.Input(
            pointer: pointer,
            pointerPressed: pressed,
            voice: smoothedVoice,
            speech: smoothedSpeech,
            working: smoothedWorking,
            orb: smoothedOrb,
            reduceMotion: reduceMotion
        ))

        // Squash / lean are applied by stretching the render viewport while keeping the logical
        // viewport size, so the aspect-correct SDF deforms without any shader changes.
        let pixelSize = drawableSize
        let vw = Double(pixelSize.width) * Double(frame.scale.x)
        let vh = Double(pixelSize.height) * Double(frame.scale.y)
        encoder.setViewport(MTLViewport(
            originX: (Double(pixelSize.width) - vw) * 0.5 + Double(frame.offset.x) * Double(pixelSize.width),
            originY: (Double(pixelSize.height) - vh) * 0.5 + Double(frame.offset.y) * Double(pixelSize.height),
            width: vw,
            height: vh,
            znear: 0,
            zfar: 1
        ))

        var uniforms = BlossomUniforms(
            viewportSize: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            time: pigmentTime,
            voiceLevel: smoothedVoice,
            speechLevel: smoothedSpeech,
            workingLevel: smoothedWorking,
            orbProgress: smoothedOrb,
            breathPhase: frame.breathPhase,
            showsCenterMark: showsCenterMark,
            spinAngle: frame.spin,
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
