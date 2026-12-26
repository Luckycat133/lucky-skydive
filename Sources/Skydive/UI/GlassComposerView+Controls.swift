import AppKit
import DesktopControl
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

/// Signature Skydive Stop button: crisp white circle containing a dark navy rounded square.
struct SkydiveWhiteStopButton: View {
    var diameter: CGFloat = 28
    var squareSize: CGFloat = 9.5
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(hovered ? 1.0 : 0.96))
                    .frame(width: diameter, height: diameter)
                    .shadow(color: Color.black.opacity(0.16), radius: 4, y: 1)

                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color(red: 0.10, green: 0.16, blue: 0.34))
                    .frame(width: squareSize, height: squareSize)
            }
            .scaleEffect(hovered ? 1.06 : 1.0)
            .animation(.easeOut(duration: 0.14), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Stop Skydive (or press Escape twice)")
    }
}

struct FloatingTaskTitlePill: View {
    let title: String
    var shimmering: Bool = false

    var body: some View {
        Text(title)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.95))
            .lineLimit(1)
            .truncationMode(.tail)
            .titleShimmer(active: shimmering)
            .padding(.horizontal, 16)
            .padding(.vertical, 7.5)
            .frame(maxWidth: 320)
            .clipShape(Capsule())
            .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
            .shadow(color: Color.black.opacity(0.16), radius: 12, y: 5)
    }
}

/// Compact translucent pill surfaced when `session.log.connectionStatus` is `.slow` or `.degraded`.
struct SlowConnectionPillView: View {
    let status: SlowConnectionDetector.Status
    var reason: String? = nil

    private var labelText: String {
        status == .degraded ? "Degraded connection" : "Slow connection"
    }

    private var accentColor: Color {
        status == .degraded ? .orange : .yellow
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(accentColor)
            Text(labelText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.92))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
        .help(reason?.isEmpty == false ? (reason ?? labelText) : labelText)
    }
}

/// Vector reasoning effort speedometer (`composer-gauge-*`) with active arc, angled needle,
/// and subtle cyan/indigo glow for `high`, `extraHigh`, `max`, and `pro`.
struct ReasoningGaugeIcon: View {
    let effort: ReasoningEffort

    private var isBoosted: Bool {
        switch effort {
        case .high, .extraHigh, .max, .pro:
            return true
        case .none, .low, .medium:
            return false
        }
    }

    private var gaugeColor: Color {
        switch effort {
        case .none:
            return Color.primary.opacity(0.55)
        case .low:
            return Color(red: 0.32, green: 0.68, blue: 0.98)
        case .medium:
            return Color(red: 0.22, green: 0.56, blue: 0.98)
        case .high:
            return Color(red: 0.18, green: 0.72, blue: 1.00)
        case .extraHigh:
            return Color(red: 0.24, green: 0.52, blue: 0.98)
        case .max:
            return Color(red: 0.36, green: 0.44, blue: 0.98)
        case .pro:
            return Color(red: 0.44, green: 0.38, blue: 0.98)
        }
    }

    var body: some View {
        let progress = max(0.0, min(1.0, effort.gaugeProgress))
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.54)
            let radius = min(size.width, size.height) * 0.38
            let startDeg = 140.0
            let sweepDeg = 260.0
            let endDeg = startDeg + sweepDeg
            let activeEndDeg = startDeg + sweepDeg * progress

            var track = Path()
            track.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(endDeg),
                clockwise: false
            )
            context.stroke(
                track,
                with: .color(Color.primary.opacity(0.22)),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
            )

            var active = Path()
            active.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(activeEndDeg),
                clockwise: false
            )
            context.stroke(
                active,
                with: .color(gaugeColor),
                style: StrokeStyle(lineWidth: 1.9, lineCap: .round)
            )

            // Needle angled by `effort.gaugeProgress`
            let needleRad = activeEndDeg * .pi / 180.0
            let tip = CGPoint(
                x: center.x + cos(needleRad) * (radius * 0.78),
                y: center.y + sin(needleRad) * (radius * 0.78)
            )
            var needle = Path()
            needle.move(to: center)
            needle.addLine(to: tip)
            context.stroke(
                needle,
                with: .color(isBoosted ? gaugeColor : Color.primary.opacity(0.86)),
                style: StrokeStyle(lineWidth: 1.65, lineCap: .round)
            )

            let pivotRect = CGRect(x: center.x - 1.7, y: center.y - 1.7, width: 3.4, height: 3.4)
            context.fill(Path(ellipseIn: pivotRect), with: .color(isBoosted ? gaugeColor : Color.primary.opacity(0.86)))
        }
        .frame(width: 20, height: 20)
        .shadow(color: isBoosted ? gaugeColor.opacity(0.55) : .clear, radius: isBoosted ? 3.5 : 0)
    }

    static func menuImage(for effort: ReasoningEffort) -> NSImage {
        let size = NSSize(width: 22, height: 22)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let progress = max(0.0, min(1.0, effort.gaugeProgress))
            let center = CGPoint(x: rect.midX, y: rect.height * 0.54)
            let radius = min(rect.width, rect.height) * 0.37
            let startRad = CGFloat(140.0 * .pi / 180.0)
            let sweepRad = CGFloat(260.0 * .pi / 180.0)
            let endRad = startRad + sweepRad
            let activeEndRad = startRad + sweepRad * CGFloat(progress)

            let activeNSColor: NSColor
            switch effort {
            case .none: activeNSColor = NSColor.labelColor.withAlphaComponent(0.55)
            case .low: activeNSColor = NSColor(srgbRed: 0.25, green: 0.62, blue: 0.96, alpha: 0.95)
            case .medium: activeNSColor = NSColor(srgbRed: 0.16, green: 0.52, blue: 0.96, alpha: 0.95)
            case .high: activeNSColor = NSColor(srgbRed: 0.10, green: 0.68, blue: 0.98, alpha: 1.0)
            case .extraHigh: activeNSColor = NSColor(srgbRed: 0.20, green: 0.48, blue: 0.96, alpha: 1.0)
            case .max: activeNSColor = NSColor(srgbRed: 0.34, green: 0.40, blue: 0.96, alpha: 1.0)
            case .pro: activeNSColor = NSColor(srgbRed: 0.44, green: 0.34, blue: 0.96, alpha: 1.0)
            }

            ctx.setLineCap(.round)
            // Track arc
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(1.6)
            ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: false)
            ctx.strokePath()

            // Active progress arc
            ctx.setStrokeColor(activeNSColor.cgColor)
            ctx.setLineWidth(1.85)
            ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: activeEndRad, clockwise: false)
            ctx.strokePath()

            // Needle
            let needleLen = radius * 0.72
            let tip = CGPoint(x: center.x + cos(activeEndRad) * needleLen, y: center.y + sin(activeEndRad) * needleLen)
            ctx.setStrokeColor(activeNSColor.cgColor)
            ctx.setLineWidth(1.6)
            ctx.move(to: center)
            ctx.addLine(to: tip)
            ctx.strokePath()

            // Pivot dot
            ctx.setFillColor(activeNSColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: center.x - 1.6, y: center.y - 1.6, width: 3.2, height: 3.2))
            return true
        }
        img.isTemplate = false
        return img
    }
}

