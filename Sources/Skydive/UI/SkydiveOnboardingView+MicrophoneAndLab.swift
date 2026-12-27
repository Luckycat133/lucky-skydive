import AVFoundation
import AppKit
import DesktopCapture
import SwiftUI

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

struct OnboardingMicrophoneStep: View {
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

struct OnboardingPrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .skydiveProminentGlassButton()
    }
}

// MARK: - Window Accessor

/// Captures the hosting `NSWindow` so the onboarding flow can resize it per step.
struct OnboardingWindowAccessor: NSViewRepresentable {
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

extension View {
    @ViewBuilder
    func onboardingGlassCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        #if compiler(>=6.2)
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
        #else
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )
        #endif
    }
}
