import AVFoundation
import AppKit
import DesktopCapture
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
                center: UnitPoint(x: 0.5 + Double(stepIndex - 6) * 0.03, y: 0.22),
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
        case microphone
        case shortcut
        case provider
        case videoSearch
        case flyerAnnotate
        case expenseForm
        case scheduleMeeting
        case podcastTrim
        case readablePoster
        case removeDuplicates
        case ready

        var practiceExercise: PracticeExerciseKind? {
            switch self {
            case .videoSearch: return .videoSearch
            case .flyerAnnotate: return .flyerAnnotate
            case .expenseForm: return .expenseForm
            case .scheduleMeeting: return .scheduleMeeting
            case .podcastTrim: return .podcastTrim
            case .readablePoster: return .readablePoster
            case .removeDuplicates: return .removeDuplicates
            default: return nil
            }
        }

        var isPractice: Bool { practiceExercise != nil }

        /// Window content size per step; the keyboard and Practice exercises need more room than the text steps.
        var contentSize: CGSize {
            if isPractice {
                return CGSize(width: 860, height: 700)
            }
            switch self {
            case .shortcut: return CGSize(width: 640, height: 680)
            default: return CGSize(width: 640, height: 580)
            }
        }
    }

    @Bindable var session: DesktopSession
    var onComplete: () -> Void

    @State private var step: Step = .welcome
    @State private var apiKeyInput: String = ""
    @State private var receiptFold: Double = 0.18
    @State private var completedExercises: Set<PracticeExerciseKind> = []
    @State private var hostWindow: NSWindow?

    var body: some View {
        ZStack {
            OnboardingSkyBackground(stepIndex: step.rawValue)

            VStack(spacing: 16) {
                Spacer(minLength: 10)

                // Hero emblem: 3D Parachute + Liquid-Glass Blossom (hidden on roomy Practice exercise steps)
                if !step.isPractice {
                    heroEmblem
                }

                VStack(spacing: 6) {
                    Text(stepTitle)
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)

                    Text(stepSubtitle)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: step.isPractice ? 600 : 480)

                    if let exercise = step.practiceExercise {
                        practiceStatusBadge(for: exercise)
                            .padding(.top, 2)
                    }
                }

                // Stage Card
                stageBody
                    .frame(maxWidth: step.isPractice ? 800 : 540)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))

                Spacer(minLength: 6)

                // Footer Controls
                footerBar
                    .frame(maxWidth: step.isPractice ? 800 : 540)
                    .padding(.bottom, 6)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
        }
        .frame(width: step.contentSize.width, height: step.contentSize.height)
        .background(OnboardingWindowAccessor(window: $hostWindow))
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: step)
        .onChange(of: step) { _, newStep in resizeHostWindow(to: newStep.contentSize) }
        .onChange(of: hostWindow) { _, _ in resizeHostWindow(to: step.contentSize) }
    }

    /// Grows/shrinks the hosting window around its current center so nothing clips, kept on-screen.
    private func resizeHostWindow(to size: CGSize) {
        DispatchQueue.main.async {
            guard let window = hostWindow else { return }
            let current = window.frame
            var target = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            target.origin.x = current.midX - target.width / 2
            target.origin.y = current.midY - target.height / 2
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                target.origin.x = min(max(target.origin.x, visible.minX), visible.maxX - target.width)
                target.origin.y = min(max(target.origin.y, visible.minY), visible.maxY - target.height)
            }
            guard target.size != current.size || target.origin != current.origin else { return }
            window.setFrame(target, display: true, animate: true)
        }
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
                voiceActive: step == .provider || step == .microphone,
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

        case .microphone:
            OnboardingMicrophoneStep(session: session)

        case .shortcut:
            VStack(spacing: 14) {
                OnboardingKeyboardView(
                    launcherShortcut: session.preferences.launcherShortcut,
                    composerVisible: session.isComposerVisible
                )
                Text("Press \(session.preferences.launcherShortcut.displayString) to summon or dismiss Skydive from any Space. Tap Escape twice to halt all actions and release held keys or mouse buttons.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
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

        case .videoSearch, .flyerAnnotate, .expenseForm, .scheduleMeeting, .podcastTrim, .readablePoster, .removeDuplicates:
            if let exercise = step.practiceExercise {
                PracticeExerciseStageView(
                    exercise: exercise,
                    isCompleted: completedExercises.contains(exercise)
                ) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        _ = completedExercises.insert(exercise)
                    }
                }
                .padding(16)
                .onboardingGlassCard()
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
                    .skydiveSecondaryGlassButton()
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .onboardingGlassCard()
        }
    }

    private func practiceStatusBadge(for exercise: PracticeExerciseKind) -> some View {
        let achieved = completedExercises.contains(exercise)
        return HStack(spacing: 6) {
            Image(systemName: achieved ? "checkmark.seal.fill" : "sparkles")
                .font(.system(size: 11.5, weight: .semibold))
            Text(achieved ? "Goal achieved ✓" : "Interactive Practice · Try by hand or ask Skydive")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(achieved ? Color(red: 0.42, green: 0.92, blue: 0.62) : Color.white.opacity(0.84))
        .padding(.horizontal, 11)
        .padding(.vertical, 4.5)
        .background(
            Capsule().fill(
                achieved
                    ? Color(red: 0.22, green: 0.74, blue: 0.46).opacity(0.24)
                    : Color.white.opacity(0.11)
            )
        )
        .overlay(
            Capsule().strokeBorder(
                achieved
                    ? Color(red: 0.42, green: 0.92, blue: 0.62).opacity(0.55)
                    : Color.white.opacity(0.18),
                lineWidth: 0.9
            )
        )
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: achieved)
    }

    private var stepProgressIndicator: some View {
        let total = Step.allCases.count
        let current = step.rawValue + 1
        let fraction = CGFloat(current) / CGFloat(total)

        return VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0),
                                    Color(red: 0.45, green: 0.84, blue: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(8, geo.size.width * fraction))
                }
            }
            .frame(width: 140, height: 5)

            Text("Step \(current) of \(total)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.76))
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if step != .welcome {
                Button("Back") {
                    step = Step(rawValue: step.rawValue - 1) ?? .welcome
                }
                .skydiveSecondaryGlassButton()
            } else {
                Spacer().frame(width: 60)
            }

            Spacer()

            stepProgressIndicator

            Spacer()

            HStack(spacing: 8) {
                if step.isPractice {
                    Button("Skip Practice") {
                        step = .ready
                    }
                    .skydiveSecondaryGlassButton()
                }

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
    }

    private var stepTitle: String {
        switch step {
        case .welcome: return "Welcome to Skydive"
        case .permissions: return "Enable macOS Permissions"
        case .microphone: return "Talk to Skydive"
        case .shortcut: return "Always One Shortcut Away"
        case .provider: return "Choose Your Model"
        case .videoSearch: return "Practice: Video Search"
        case .flyerAnnotate: return "Practice: Flyer Annotate"
        case .expenseForm: return "Practice: Expense Form"
        case .scheduleMeeting: return "Practice: Meeting Scheduler"
        case .podcastTrim: return "Practice: Podcast Trim"
        case .readablePoster: return "Practice: Poster Readability"
        case .removeDuplicates: return "Practice: Duplicate Cleaner"
        case .ready: return "Ready to Skydive"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case .welcome: return "Real-time vision, voice, and computer-use built natively for macOS Liquid Glass."
        case .permissions: return "Allow Screen Recording, Accessibility, and Microphone so Skydive can see, guide, and act safely."
        case .microphone: return "Allow the microphone, then say a few words to check that Skydive can hear you."
        case .shortcut: return "Summon Skydive instantly or stop everything with a quick double Escape."
        case .provider: return "Powered by your own local Gemini Web API (Hydrogen) or any multimodal provider."
        case .videoSearch: return "Scrub the storyboard and mark the exact frame where the sun clears the horizon."
        case .flyerAnnotate: return "Circle or highlight the festival date and venue right on the flyer."
        case .expenseForm: return "Copy the receipt items on the right into the expense form and submit it."
        case .scheduleMeeting: return "Find a mutually free one-hour slot for you and Alex and place Launch Sync."
        case .podcastTrim: return "Drag the gold trim handles past the intro music and sponsor read."
        case .readablePoster: return "Adjust colors and body size until the Night Market poster passes AA readability."
        case .removeDuplicates: return "Spot the duplicate corporate card charges in the ledger and clean them up."
        case .ready: return "Your floating Liquid Glass composer is ready across every Space."
        }
    }
}