/// Custom vector terminal-shield badge (`composer-terminal-shield`) for Guardian safety cards.
struct ComposerTerminalShieldBadge: View {
    var accent: Color = .orange

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.14, blue: 0.28),
                            Color(red: 0.04, green: 0.08, blue: 0.18)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(accent.opacity(0.75), lineWidth: 1.1)
                )
                .frame(width: 22, height: 22)

            Canvas { context, size in
                // Tiny `>_` terminal glyph inside the shielded badge
                var chevron = Path()
                chevron.move(to: CGPoint(x: size.width * 0.26, y: size.height * 0.34))
                chevron.addLine(to: CGPoint(x: size.width * 0.46, y: size.height * 0.50))
                chevron.addLine(to: CGPoint(x: size.width * 0.26, y: size.height * 0.66))
                context.stroke(
                    chevron,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )

                var cursor = Path()
                cursor.move(to: CGPoint(x: size.width * 0.53, y: size.height * 0.66))
                cursor.addLine(to: CGPoint(x: size.width * 0.75, y: size.height * 0.66))
                context.stroke(
                    cursor,
                    with: .color(Color.white.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
            }
            .frame(width: 22, height: 22)
        }
        .shadow(color: accent.opacity(0.32), radius: 4, y: 1)
    }
}

extension View {
    @ViewBuilder
    func skydiveGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }
}

struct ComposerAttachmentChipsBar: View {
    let attachments: [ComposerAttachment]
    let onRemove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    ComposerAttachmentChipView(attachment: attachment) {
                        onRemove(attachment.id)
                    }
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
        }
        .frame(width: 404, alignment: .leading)
    }
}

private struct ComposerAttachmentChipView: View {
    let attachment: ComposerAttachment
    let onRemove: () -> Void

    private var thumbnailImage: NSImage? {
        guard let data = attachment.imageJPEGData else { return nil }
        return NSImage(data: data)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let nsImage = thumbnailImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: attachment.symbolName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0))
                    .frame(width: 18, height: 18)
            }

            VStack(alignment: .leading, spacing: 0.5) {
                Text(attachment.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.94))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 118, alignment: .leading)

                Text(attachment.formattedByteCount)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Remove \(attachment.displayName)")
            .accessibilityLabel("Remove \(attachment.displayName)")
        }
        .padding(.leading, 7)
        .padding(.trailing, 6)
        .padding(.vertical, 4.5)
        .skydiveGlassCapsule(style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
        .help("\(attachment.displayName) (\(attachment.mimeType), \(attachment.formattedByteCount))")
    }
}

struct GlassHoverClose<Content: View>: View {
    static var slotWidth: CGFloat { 40 }
    static var hideDelay: Duration { .milliseconds(120) }

    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var revealed = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        content()
            .padding(.trailing, Self.slotWidth)
            .overlay(alignment: .trailing) {
                if revealed {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .skydiveGlassCircle(style: .regular, interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Hide Composer")
                    .frame(width: Self.slotWidth - 4)
                    .transition(.scale(scale: 0.72).combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
            .onHover(perform: setHovering)
            .padding(.trailing, -Self.slotWidth)
            .onDisappear { hideTask?.cancel() }
    }

    private func setHovering(_ hovering: Bool) {
        hideTask?.cancel()
        hideTask = nil
        if hovering {
            withAnimation(.easeOut(duration: 0.16)) { revealed = true }
        } else {
            hideTask = Task { @MainActor in
                try? await Task.sleep(for: Self.hideDelay)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.16)) { revealed = false }
            }
        }
    }
}

