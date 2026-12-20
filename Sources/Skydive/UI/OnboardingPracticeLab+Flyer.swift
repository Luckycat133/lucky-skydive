import SwiftUI

struct OnboardingInkTarget: Identifiable, Equatable {
    let id: String
    let label: String
    var rect: CGRect

    func isAnnotated(by stroke: [CGPoint]) -> Bool {
        guard stroke.count >= 4, rect.width > 0, rect.height > 0 else { return false }
        return isCircled(by: stroke) || isHighlighted(by: stroke)
    }

    /// A loop that stays near the target, covers it, and winds ≥ 300° around its centre.
    func isCircled(by stroke: [CGPoint]) -> Bool {
        let halo = rect.insetBy(dx: -max(28, rect.width * 0.35), dy: -max(34, rect.height * 1.4))
        let nearby = stroke.filter { halo.contains($0) }.count
        guard Double(nearby) >= Double(stroke.count) * 0.8 else { return false }

        let bounds = Self.boundingBox(of: stroke)
        let covered = bounds.intersection(rect)
        guard !covered.isNull, covered.width * covered.height >= rect.width * rect.height * 0.75 else { return false }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        var winding: CGFloat = 0
        var previous: CGFloat?
        for point in stroke {
            let dx = point.x - center.x
            let dy = point.y - center.y
            guard dx * dx + dy * dy > 4 else { continue }
            let angle = atan2(dy, dx)
            if let previous {
                var delta = angle - previous
                while delta > .pi { delta -= 2 * .pi }
                while delta < -.pi { delta += 2 * .pi }
                winding += delta
            }
            previous = angle
        }
        return abs(winding) >= .pi * 5 / 3
    }

    /// A mostly-horizontal swipe through the text band spanning ≥ 70% of its width.
    func isHighlighted(by stroke: [CGPoint]) -> Bool {
        let band = rect.insetBy(dx: -8, dy: -max(6, rect.height * 0.35))
        let inBand = stroke.filter { band.contains($0) }
        guard inBand.count >= 3, Double(inBand.count) >= Double(stroke.count) * 0.7 else { return false }
        let xs = inBand.map(\.x)
        guard let minX = xs.min(), let maxX = xs.max() else { return false }
        return maxX - minX >= rect.width * 0.7
    }

    static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

struct OnboardingFlyer: View {
    var onCompletionChange: (Bool) -> Void

    enum Tool: String, CaseIterable, Identifiable {
        case pen = "Pen"
        case highlighter = "Highlighter"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .pen: return "pencil.tip"
            case .highlighter: return "highlighter"
            }
        }

        var lineWidth: CGFloat {
            switch self {
            case .pen: return 3.2
            case .highlighter: return 15
            }
        }

