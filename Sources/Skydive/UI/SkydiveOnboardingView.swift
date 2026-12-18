import AppKit
import Metal
import MetalKit
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

// MARK: - 3D Metal Parachute Canopy Renderer (`OnboardingParachute`)

private struct ParachuteFlightUniforms {
    var time: Float
    var wind: Float
    var lift: Float
    var inflation: Float
}

struct ParachuteCanopyView: NSViewRepresentable {
    func makeNSView(context: Context) -> ParachuteHostView {
        ParachuteHostView()
    }

    func updateNSView(_ nsView: ParachuteHostView, context: Context) {}
}

final class ParachuteHostView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var startTime: CFTimeInterval = CACurrentMediaTime()

    override init(frame frameRect: NSRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device ?? MTLCreateSystemDefaultDevice())
        configure()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MTLCreateSystemDefaultDevice()
        configure()
    }

    private func configure() {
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

        let url = Bundle.module.url(forResource: "ParachuteCanopy", withExtension: "metal", subdirectory: "Resources/Shaders")
            ?? Bundle.module.url(forResource: "ParachuteCanopy", withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.module.url(forResource: "ParachuteCanopy", withExtension: "metal")
        guard let url,
              let source = try? String(contentsOf: url, encoding: .utf8),
              let lib = try? device.makeLibrary(source: source, options: nil),
              let vf = lib.makeFunction(name: "parachuteWingVertex"),
              let ff = lib.makeFunction(name: "parachuteWingFragment") else {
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
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let depthState, let queue,
              let drawable = currentDrawable,
              let pass = currentRenderPassDescriptor,
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }

        let t = Float(CACurrentMediaTime() - startTime)
        let lift = min(1.0, 1.0 - expf(-t * 2.2))
        let inflation = min(1.0, max(0.25, 1.0 - expf(-t * 1.8)))
        let wind = 0.24 * sinf(t * 0.9) + 0.10 * sinf(t * 1.7 + 0.6)

        var flight = ParachuteFlightUniforms(time: t, wind: wind, lift: lift, inflation: inflation)
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setVertexBytes(&flight, length: MemoryLayout<ParachuteFlightUniforms>.stride, index: 0)
        // 12 suspension line strips + 7 cells * 20 chord strips = 152 instances, 146 vertices per strip
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 146, instanceCount: 152)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}

// MARK: - Twilight Horizon Sky (`OnboardingSky`)

private struct OnboardingSkyBackground: View {
    var stepIndex: Int

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.055, green: 0.095, blue: 0.255), location: 0.00),
                    .init(color: Color(red: 0.145, green: 0.195, blue: 0.435), location: 0.36),
                    .init(color: Color(red: 0.355, green: 0.365, blue: 0.595), location: 0.68),
                    .init(color: Color(red: 0.720, green: 0.585, blue: 0.625), location: 0.87),
                    .init(color: Color(red: 0.955, green: 0.775, blue: 0.645), location: 1.00)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Subtle drifting horizon glow shift per step
            RadialGradient(
                colors: [
                    Color(red: 0.35, green: 0.62, blue: 1.0).opacity(0.22),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5 + Double(stepIndex - 2) * 0.06, y: 0.22),
                startRadius: 20,
                endRadius: 340
            )
            .animation(.easeInOut(duration: 0.7), value: stepIndex)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Authentic Skydive Onboarding Flow

