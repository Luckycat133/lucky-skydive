import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

/// Guided first-run setup flow mirroring `Skydive.SkydiveOnboardingView`.
struct SkydiveOnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome
        case permissions
        case provider
        case ready
    }

    @Bindable var session: DesktopSession
    var onComplete: () -> Void

    @State private var step: Step = .welcome
    @State private var apiKeyInput: String = ""

    var body: some View {
        VStack(spacing: 22) {
            // Header
            VStack(spacing: 10) {
                BlossomMetalSurface(
                    voiceActive: step == .ready,
                    working: step == .welcome,
                    speechLevel: 0.35,
                    isOrb: true
                )
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .shadow(color: Color(red: 53/255, green: 102/255, blue: 240/255).opacity(0.35), radius: 18, y: 6)

                Text(stepTitle)
                    .font(.system(size: 22, weight: .bold))
                Text(stepSubtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)
            }

            // Content
            Group {
                switch step {
                case .welcome:
                    VStack(alignment: .leading, spacing: 12) {
                        FeatureRow(icon: "eye.fill", title: "Live Screen Understanding", detail: "Streams your macOS display + accessibility context directly to multimodal models.")
                        FeatureRow(icon: "waveform", title: "Real-Time Voice & Text Control", detail: "Speak naturally with OpenAI Realtime or Gemini Live, or type instructions anytime.")
                        FeatureRow(icon: "pencil.and.outline", title: "Interactive Screen Overlays", detail: "Draws translucent Liquid Glass platters, arrows, labels, and ink directly on screen.")
                        FeatureRow(icon: "shield.lefthalf.filled", title: "You Stay in Control", detail: "Move your mouse to pause immediately, or press Escape twice to stop everything.")
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                case .permissions:
                    PermissionGuidePanel(manager: session.permissions, includeMicrophone: true)

                case .provider:
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Engine Profile", selection: $session.preferences.selectedProfileID) {
                            ForEach(session.preferences.profiles) { p in
                                Text("\(p.name) (\(p.model))").tag(p.id)
                            }
                        }
                        .onChange(of: session.preferences.selectedProfileID) { _, newID in
                            apiKeyInput = session.preferences.apiKey(for: newID)
                        }

                        SecureField("Paste API Key (leave blank for local Ollama / LM Studio)", text: $apiKeyInput)
                            .textFieldStyle(.roundedBorder)

                        Text("Keys are stored exclusively in your local macOS Keychain. You can switch models or add custom OpenAI-compatible / Ollama endpoints anytime in Settings → Providers.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onAppear {
                        apiKeyInput = session.preferences.apiKey(for: session.preferences.selectedProfileID)
                    }

                case .ready:
                    VStack(spacing: 14) {
                        Text("Press \(session.preferences.launcherShortcut.displayString) anytime to summon Skydive.")
                            .font(.headline)
                        Text("Press Escape twice at any moment to immediately stop actions and release all held keys or mouse buttons.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .frame(maxWidth: 520)

            Spacer(minLength: 8)

            // Footer Navigation
            HStack {
                if step != .welcome {
                    Button("Back") {
                        step = Step(rawValue: step.rawValue - 1) ?? .welcome
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                HStack(spacing: 6) {
                    ForEach(Step.allCases, id: \.self) { s in
                        Circle()
                            .fill(s == step ? Color.accentColor : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }

                Spacer()

                if step == .ready {
                    Button("Launch Skydive") {
                        session.preferences.hasCompletedOnboarding = true
                        onComplete()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(step == .provider ? "Save & Continue" : "Continue") {
                        if step == .provider && !apiKeyInput.isEmpty {
                            session.preferences.setAPIKey(apiKeyInput, for: session.preferences.selectedProfileID)
                        }
                        step = Step(rawValue: step.rawValue + 1) ?? .ready
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: 520)
        }
        .padding(28)
        .frame(width: 600, height: 520)
    }

    private var stepTitle: String {
        switch step {
        case .welcome: return "Welcome to Skydive"
        case .permissions: return "Enable macOS Permissions"
        case .provider: return "Connect Your Model"
        case .ready: return "Skydive Is Ready"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case .welcome: return "Real-time voice, vision, and computer-use for macOS — open-source and bring-your-own-model."
        case .permissions: return "Grant Screen Recording, Accessibility, and Microphone access so Skydive can see, guide, and act safely."
        case .provider: return "Choose OpenAI, Gemini Live, Anthropic Claude, OpenRouter, or a local Ollama / LM Studio server."
        case .ready: return "Everything is configured. You can summon the floating Blossom composer from any Space."
        }
    }
}

private struct FeatureRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(red: 53/255, green: 102/255, blue: 240/255))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