        var color: Color {
            switch self {
            case .pen: return Color(red: 0.13, green: 0.36, blue: 0.98)
            case .highlighter: return Color(red: 1.0, green: 0.93, blue: 0.20).opacity(0.55)
            }
        }
    }

    struct InkStroke: Identifiable {
        let id = UUID()
        var tool: Tool
        var points: [CGPoint]
    }

    private static let targetSpecs: [(id: String, label: String)] = [
        ("date", "Festival date"),
        ("venue", "Venue")
    ]
    private static let canvasSpace = "flyerInkCanvas"
    private static let posterSize = CGSize(width: 262, height: 352)

    @State private var strokes: [InkStroke] = []
    @State private var liveStroke: InkStroke?
    @State private var tool: Tool = .pen
    @State private var targetRects: [String: CGRect] = [:]

    private var targets: [OnboardingInkTarget] {
        Self.targetSpecs.compactMap { spec in
            targetRects[spec.id].map { OnboardingInkTarget(id: spec.id, label: spec.label, rect: $0) }
        }
    }

    private var annotatedIDs: Set<String> {
        Set(targets.filter { target in strokes.contains { target.isAnnotated(by: $0.points) } }.map(\.id))
    }

    private var isComplete: Bool {
        annotatedIDs.count == Self.targetSpecs.count
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            inkCanvas
            sidePanel
        }
        .onChange(of: isComplete) { _, newValue in onCompletionChange(newValue) }
    }

    // MARK: Canvas

    private var inkCanvas: some View {
        let annotated = annotatedIDs
        return ZStack {
            flyerArtwork

            // Confirmation glow on targets that have been marked.
            ForEach(targets.filter { annotated.contains($0.id) }) { target in
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(PracticePalette.mint, lineWidth: 2)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(PracticePalette.mint.opacity(0.12)))
                    .frame(width: target.rect.width + 12, height: target.rect.height + 8)
                    .position(x: target.rect.midX, y: target.rect.midY)
                    .transition(.opacity)
            }

            Canvas { context, _ in
                for stroke in strokes + (liveStroke.map { [$0] } ?? []) {
                    guard stroke.points.count > 1 else { continue }
                    var path = Path()
                    path.addLines(stroke.points)
                    context.stroke(
                        path,
                        with: .color(stroke.tool.color),
                        style: StrokeStyle(lineWidth: stroke.tool.lineWidth, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: Self.posterSize.width, height: Self.posterSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .coordinateSpace(name: Self.canvasSpace)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if liveStroke == nil {
                        liveStroke = InkStroke(tool: tool, points: [value.location])
                    } else {
                        liveStroke?.points.append(value.location)
                    }
                }
                .onEnded { _ in
                    if let stroke = liveStroke, stroke.points.count > 1 {
                        withAnimation(.easeOut(duration: 0.2)) { strokes.append(stroke) }
                    }
                    liveStroke = nil
                }
        )
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .accessibilityLabel("Summer Sound Festival flyer ink canvas")
    }

    /// Clean-room procedural festival poster: sunset gradient, striped retro sun, sound waves.
    private var flyerArtwork: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.19, green: 0.09, blue: 0.36),
                    Color(red: 0.62, green: 0.18, blue: 0.48),
                    Color(red: 0.96, green: 0.45, blue: 0.30),
                    Color(red: 1.0, green: 0.76, blue: 0.40)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Canvas { context, size in
                // Striped retro sun.
                let sunRadius = size.width * 0.30
                let sunCenter = CGPoint(x: size.width / 2, y: size.height * 0.47)
                let sunRect = CGRect(x: sunCenter.x - sunRadius, y: sunCenter.y - sunRadius, width: sunRadius * 2, height: sunRadius * 2)
                context.drawLayer { layer in
                    layer.fill(
                        Path(ellipseIn: sunRect),
                        with: .linearGradient(
                            Gradient(colors: [Color(red: 1.0, green: 0.90, blue: 0.45), Color(red: 1.0, green: 0.48, blue: 0.36)]),
                            startPoint: CGPoint(x: sunCenter.x, y: sunRect.minY),
                            endPoint: CGPoint(x: sunCenter.x, y: sunRect.maxY)
                        )
                    )
                    layer.blendMode = .destinationOut
                    for i in 0..<6 {
                        let gap = 2.0 + CGFloat(i) * 1.4
                        let y = sunCenter.y + CGFloat(i) * sunRadius / 6 + 4
                        layer.fill(Path(CGRect(x: sunRect.minX, y: y, width: sunRect.width, height: gap)), with: .color(.black))
                    }
                }

                // Sound waves rolling across the lower third.
                for wave in 0..<4 {
                    var path = Path()
                    let baseY = size.height * (0.74 + CGFloat(wave) * 0.045)
                    let amplitude = 5.0 + CGFloat(wave) * 1.5
                    path.move(to: CGPoint(x: 0, y: baseY))
                    for x in stride(from: CGFloat(0), through: size.width, by: 4) {
                        let y = baseY + sin(x / 18 + CGFloat(wave) * 0.9) * amplitude
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    context.stroke(path, with: .color(.white.opacity(0.22 - Double(wave) * 0.04)), lineWidth: 1.4)
                }

                // Equaliser bars along the bottom edge.
                let bars = 26
                let barWidth = size.width / CGFloat(bars)
                for i in 0..<bars {
                    let level = 0.35 + 0.65 * abs(sin(Double(i) * 0.77) * cos(Double(i) * 0.31))
                    let height = CGFloat(level) * 22
                    let rect = CGRect(x: CGFloat(i) * barWidth + 1.5, y: size.height - height, width: barWidth - 3, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Color(red: 0.28, green: 0.10, blue: 0.36).opacity(0.55)))
                }
            }

            VStack(spacing: 0) {
                Text("RIVERSIDE ARTS COLLECTIVE PRESENTS")
                    .font(.system(size: 7.5, weight: .bold))
                    .tracking(1.6)
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 16)
                Text("SUMMER SOUND")
                    .font(.system(size: 27, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.top, 6)
                Text("FESTIVAL")
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .tracking(7)
                    .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.55))

                flyerTarget("date") {
                    Text("SAT · AUG 22 · 2026")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(.white)
                }
                .padding(.top, 10)

                Text("Gates 4 PM · Music till midnight")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 2)

                Spacer(minLength: 0)

                Text("Velvet Harbor · Lumen Drive · Okra Moon\nThe Quiet Static · Paper Lanterns")
                    .font(.system(size: 9, weight: .bold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .lineSpacing(2)

                flyerTarget("venue") {
                    Text("Riverside Amphitheater · Bay City")
                        .font(.system(size: 11.5, weight: .heavy))
                        .foregroundStyle(Color(red: 0.24, green: 0.08, blue: 0.30))
                }
                .padding(.top, 10)

                Text("Tickets $45 · All ages · Rain or shine")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.08, blue: 0.30).opacity(0.75))
                    .padding(.top, 3)
                    .padding(.bottom, 30)
            }
            .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
        }
    }

    /// Measures a flyer element's frame in ink-canvas coordinates so goal checks use real layout.
    private func flyerTarget<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.canvasSpace))
            } action: { rect in
                targetRects[id] = rect
            }
    }

    // MARK: Side panel

    private var sidePanel: some View {
        let annotated = annotatedIDs
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                MiniFieldLabel(text: "Goal")
                Text("Circle or highlight the festival date and the venue so a friend can't miss them.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.black.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.targetSpecs, id: \.id) { spec in
                    let done = annotated.contains(spec.id)
                    HStack(spacing: 7) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? PracticePalette.mint : Color.black.opacity(0.3))
                        Text(spec.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.black.opacity(done ? 0.85 : 0.6))
                            .strikethrough(done, color: PracticePalette.mint)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                MiniFieldLabel(text: "Tool")
                Picker("Tool", selection: $tool) {
                    ForEach(Tool.allCases) { tool in
                        Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { _ = strokes.popLast() }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(strokes.isEmpty)
                Button("Clear") {
                    withAnimation(.easeOut(duration: 0.2)) { strokes.removeAll() }
                }
                .disabled(strokes.isEmpty)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer(minLength: 0)

            if isComplete {
                MiniAppStatusBanner(tone: .success, text: "Date and venue marked — the flyer is ready to share.")
            } else if strokes.isEmpty {
                MiniAppStatusBanner(tone: .info, text: "Drag on the flyer to draw. Loop around text, or swipe the highlighter across it.")
            } else {
                MiniAppStatusBanner(tone: .warning, text: "\(annotated.count) of \(Self.targetSpecs.count) marked — keep each loop close to its line of text.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 7. Video Search

/// Clean-room procedural storyboard player (sunset → city → sunrise → night sky). The goal is to
/// find and mark the frame where the sun's disc fully clears the horizon — exactly `0:14`.