// MARK: - Microphone Step

/// Lightweight standalone microphone meter for the onboarding level test. It owns a private
/// `DesktopAudioEngine` that only runs while the test is active and is torn down on stop.
@MainActor
@Observable
final class OnboardingMicrophoneProbe {
    private(set) var level: Float = 0
    private(set) var isRunning = false
    private(set) var heardSpeech = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var engine: DesktopAudioEngine?

    func start() {
        guard !isRunning else { return }
        let engine = DesktopAudioEngine()
        let speakingThreshold = BlossomTimingPreset.standard.speakingThreshold
        engine.onMeterReading = { [weak self] reading in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.level = reading.level
                if reading.isSpeaking || reading.level >= speakingThreshold {
                    self.heardSpeech = true
                }
            }
        }
        do {
            try engine.start(targetSampleRate: 16_000)
            self.engine = engine
            isRunning = true
            heardSpeech = false
            errorMessage = nil
        } catch {
            engine.onMeterReading = nil
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        isRunning = false
        engine?.onMeterReading = nil
        engine?.stop()
        engine = nil
        level = 0
    }
}

private struct OnboardingMicrophoneStep: View {
    @Bindable var session: DesktopSession

    private enum ASRStatus: Equatable {
        case disabled
        case checking
        case ready(String)
        case offline(String)
    }

