import SwiftUI

// MARK: - 5. Podcast Trim

struct OnboardingPodcast: View {
    var onCompletionChange: (Bool) -> Void

    private static let duration: Double = 42 * 60 + 18   // 42:18
    private static let introEnd: Double = 2 * 60 + 10    // intro music ends 2:10
    private static let outroStart: Double = 39 * 60 + 30 // sponsor read starts 39:30
    private static let barCount = 140

    /// Deterministic pseudo-random waveform: quiet music bed, then varied speech.
    private static let levels: [Double] = (0..<barCount).map { i in
        let t = Double(i) / Double(barCount)
        let seconds = t * duration
        let speech = 0.45 + 0.30 * sin(Double(i) * 0.83) * cos(Double(i) * 0.27) + 0.22 * sin(Double(i) * 2.9)
        if seconds < introEnd || seconds > outroStart {
            return 0.22 + 0.12 * sin(Double(i) * 1.7)
        }
        return min(1, max(0.12, abs(speech)))
    }

    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = Self.duration
    @State private var isPlaying = false
    @State private var playbackAnchorDate = Date()
    @State private var playbackAnchorPosition: Double = 0
    @State private var draggingHandle: Handle? = nil

    private enum Handle { case start, end }

    /// Playback runs ~60× real time so the playhead visibly sweeps the trimmed range.
    private let playbackRate: Double = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.95, green: 0.45, blue: 0.3), Color(red: 0.55, green: 0.2, blue: 0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "mic.fill").foregroundStyle(.white)
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Episode 42 — Building Calm Software").font(.system(size: 13, weight: .semibold))
                    Text("Raw recording · \(Self.timecode(Self.duration))")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.black.opacity(0.5))
                }
                Spacer()
                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(PracticePalette.skyBlue))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(isPlaying ? "Pause" : "Play trimmed range")
            }

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
                GeometryReader { geo in
                    waveform(width: geo.size.width, height: geo.size.height, playhead: playheadPosition(at: context.date))
                }
            }
            .frame(height: 150)

            HStack(spacing: 14) {
                timeReadout("Start", trimStart)
                timeReadout("End", trimEnd)
                timeReadout("Length", trimEnd - trimStart)
                Spacer()
                Button("Reset") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        trimStart = 0
                        trimEnd = Self.duration
                    }
                    restartPlayback()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isTrimmed {
                MiniAppStatusBanner(tone: .success, text: "Intro music and sponsor read trimmed — episode ready to publish.")
            } else {
                MiniAppStatusBanner(tone: .info, text: "Drag the gold handles past the shaded intro and sponsor segments.")
            }
            Spacer(minLength: 0)
        }
        .onChange(of: isTrimmed) { _, newValue in onCompletionChange(newValue) }
    }

    private func waveform(width: CGFloat, height: CGFloat, playhead: Double) -> some View {
        let startX = x(for: trimStart, width: width)
        let endX = x(for: trimEnd, width: width)
        let barSpacing = width / CGFloat(Self.barCount)

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.16))

            // Annotated segments
            segmentShade(from: 0, to: Self.introEnd, label: "Intro music", width: width, height: height)
            segmentShade(from: Self.outroStart, to: Self.duration, label: "Sponsor", width: width, height: height)

            // Bars
            HStack(alignment: .center, spacing: 0) {
                ForEach(0..<Self.barCount, id: \.self) { i in
                    let barX = CGFloat(i) * barSpacing + barSpacing / 2
                    let inside = barX >= startX && barX <= endX
                    let played = inside && barX <= x(for: playhead, width: width)
                    Capsule()
                        .fill(played ? PracticePalette.gold : (inside ? Color.white.opacity(0.85) : Color.white.opacity(0.22)))
                        .frame(width: max(1, barSpacing * 0.55), height: max(3, CGFloat(Self.levels[i]) * (height - 34)))
                        .frame(width: barSpacing)
                }
            }
            .frame(width: width, height: height)

            // Trimmed-away dimming
            Rectangle().fill(Color.black.opacity(0.35)).frame(width: max(0, startX), height: height)
            Rectangle().fill(Color.black.opacity(0.35)).frame(width: max(0, width - endX), height: height).offset(x: endX)

            // Selection frame
            Rectangle()
                .strokeBorder(PracticePalette.gold, lineWidth: 2)
                .frame(width: max(2, endX - startX), height: height)
                .offset(x: startX)

            // Playhead
            if isPlaying || playhead > trimStart {
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: height)
                    .shadow(color: .white.opacity(0.8), radius: 3)
                    .offset(x: x(for: playhead, width: width) - 1)
            }

            trimHandle(.start, width: width, height: height)
                .offset(x: startX - 7)
            trimHandle(.end, width: width, height: height)
                .offset(x: endX - 7)
        }
        .coordinateSpace(name: Self.waveSpace)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private static let waveSpace = "podcastWaveform"

    private func segmentShade(from: Double, to: Double, label: String, width: CGFloat, height: CGFloat) -> some View {
        let x0 = x(for: from, width: width)
        let x1 = x(for: to, width: width)
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(red: 0.6, green: 0.4, blue: 1.0).opacity(0.22))
            Text(label)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
                .padding(4)
        }
        .frame(width: max(0, x1 - x0), height: height)
        .offset(x: x0)
    }

    private func trimHandle(_ handle: Handle, width: CGFloat, height: CGFloat) -> some View {
        let active = draggingHandle == handle
        return ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(PracticePalette.gold)
                .frame(width: 14, height: height)
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Capsule().fill(Color.black.opacity(0.45)).frame(width: 2, height: 8)
                }
            }
            .rotationEffect(.degrees(90))
            .frame(width: 14)
        }
        .scaleEffect(x: active ? 1.25 : 1, y: 1)
        .shadow(color: PracticePalette.gold.opacity(active ? 0.8 : 0.3), radius: active ? 6 : 2)
        .contentShape(Rectangle().inset(by: -6))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.waveSpace))
                .onChanged { value in
                    draggingHandle = handle
                    let newX = min(max(0, value.location.x), width)
                    let seconds = Double(newX / width) * Self.duration
                    let minimumLength: Double = 60
                    if handle == .start {
                        trimStart = min(max(0, seconds), trimEnd - minimumLength)
                    } else {
                        trimEnd = max(min(Self.duration, seconds), trimStart + minimumLength)
                    }
                }
                .onEnded { _ in
                    draggingHandle = nil
                    restartPlayback()
                }
        )
        .help(handle == .start ? "Trim start" : "Trim end")
    }

    private func timeReadout(_ label: String, _ seconds: Double) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            MiniFieldLabel(text: label)
            Text(Self.timecode(seconds))
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.black.opacity(0.8))
        }
    }

    // MARK: Logic

    private var isTrimmed: Bool {
        trimStart >= Self.introEnd && trimEnd <= Self.outroStart && (trimEnd - trimStart) >= 10 * 60
    }

    private func x(for seconds: Double, width: CGFloat) -> CGFloat {
        CGFloat(seconds / Self.duration) * width
    }

    private func playheadPosition(at date: Date) -> Double {
        guard isPlaying else { return playbackAnchorPosition }
        let length = max(1, trimEnd - trimStart)
        let elapsed = date.timeIntervalSince(playbackAnchorDate) * playbackRate
        let offset = (playbackAnchorPosition - trimStart + elapsed).truncatingRemainder(dividingBy: length)
        return trimStart + max(0, offset)
    }

    private func togglePlayback() {
        if isPlaying {
            playbackAnchorPosition = playheadPosition(at: Date())
            isPlaying = false
        } else {
            if playbackAnchorPosition < trimStart || playbackAnchorPosition > trimEnd {
                playbackAnchorPosition = trimStart
            }
            playbackAnchorDate = Date()
            isPlaying = true
        }
    }

    private func restartPlayback() {
        playbackAnchorPosition = trimStart
        playbackAnchorDate = Date()
    }

    private static func timecode(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 6. Flyer Annotate

/// A region of the flyer (in ink-canvas coordinates) that counts as annotated once a single
/// stroke either circles it or highlights / underlines across it.