struct SkydiveOnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome
        case permissions
        case shortcut
        case provider
        case ready
    }

    @Bindable var session: DesktopSession
    var onComplete: () -> Void

    @State private var step: Step = .welcome
    @State private var apiKeyInput: String = ""
    @State private var receiptFold: Double = 0.18

    var body: some View {
        ZStack {
            OnboardingSkyBackground(stepIndex: step.rawValue)

            VStack(spacing: 18) {
                Spacer(minLength: 16)

                // Hero emblem: 3D Parachute + Liquid-Glass Blossom
                heroEmblem

                VStack(spacing: 6) {
                    Text(stepTitle)
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)

                    Text(stepSubtitle)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 480)
                }

                // Stage Card
                stageBody
                    .frame(maxWidth: 540)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))

                Spacer(minLength: 6)

                // Footer Controls
                footerBar
                    .frame(maxWidth: 540)
                    .padding(.bottom, 6)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 22)
        }
        .frame(width: 640, height: 580)
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: step)
    }

    @ViewBuilder
    private var heroEmblem: some View {
        switch step {
        case .welcome, .ready:
            ZStack {
                ParachuteCanopyView()
                    .frame(width: 240, height: 124)
                    .offset(y: -26)
                BlossomMetalSurface(
                    voiceActive: true,
                    working: false,
                    speechLevel: step == .ready ? 0.45 : 0.25,
                    isOrb: true,
                    showsCenterMark: true
                )
                .frame(width: 68, height: 68)
                .offset(y: 28)
                .shadow(color: Color(red: 53/255, green: 102/255, blue: 240/255).opacity(0.5), radius: 18, y: 6)
            }
            .frame(height: 140)

        default:
            BlossomMetalSurface(
                voiceActive: step == .provider,
                working: false,
                speechLevel: 0.20,
                isOrb: true,
                showsCenterMark: true
            )
            .frame(width: 72, height: 72)
            .shadow(color: Color(red: 53/255, green: 102/255, blue: 240/255).opacity(0.4), radius: 18, y: 6)
        }
    }

    @ViewBuilder
    private var stageBody: some View {
        switch step {
        case .welcome:
            VStack(alignment: .leading, spacing: 12) {
                OnboardingFeatureRow(
                    icon: "eye.fill",
                    title: "Live Screen Understanding",
                    detail: "Observes your macOS display and Accessibility tree in real time."
                )
                OnboardingFeatureRow(
                    icon: "waveform",
                    title: "Voice & Single-Line Glass Control",
                    detail: "Speak naturally or type in a minimal floating Liquid Glass capsule."
                )
                OnboardingFeatureRow(
                    icon: "sparkles.rectangle.stack.fill",
                    title: "Native Liquid Glass Guidance",
                    detail: "Draws translucent platters, highlights, and ink directly over your apps."
                )
                OnboardingFeatureRow(
                    icon: "hand.raised.fill",
                    title: "Instant Takeover & Safety Guardian",
                    detail: "Move your mouse to pause immediately, or press Escape twice to stop."
                )
            }
            .padding(18)
            .onboardingGlassCard()

        case .permissions:
            PermissionGuidePanel(manager: session.permissions, includeMicrophone: true)

        case .shortcut:
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    KeycapView(label: "⌥", sublabel: "option", highlighted: true, width: 74)
                    Text("+")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    KeycapView(label: "space", sublabel: nil, highlighted: true, width: 170)
                }
                Text("Summon or dismiss Skydive from any Space with \(session.preferences.launcherShortcut.displayString).")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().overlay(Color.white.opacity(0.18))

                HStack(spacing: 10) {
                    KeycapView(label: "esc", sublabel: nil, highlighted: false, width: 56)
                    Text("× 2")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Immediately halts all actions and releases held keys or mouse buttons.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .onboardingGlassCard()

        case .provider:
            VStack(alignment: .leading, spacing: 14) {
                Picker("Engine Profile", selection: $session.preferences.selectedProfileID) {
                    ForEach(session.preferences.profiles) { p in
                        Text("\(p.name)  (\(p.model))").tag(p.id)
                    }
                }
                .onChange(of: session.preferences.selectedProfileID) { _, newID in
                    apiKeyInput = session.preferences.apiKey(for: newID)
                }

                let isLocal = session.preferences.activeProfile.baseURL.contains("127.0.0.1")
                    || session.preferences.activeProfile.baseURL.contains("localhost")

                if isLocal {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text("Local gateway (\(session.preferences.activeProfile.baseURL)) — no API key required.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    SecureField("Paste API Key (stored in macOS Keychain)", text: $apiKeyInput)
                        .textFieldStyle(.roundedBorder)
                }

                Text("You can switch between Gemini Web API (Hydrogen), OpenAI Realtime, Gemini Live, Claude, OpenRouter, or local Ollama anytime in Settings → Providers.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .onboardingGlassCard()
            .onAppear {
                apiKeyInput = session.preferences.apiKey(for: session.preferences.selectedProfileID)
            }

        case .ready:
            VStack(spacing: 10) {
                ReceiptPaperMetalView(
                    foldProgress: Float(receiptFold),
                    engineName: session.preferences.activeProfile.model,
                    guardianModel: session.preferences.guardianModel.enabled ? session.preferences.guardianModel.model : "Rules Only",
                    voiceEngine: session.preferences.localVoiceASR.enabled ? "Qwen3-ASR" : "Native Live"
                )
                .frame(width: 300, height: 186)
                .shadow(color: Color.black.opacity(0.32), radius: 14, y: 6)

                HStack(spacing: 10) {
                    Text("Crease")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                    Slider(value: $receiptFold, in: 0...0.85)
                        .frame(width: 140)
                    Spacer()
                    Button {
                        if session.annotationCount > 0 {
                            session.clearAnnotations()
                        } else {
                            session.runOverlaySandboxDemo()
                        }
                    } label: {
                        Label(
                            session.annotationCount > 0 ? "Clear Overlay Demo" : "Try Live Overlay Demo",
                            systemImage: session.annotationCount > 0 ? "xmark.circle" : "sparkles"
                        )
                        .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .onboardingGlassCard()
        }
    }

    private var footerBar: some View {
        HStack {
            if step != .welcome {
                Button("Back") {
                    step = Step(rawValue: step.rawValue - 1) ?? .welcome
                }
                .buttonStyle(.bordered)
                .tint(.white)
            } else {
                Spacer().frame(width: 60)
            }

            Spacer()

            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? Color.white : Color.white.opacity(0.32))
                        .frame(width: s == step ? 18 : 6, height: 6)
                }
            }

            Spacer()

            if step == .ready {
                OnboardingPrimaryButton(title: "Launch Skydive") {
                    session.preferences.hasCompletedOnboarding = true
                    onComplete()
                }
            } else {
                OnboardingPrimaryButton(title: step == .provider ? "Save & Continue" : "Continue") {
                    if step == .provider && !apiKeyInput.isEmpty {
                        session.preferences.setAPIKey(apiKeyInput, for: session.preferences.selectedProfileID)
                    }
                    step = Step(rawValue: step.rawValue + 1) ?? .ready
                }
            }
        }
    }

    private var stepTitle: String {
        switch step {
        case .welcome: return "Welcome to Skydive"
        case .permissions: return "Enable macOS Permissions"
        case .shortcut: return "Always One Shortcut Away"
        case .provider: return "Choose Your Model"
        case .ready: return "Ready to Skydive"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case .welcome: return "Real-time vision, voice, and computer-use built natively for macOS Liquid Glass."
        case .permissions: return "Allow Screen Recording, Accessibility, and Microphone so Skydive can see, guide, and act safely."
        case .shortcut: return "Summon Skydive instantly or stop everything with a quick double Escape."
        case .provider: return "Powered by your own local Gemini Web API (Hydrogen) or any multimodal provider."
        case .ready: return "Your floating Liquid Glass composer is ready across every Space."
        }
    }
}

// MARK: - Onboarding Subviews

private struct OnboardingFeatureRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(red: 0.52, green: 0.78, blue: 1.0))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct KeycapView: View {
    let label: String
    let sublabel: String?
    let highlighted: Bool
    let width: CGFloat

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            if let sublabel {
                Text(sublabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .opacity(0.75)
            }
        }
        .foregroundStyle(highlighted ? Color.white : Color.white.opacity(0.88))
        .frame(width: width, height: 48)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(highlighted
                      ? Color(red: 53/255, green: 102/255, blue: 240/255).opacity(0.65)
                      : Color.white.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(highlighted ? 0.55 : 0.28), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 8, y: 4)
    }
}

private struct OnboardingPrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        if #available(macOS 26.0, *) {
            Button(title, action: action)
                .buttonStyle(.glassProminent)
                .tint(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
        } else {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
        }
    }
}

private extension View {
    @ViewBuilder
    func onboardingGlassCard() -> some View {
        if #available(macOS 26.0, *) {
            self
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
        }
    }
}
