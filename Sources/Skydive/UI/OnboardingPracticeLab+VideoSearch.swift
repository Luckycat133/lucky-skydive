import SwiftUI

struct OnboardingVideoSearch: View {
    var onCompletionChange: (Bool) -> Void

    enum Scene: Int, CaseIterable, Identifiable {
        case sunset
        case city
        case sunrise
        case night

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .sunset: return "Sunset"
            case .city: return "City Lights"
            case .sunrise: return "Sunrise"
            case .night: return "Night Sky"
            }
        }

        var symbol: String {
            switch self {
            case .sunset: return "sunset.fill"
            case .city: return "building.2.fill"
            case .sunrise: return "sunrise.fill"
            case .night: return "moon.stars.fill"
            }
        }

        var tint: Color {
            switch self {
            case .sunset: return Color(red: 0.95, green: 0.50, blue: 0.32)
            case .city: return Color(red: 0.36, green: 0.34, blue: 0.70)
            case .sunrise: return Color(red: 1.0, green: 0.74, blue: 0.42)
            case .night: return Color(red: 0.12, green: 0.16, blue: 0.38)
            }
        }

        var start: Double { Double(rawValue) * OnboardingVideoSearch.sceneLength }

        static func at(_ time: Double) -> Scene {
            let index = Int(max(0, time) / OnboardingVideoSearch.sceneLength)
            return Scene(rawValue: min(index, Scene.allCases.count - 1)) ?? .night
        }
    }

    static let sceneLength: Double = 6
    static let duration: Double = sceneLength * Double(Scene.allCases.count) // 0:24
    /// Whole second (as shown by the timecode) where the sun's lower limb meets the horizon.
    static let targetSecond = 14
    /// Storyboard frame step (10 fps).
    private static let frameStep: Double = 0.1

    @State private var isPlaying = false
    @State private var anchorDate = Date()
    @State private var anchorPosition: Double = 0
    @State private var markedTime: Double?

    private var isComplete: Bool {
        markedTime.map { Int($0) == Self.targetSecond } ?? false
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let time = position(at: context.date)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    player(time)
                        .frame(width: 400, height: 225)
                    sidePanel(time)
                }
                scrubber(time)
                    .frame(height: 30)
                controls(time)
                statusBanner
                Spacer(minLength: 0)
            }
        }
        .onChange(of: isComplete) { _, newValue in onCompletionChange(newValue) }
    }

    // MARK: Player

    private func player(_ time: Double) -> some View {
        let scene = Scene.at(time)
        return ZStack {
            Canvas { context, size in
                Self.drawFrame(at: time, in: &context, size: size)
            }

            VStack {
                HStack {
                    Label("SCENE \(scene.rawValue + 1) · \(scene.title.uppercased())", systemImage: scene.symbol)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.35)))
                    Spacer()
                }
                Spacer()
                HStack {
                    Spacer()
                    Text(Self.timecode(time, tenths: true))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.45)))
                }
            }
            .padding(8)

            if !isPlaying {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white.opacity(0.75))
                    .shadow(color: .black.opacity(0.3), radius: 6)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { togglePlayback() }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .accessibilityLabel("Storyboard video, \(scene.title), \(Self.timecode(time, tenths: false))")
    }

    private func sidePanel(_ time: Double) -> some View {
        let current = Scene.at(time)
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                MiniFieldLabel(text: "Find this frame")
                Text("The moment the sun's disc fully clears the horizon.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.black.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                MiniFieldLabel(text: "Scenes")
                ForEach(Scene.allCases) { scene in
                    Button {
                        seek(to: scene.start)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: scene.symbol)
                                .frame(width: 16)
                                .foregroundStyle(scene.tint)
                            Text(scene.title)
                                .font(.system(size: 11.5, weight: scene == current ? .semibold : .regular))
                            Spacer()
                            Text(Self.timecode(scene.start, tenths: false))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Color.black.opacity(0.5))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(scene == current ? PracticePalette.skyBlue.opacity(0.12) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Jump to \(scene.title)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Timeline scrubber

    private func scrubber(_ time: Double) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let playheadX = CGFloat(time / Self.duration) * width
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(Scene.allCases) { scene in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(scene.tint.opacity(0.85))
                            Image(systemName: scene.symbol)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.leading, 5)
                        }
                    }
                }
                .frame(height: 18)

                // Second ticks.
                ForEach(1..<Int(Self.duration), id: \.self) { second in
                    Rectangle()
                        .fill(Color.white.opacity(second % 6 == 0 ? 0 : 0.35))
                        .frame(width: 1, height: 6)
                        .offset(x: CGFloat(Double(second) / Self.duration) * width, y: 6)
                }

                if let markedTime {
                    let markX = CGFloat(markedTime / Self.duration) * width
                    Image(systemName: "flag.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isComplete ? PracticePalette.mint : PracticePalette.danger)
                        .offset(x: markX - 2, y: -12)
                }

                Capsule()
                    .fill(Color.white)
                    .frame(width: 4, height: 26)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .offset(x: min(max(0, playheadX - 2), width - 4))
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = min(max(0, value.location.x / max(1, width)), 1)
                        seek(to: Double(fraction) * Self.duration)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(Self.timecode(time, tenths: false))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(by: 1)
            case .decrement: step(by: -1)
            @unknown default: break
            }
        }
    }

    // MARK: Controls

    private func controls(_ time: Double) -> some View {
        HStack(spacing: 8) {
            Button {
                togglePlayback()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(PracticePalette.skyBlue))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .help(isPlaying ? "Pause" : "Play")

            Button { step(by: -Self.frameStep) } label: { Image(systemName: "backward.frame.fill") }
                .help("Previous frame")
            Button { step(by: Self.frameStep) } label: { Image(systemName: "forward.frame.fill") }
                .help("Next frame")

            Text("\(Self.timecode(time, tenths: true)) / \(Self.timecode(Self.duration, tenths: false))")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.black.opacity(0.75))

            Spacer()

            Button {
                markedTime = Self.quantized(position(at: Date()))
            } label: {
                Label("Mark Target Frame", systemImage: "flag.fill")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(PracticePalette.skyBlue)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let markedTime {
            let stamp = Self.timecode(markedTime, tenths: false)
            let scene = Scene.at(markedTime)
            if isComplete {
                MiniAppStatusBanner(tone: .success, text: "Marked \(stamp) — the sun has just cleared the horizon. Nice find!")
            } else if scene == .sunrise && Int(markedTime) < Self.targetSecond {
                MiniAppStatusBanner(tone: .warning, text: "Marked \(stamp) — the sun is still rising through the horizon. Nudge forward.")
            } else if scene == .sunrise {
                MiniAppStatusBanner(tone: .warning, text: "Marked \(stamp) — the sun is already well above the horizon. Step back a little.")
            } else {
                MiniAppStatusBanner(tone: .warning, text: "Marked \(stamp) — that's the \(scene.title.lowercased()) scene. Look for the sunrise.")
            }
        } else {
            MiniAppStatusBanner(tone: .info, text: "Play or scrub the storyboard, then press Mark Target Frame on the right moment.")
        }
    }

    // MARK: Playback logic

    private func position(at date: Date) -> Double {
        guard isPlaying else { return anchorPosition }
        let elapsed = date.timeIntervalSince(anchorDate)
        return (anchorPosition + elapsed).truncatingRemainder(dividingBy: Self.duration)
    }

    private func togglePlayback() {
        if isPlaying {
            anchorPosition = position(at: Date())
            isPlaying = false
        } else {
            if anchorPosition >= Self.duration - Self.frameStep { anchorPosition = 0 }
            anchorDate = Date()
            isPlaying = true
        }
    }

    private func seek(to time: Double) {
        isPlaying = false
        anchorPosition = Self.quantized(min(max(0, time), Self.duration - Self.frameStep))
    }

    private func step(by delta: Double) {
        seek(to: position(at: Date()) + delta)
    }

    private static func quantized(_ time: Double) -> Double {
        ((time / frameStep) + 1e-6).rounded(.down) * frameStep
    }

    private static func timecode(_ seconds: Double, tenths: Bool) -> String {
        let clamped = max(0, seconds)
        let whole = Int(clamped)
        if tenths {
            let tenth = Int(((clamped - Double(whole)) * 10 + 1e-6).rounded(.down))
            return String(format: "%d:%02d.%d", whole / 60, whole % 60, min(tenth, 9))
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: Procedural storyboard artwork

    private static func drawFrame(at time: Double, in context: inout GraphicsContext, size: CGSize) {
        let scene = Scene.at(time)
        let local = time - scene.start
        switch scene {
        case .sunset: drawSunset(local, time, in: &context, size: size)
        case .city: drawCity(local, time, in: &context, size: size)
        case .sunrise: drawSunrise(local, time, in: &context, size: size)
        case .night: drawNight(local, time, in: &context, size: size)
        }
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r, green: g, blue: b)
    }

    private static func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ p: Double) -> Color {
        let t = min(max(p, 0), 1)
        return Color(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t)
    }

    /// Deterministic 0…1 hash for stable procedural layouts.
    private static func hash(_ n: Int) -> Double {
        let x = sin(Double(n) * 12.9898) * 43758.5453
        return x - floor(x)
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func fillSky(_ colors: [Color], to horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        context.fill(
            Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)),
            with: .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon))
        )
    }

    private static func fillSea(top: Color, bottom: Color, from horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        context.fill(
            Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon)),
            with: .linearGradient(Gradient(colors: [top, bottom]), startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: size.height))
        )
    }

    /// Sun disc + glow, clipped to the sky so it visibly rises / sinks through the horizon.
    private static func drawSun(center: CGPoint, radius: CGFloat, color: Color, horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        var sky = context
        sky.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)))
        sky.fill(
            circle(center, radius * 2.8),
            with: .radialGradient(Gradient(colors: [color.opacity(0.55), color.opacity(0)]), center: center, startRadius: radius * 0.8, endRadius: radius * 2.8)
        )
        sky.fill(circle(center, radius), with: .color(color))
    }

    private static func drawReflection(x: CGFloat, width: CGFloat, color: Color, strength: Double, time: Double, horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        guard strength > 0.01 else { return }
        let rows = 7
        let spacing = (size.height - horizon - 8) / CGFloat(rows)
        for i in 0..<rows {
            let shimmer = 0.75 + 0.25 * sin(time * 3.2 + Double(i) * 1.3)
            let w = width * CGFloat((1 - Double(i) * 0.09) * shimmer)
            let y = horizon + 5 + CGFloat(i) * spacing
            context.fill(
                Path(roundedRect: CGRect(x: x - w / 2, y: y, width: w, height: 2.2), cornerRadius: 1.1),
                with: .color(color.opacity(strength * (1 - Double(i) * 0.1)))
            )
        }
    }

    private static func drawSunset(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let p = local / sceneLength
        let horizon = size.height * 0.64
        fillSky(
            [mix((0.30, 0.18, 0.46), (0.16, 0.10, 0.32), p), mix((0.90, 0.40, 0.40), (0.62, 0.26, 0.42), p), mix((1.0, 0.70, 0.34), (0.92, 0.42, 0.30), p)],
            to: horizon, in: &context, size: size
        )
        let radius = size.height * 0.085
        let sunY = horizon - size.height * 0.24 + (size.height * 0.24 + radius) * CGFloat(p)
        let sunColor = rgb(1.0, 0.78, 0.40)
        drawSun(center: CGPoint(x: size.width * 0.42, y: sunY), radius: radius, color: sunColor, horizon: horizon, in: &context, size: size)
        fillSea(top: rgb(0.40, 0.20, 0.40), bottom: rgb(0.10, 0.07, 0.22), from: horizon, in: &context, size: size)
        drawReflection(x: size.width * 0.42, width: radius * 2.2, color: sunColor, strength: 0.65 * (1 - p), time: time, horizon: horizon, in: &context, size: size)
    }

    private static func drawCity(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let ground = size.height * 0.84
        fillSky([rgb(0.06, 0.08, 0.22), rgb(0.20, 0.18, 0.44), rgb(0.56, 0.36, 0.54)], to: ground, in: &context, size: size)

        var x: CGFloat = -4
        var index = 0
        while x < size.width {
            let buildingWidth = size.width * CGFloat(0.06 + 0.05 * hash(index))
            let buildingHeight = size.height * CGFloat(0.22 + 0.42 * hash(index + 17))
            let rect = CGRect(x: x, y: ground - buildingHeight, width: buildingWidth - 3, height: buildingHeight)
            context.fill(Path(rect), with: .color(rgb(0.08, 0.09, 0.19)))

            let columns = max(1, Int((rect.width - 6) / 7))
            let rows = max(1, Int((rect.height - 10) / 9))
            for row in 0..<rows {
                for column in 0..<columns {
                    let flicker = Int(time * 0.8 + hash(index * 7 + row) * 4)
                    guard hash(index * 131 + row * 17 + column * 7 + flicker) > 0.52 else { continue }
                    let window = CGRect(x: rect.minX + 4 + CGFloat(column) * 7, y: rect.minY + 6 + CGFloat(row) * 9, width: 3.5, height: 4.5)
                    context.fill(Path(window), with: .color(rgb(1.0, 0.84, 0.48).opacity(0.85)))
                }
            }
            x += buildingWidth
            index += 1
        }

        context.fill(Path(CGRect(x: 0, y: ground, width: size.width, height: size.height - ground)), with: .color(rgb(0.04, 0.04, 0.09)))
        for car in 0..<3 {
            let span = Double(size.width) + 40
            let carX = CGFloat((time * 70 + Double(car) * 150).truncatingRemainder(dividingBy: span)) - 20
            let laneY = ground + (size.height - ground) * (car.isMultiple(of: 2) ? 0.35 : 0.65)
            let tint = car.isMultiple(of: 2) ? rgb(1.0, 0.35, 0.30) : rgb(1.0, 0.95, 0.80)
            context.fill(Path(roundedRect: CGRect(x: carX, y: laneY - 1.5, width: 16, height: 3), cornerRadius: 1.5), with: .color(tint.opacity(0.9)))
        }
    }

    private static func drawSunrise(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let p = local / sceneLength
        let horizon = size.height * 0.64
        fillSky(
            [mix((0.10, 0.12, 0.32), (0.38, 0.58, 0.88), p), mix((0.50, 0.36, 0.58), (0.92, 0.72, 0.62), p), mix((0.96, 0.58, 0.40), (1.0, 0.86, 0.62), p)],
            to: horizon, in: &context, size: size
        )
        // Rises one radius per second: lower limb touches the horizon exactly at 0:14 (local 2.0 s).
        let radius = size.height * 0.08
        let centerY = horizon + radius - radius * CGFloat(local)
        let sunColor = rgb(1.0, 0.85, 0.46)
        drawSun(center: CGPoint(x: size.width * 0.6, y: centerY), radius: radius, color: sunColor, horizon: horizon, in: &context, size: size)
        fillSea(top: mix((0.30, 0.26, 0.46), (0.40, 0.56, 0.78), p), bottom: rgb(0.08, 0.10, 0.24), from: horizon, in: &context, size: size)
        drawReflection(x: size.width * 0.6, width: radius * 2.2, color: sunColor, strength: min(0.7, local * 0.3), time: time, horizon: horizon, in: &context, size: size)
        context.fill(Path(CGRect(x: 0, y: horizon - 0.5, width: size.width, height: 1)), with: .color(.white.opacity(0.35)))
    }

    private static func drawNight(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let horizon = size.height * 0.80
        fillSky([rgb(0.01, 0.02, 0.07), rgb(0.04, 0.06, 0.18), rgb(0.11, 0.13, 0.30)], to: horizon, in: &context, size: size)

        for i in 0..<70 {
            let point = CGPoint(x: CGFloat(hash(i)) * size.width, y: CGFloat(hash(i + 500)) * horizon * 0.92)
            let twinkle = 0.5 + 0.5 * sin(time * (1.5 + hash(i + 900) * 2) + Double(i))
            let radius = CGFloat(0.6 + hash(i + 300) * 1.1)
            context.fill(circle(point, radius), with: .color(.white.opacity(0.3 + 0.7 * twinkle)))
        }

        let moonCenter = CGPoint(x: size.width * 0.78, y: size.height * 0.24)
        let moonRadius = size.height * 0.08
        context.drawLayer { layer in
            layer.fill(circle(moonCenter, moonRadius), with: .color(rgb(0.96, 0.94, 0.86)))
            layer.blendMode = .destinationOut
            layer.fill(circle(CGPoint(x: moonCenter.x + moonRadius * 0.45, y: moonCenter.y - moonRadius * 0.15), moonRadius * 0.92), with: .color(.black))
        }

        if local >= 2.5 && local <= 3.3 {
            let q = (local - 2.5) / 0.8
            let head = CGPoint(x: size.width * CGFloat(0.15 + q * 0.35), y: size.height * CGFloat(0.12 + q * 0.18))
            let tail = CGPoint(x: head.x - 34, y: head.y - 17)
            var streak = Path()
            streak.move(to: tail)
            streak.addLine(to: head)
            context.stroke(
                streak,
                with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(1 - q * 0.6)]), startPoint: tail, endPoint: head),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
            )
        }

        var hills = Path()
        hills.move(to: CGPoint(x: 0, y: size.height))
        hills.addLine(to: CGPoint(x: 0, y: horizon))
        hills.addCurve(
            to: CGPoint(x: size.width, y: horizon + 6),
            control1: CGPoint(x: size.width * 0.3, y: horizon - 22),
            control2: CGPoint(x: size.width * 0.62, y: horizon + 20)
        )
        hills.addLine(to: CGPoint(x: size.width, y: size.height))
        hills.closeSubpath()
        context.fill(hills, with: .color(rgb(0.02, 0.03, 0.08)))
    }
}