    @State private var probe = OnboardingMicrophoneProbe()
    @State private var asrStatus: ASRStatus = .checking
    @State private var micStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    private var isGranted: Bool { micStatus == .authorized }

    /// Reuse the live session meter while voice mode is already capturing.
    private var displayedLevel: Float {
        session.isVoiceActive ? session.speechLevel : probe.level
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            permissionRow
            Divider().overlay(Color.white.opacity(0.15))
            levelTest
            Divider().overlay(Color.white.opacity(0.15))
            asrBadgeRow
        }
        .padding(18)
        .onboardingGlassCard()
        .task {
            // Live permission status while this step is visible (independent of other pollers).
            while !Task.isCancelled {
                let status = AVCaptureDevice.authorizationStatus(for: .audio)
                if status != micStatus {
                    micStatus = status
                    session.permissions.refresh()
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
        .task { await refreshASRStatus() }
        .onChange(of: micStatus) { _, newStatus in
            if newStatus != .authorized { probe.stop() }
        }
        .onDisappear { probe.stop() }
    }

    // MARK: Permission

    private var permissionRow: some View {
        HStack(spacing: 12) {
            Image(systemName: isGranted ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isGranted ? Color(red: 0.42, green: 0.92, blue: 0.62) : .orange)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.1)))
            VStack(alignment: .leading, spacing: 2) {
                Text("Microphone Access")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(permissionDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if isGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.42, green: 0.92, blue: 0.62))
            } else {
                Button(micStatus == .notDetermined ? "Allow Microphone" : "Open System Settings") {
                    session.permissions.request(.microphone)
                }
                .skydiveProminentGlassButton(tint: cobalt)
            }
        }
    }

    private var permissionDetail: String {
        switch micStatus {
        case .authorized: return "Skydive can hear you when voice mode is on."
        case .notDetermined: return "macOS will ask once. Audio is only captured while voice mode is active."
        case .denied, .restricted: return "Turn on Skydive under Privacy & Security → Microphone."
        @unknown default: return "Check Privacy & Security → Microphone."
        }
    }

    // MARK: Level test

    private var levelTest: some View {
        HStack(spacing: 16) {
            GlassMicrophoneWaveform(level: displayedLevel)
                .frame(width: 18, height: 16)
                .scaleEffect(2.6)
                .frame(width: 64, height: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
                .opacity(isGranted ? 1 : 0.4)

            VStack(alignment: .leading, spacing: 6) {
                Text(levelHeadline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(LinearGradient(colors: [cobalt, Color(red: 0.42, green: 0.82, blue: 1.0)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * CGFloat(min(1, max(0, displayedLevel))))
                    }
                }
                .frame(height: 6)
                .animation(.linear(duration: 0.08), value: displayedLevel)
                if let error = probe.errorMessage {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !session.isVoiceActive {
                Button(probe.isRunning ? "Stop Test" : "Test Microphone") {
                    if probe.isRunning { probe.stop() } else { probe.start() }
                }
                .skydiveSecondaryGlassButton()
                .disabled(!isGranted)
            }
        }
    }

    private var levelHeadline: String {
        if !isGranted { return "Allow access to run a level test" }
        if session.isVoiceActive { return "Voice mode is live — speak to see your level" }
        if probe.heardSpeech { return "Heard you loud and clear" }
        if probe.isRunning { return "Listening… say “Hello, Skydive”" }
        return "Run a quick level test"
    }

    // MARK: Qwen3-ASR

    private var asrBadgeRow: some View {
        HStack(spacing: 10) {
            asrBadge
            Text(asrDetail)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if session.preferences.localVoiceASR.enabled {
                Button {
                    Task { await refreshASRStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.white.opacity(0.8))
                .disabled(asrStatus == .checking)
                .help("Check the local Qwen3-ASR server again")
            }
        }
    }

    private var asrBadge: some View {
        let (label, symbol, tint): (String, String, Color) = {
            switch asrStatus {
            case .disabled: return ("Qwen3-ASR · Off", "waveform.slash", .gray)
            case .checking: return ("Qwen3-ASR · Checking", "ellipsis.circle", Color(red: 0.52, green: 0.78, blue: 1.0))
            case .ready: return ("Qwen3-ASR · Ready", "checkmark.seal.fill", Color(red: 0.42, green: 0.92, blue: 0.62))
            case .offline: return ("Qwen3-ASR · Offline", "exclamationmark.triangle.fill", .orange)
            }
        }()
        return Label(label, systemImage: symbol)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(0.16)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.4), lineWidth: 0.8))
            .fixedSize()
    }

    private var asrDetail: String {
        let settings = session.preferences.localVoiceASR
        switch asrStatus {
        case .disabled:
            return "Local voice is off — Skydive uses the selected Realtime voice model."
        case .checking:
            return "Contacting \(settings.baseURL)…"
        case .ready(let detail):
            return detail.isEmpty ? "On-device speech recognition (\(settings.model)) at \(settings.baseURL)." : detail
        case .offline(let detail):
            return detail.isEmpty ? "Start the local server at \(settings.baseURL), or enable it in Settings → Local Mac." : detail
        }
    }

    private func refreshASRStatus() async {
        guard session.preferences.localVoiceASR.enabled else {
            asrStatus = .disabled
            return
        }
        asrStatus = .checking
        let health = await session.checkLocalQwenASRHealth()
        asrStatus = health.isReachable ? .ready(health.detail) : .offline(health.detail)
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

private struct OnboardingPrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .skydiveProminentGlassButton()
    }
}

// MARK: - Window Accessor

/// Captures the hosting `NSWindow` so the onboarding flow can resize it per step.
private struct OnboardingWindowAccessor: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if window !== nsView.window {
            DispatchQueue.main.async { window = nsView.window }
        }
    }
}

// MARK: - Standalone Practice Lab Window

/// Standalone Practice Lab host so the menu bar can open the lab outside onboarding.
struct PracticeLabWindowView: View {
    var body: some View {
        ZStack {
            OnboardingSkyBackground(stepIndex: SkydiveOnboardingView.Step.videoSearch.rawValue)

            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text("Practice Lab")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Seven safe mini-apps to try by hand — or ask Skydive to drive them for you.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.82))
                }

                OnboardingPracticeLab()
                    .padding(16)
                    .onboardingGlassCard()
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 26)
        }
        .frame(minWidth: 880, idealWidth: 880, minHeight: 620, idealHeight: 620)
        .preferredColorScheme(.dark)
    }
}

private extension View {
    @ViewBuilder
    func onboardingGlassCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26.0, *) {
            self
                .background(Color.white.opacity(0.07), in: shape)
                .glassEffect(.clear.tint(Color.white.opacity(0.06)), in: shape)
                .clipShape(shape)
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                )
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
        }
    }
}
