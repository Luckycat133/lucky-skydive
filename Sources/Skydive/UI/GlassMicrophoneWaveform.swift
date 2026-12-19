import SwiftUI

/// Live animated 5-bar Liquid Glass microphone waveform mirroring official `Skydive/GlassMicrophoneWaveform.swift`.
/// Visualizes real-time user speech level (`speechLevel`), active listening, and simulated full-duplex assistant talkback.
struct GlassMicrophoneWaveform: View {
    let speechLevel: Float
    let isUserSpeaking: Bool
    let isAssistantSpeaking: Bool
    let isMuted: Bool

    init(
        speechLevel: Float,
        isUserSpeaking: Bool = false,
        isAssistantSpeaking: Bool = false,
        isMuted: Bool = false
    ) {
        self.speechLevel = speechLevel
        self.isUserSpeaking = isUserSpeaking
        self.isAssistantSpeaking = isAssistantSpeaking
        self.isMuted = isMuted
    }

    init(level: Float) {
        self.init(speechLevel: level, isUserSpeaking: level > 0.06)
    }

    private let barWeights: [CGFloat] = [0.46, 0.82, 1.0, 0.78, 0.44]
    private let skydiveCyan = Color(red: 0.24, green: 0.62, blue: 1.0)
    private let assistantMint = Color(red: 0.20, green: 0.78, blue: 0.68)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.2) {
                ForEach(0..<barWeights.count, id: \.self) { idx in
                    Capsule()
                        .fill(barColor)
                        .frame(width: 2.4, height: barHeight(index: idx, time: t))
                }
            }
            .frame(width: 22, height: 18, alignment: .center)
        }
        .accessibilityLabel(accessibilityLabelText)
    }

    private var barColor: Color {
        if isMuted { return .orange }
        if isAssistantSpeaking { return assistantMint }
        if isUserSpeaking { return skydiveCyan }
        return skydiveCyan.opacity(0.72)
    }

    private var accessibilityLabelText: String {
        if isMuted { return "Microphone muted" }
        if isAssistantSpeaking { return "Skydive speaking (speak anytime to interrupt)" }
        if isUserSpeaking { return "Listening to your voice" }
        return "Voice active"
    }

    private func barHeight(index: Int, time: TimeInterval) -> CGFloat {
        if isMuted { return 3.0 }
        let weight = barWeights[index]
        let phase = time * (isAssistantSpeaking ? 7.5 : 5.4) + Double(index) * 0.92
        let wave = CGFloat((sin(phase) + 1.0) * 0.5)
        if isAssistantSpeaking {
            return 4.5 + (11.0 * weight * (0.35 + 0.65 * wave))
        }
        let level = CGFloat(max(0.0, min(1.0, speechLevel)))
        let energy = max(level, isUserSpeaking ? 0.35 : 0.08)
        let dynamic = 3.5 + (13.5 * weight * energy * (0.55 + 0.45 * wave))
        return min(17.0, max(3.0, dynamic))
    }
}
