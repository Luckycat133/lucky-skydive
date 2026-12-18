import AppKit
import Combine
import DesktopCapture
import ImageIO
import SkydiveSupport
import SwiftUI

/// Live Appearance preview: the user's actual desktop wallpaper (twilight gradient fallback) behind an
/// interactive `BlossomMetalSurface` and an animated agent cursor rendered with the selected treatment.
/// A simulated voice slider drives the blossom through the selected `BlossomTimingPreset` envelope.
struct AppearanceLivePreviewCard: View {
    var cursorTreatment: CursorTreatment
    var blossomTiming: BlossomTimingPreset
    var accentColor: Color = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    @State private var wallpaper: NSImage?
    @State private var simulatedVoice: Double = 0.45
    @State private var thinking = false
    @State private var envelope: Float = 0
    @State private var startDate = Date()

    private let meterTick = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                PreviewWallpaperBackdrop(image: wallpaper)

                BlossomMetalSurface(
                    voiceActive: simulatedVoice > 0.02,
                    working: thinking,
                    speechLevel: envelope,
                    isOrb: true,
                    showsCenterMark: true,
                    accentColor: accentColor
                )
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                .help("Hover or press to feel the Blossom react")

                TimelineView(.animation) { timeline in
                    AgentCursorPreviewCanvas(
                        treatment: cursorTreatment,
                        elapsed: timeline.date.timeIntervalSince(startDate)
                    )
                }
                .allowsHitTesting(false)

                VStack {
                    HStack {
                        Spacer()
                        Text(cursorTreatment.displayName)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    Spacer()
                }
                .padding(10)
            }
            .frame(height: 188)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.8)
            )

            HStack(spacing: 10) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Slider(value: $simulatedVoice, in: 0...1)
                    .help("Simulated microphone level")
                Text(String(format: "%3.0f%%", simulatedVoice * 100))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
                Toggle("Thinking", isOn: $thinking)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
        .padding(.vertical, 4)
        .task { await loadWallpaper() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            Task { await loadWallpaper() }
        }
        .onReceive(meterTick) { date in
            stepEnvelope(at: date)
        }
    }

    /// Simulated speech envelope: a syllable-like flutter scaled by the slider, smoothed with the
    /// preset's real attack/release coefficients so timing presets are visibly different.
    private func stepEnvelope(at date: Date) {
        let t = date.timeIntervalSince(startDate)
        let level = Float(simulatedVoice)
        let syllables = 0.55 + 0.45 * sin(t * 9.3) * sin(t * 3.1 + 0.7)
        let pauses: Double = sin(t * 0.9) > -0.55 ? 1 : 0.08
        let target = level * Float(max(0, syllables) * pauses)
        let coefficient = target > envelope ? blossomTiming.meterAttack : blossomTiming.meterRelease
        envelope += (target - envelope) * coefficient
        if envelope < 0.002 { envelope = 0 }
    }

    private func loadWallpaper() async {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            wallpaper = nil
            return
        }
        wallpaper = await Task.detached(priority: .utility) {
            PreviewWallpaperBackdrop.downsampledImage(at: url, maxPixelSize: 1100)
        }.value
    }
}

// MARK: - Wallpaper backdrop

private struct PreviewWallpaperBackdrop: View {
    var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Self.twilightGradient
            }
            // Gentle vignette so the glass blossom and cursor read on bright wallpapers.
            RadialGradient(
                colors: [.clear, .black.opacity(0.28)],
                center: .center,
                startRadius: 40,
                endRadius: 260
            )
        }
        .animation(.easeInOut(duration: 0.35), value: image != nil)
    }

    static let twilightGradient = LinearGradient(
        colors: [
            Color(red: 0.10, green: 0.11, blue: 0.30),
            Color(red: 0.33, green: 0.22, blue: 0.52),
            Color(red: 0.82, green: 0.45, blue: 0.48),
            Color(red: 0.98, green: 0.70, blue: 0.47)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Decodes a thumbnail via ImageIO so large / HEIC dynamic wallpapers stay cheap. Returns `nil` for
    /// non-image desktop sources (folders, aerial `.madesktop` bundles), which triggers the gradient fallback.
    nonisolated static func downsampledImage(at url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

// MARK: - Animated agent cursor

/// Mirrors `AgentCursorCanvasView` visuals in SwiftUI: rounded Skydive dart, press recoil, velocity tilt,
/// and double frosted ripple rings, gated by treatment exactly like the real overlay.
private struct AgentCursorPreviewCanvas: View {
    var treatment: CursorTreatment
    var elapsed: TimeInterval

    private static let clickPeriod: Double = 2.4
    private static let rippleDuration: Double = 0.68
    private static let pressDuration: Double = 0.22

    var body: some View {
        Canvas { context, size in
            let position = Self.position(at: elapsed, in: size)
            let ahead = Self.position(at: elapsed + 1.0 / 60.0, in: size)
            let velocity = CGVector(dx: (ahead.x - position.x) * 60, dy: (ahead.y - position.y) * 60)

            let sinceClick = elapsed.truncatingRemainder(dividingBy: Self.clickPeriod)
            let clickPoint = Self.position(at: elapsed - sinceClick, in: size)
            let isSecondary = Int(elapsed / Self.clickPeriod) % 4 == 3

            if treatment != .system {
                drawRipple(in: &context, at: clickPoint, progress: sinceClick / Self.rippleDuration, secondary: isSecondary)
            }

            switch treatment {
            case .system:
                drawSystemArrow(in: &context, at: position)
            case .clickEffects:
                break
            case .skydive, .cua, .black:
                let press = sinceClick < Self.pressDuration ? 1 - sinceClick / Self.pressDuration : 0
                drawDart(in: &context, at: position, velocity: velocity, press: press)
            }
        }
    }

    /// Lissajous glide that dwells briefly at each click point, like the agent's eased moves.
    static func position(at t: TimeInterval, in size: CGSize) -> CGPoint {
        let phase = t / clickPeriod
        let segment = floor(phase)
        let local = phase - segment
        let eased = local < 0.45 ? 0 : min(1, (local - 0.45) / 0.55)
        let smooth = eased * eased * (3 - 2 * eased)
        let s = segment + smooth
        let x = 0.5 + 0.36 * sin(s * 1.7 + 0.4)
        let y = 0.5 + 0.30 * sin(s * 2.3 + 1.1)
        return CGPoint(x: x * size.width, y: y * size.height)
    }

    private func drawRipple(in context: inout GraphicsContext, at point: CGPoint, progress p: Double, secondary: Bool) {
        guard p >= 0, p <= 1 else { return }
        let eased = 1 - pow(1 - p, 3)
        let fade = pow(1 - p, 1.45)
        let outerR = 14 + eased * 34
        let innerR = 9 + eased * 18
        let tint = secondary
            ? Color(red: 0.56, green: 0.44, blue: 0.98)
            : Color(red: 0.48, green: 0.72, blue: 1.0)

        let outer = Path(ellipseIn: CGRect(x: point.x - outerR, y: point.y - outerR, width: outerR * 2, height: outerR * 2))
        context.fill(outer, with: .color(tint.opacity(0.14 * fade)))
        context.stroke(outer, with: .color(.white.opacity(0.65 * fade)), lineWidth: 1.8 * (1 - 0.35 * p))

        let inner = Path(ellipseIn: CGRect(x: point.x - innerR, y: point.y - innerR, width: innerR * 2, height: innerR * 2))
        context.stroke(inner, with: .color(.white.opacity(0.88 * fade)), lineWidth: 1.35)
    }

    private func drawDart(in context: inout GraphicsContext, at point: CGPoint, velocity: CGVector, press: Double) {
        var ctx = context
        let speed = hypot(velocity.dx, velocity.dy)
        let tilt = max(-0.18, min(0.18, velocity.dx / 2400))
        let pressScale = 1 - 0.12 * press
        let stretch = 1 + min(0.08, speed / 4500)

        ctx.translateBy(x: point.x, y: point.y)
        ctx.rotate(by: .radians(tilt))
        ctx.scaleBy(x: pressScale * stretch, y: pressScale / sqrt(stretch))

        let path = Self.dartPath
        let fill: Color
        let rimWidth: CGFloat
        switch treatment {
        case .cua:
            fill = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0).opacity(0.98)
            rimWidth = 2.2
        case .black:
            fill = .black
            rimWidth = 2.6
        default:
            fill = Color(red: 0.05, green: 0.06, blue: 0.09).opacity(0.96)
            rimWidth = 2.2
        }

        var shadowed = ctx
        shadowed.addFilter(.shadow(color: .black.opacity(0.38), radius: 4, x: 0, y: 3))
        shadowed.fill(path, with: .color(fill))
        ctx.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: rimWidth, lineCap: .round, lineJoin: .round))
    }

    private func drawSystemArrow(in context: inout GraphicsContext, at point: CGPoint) {
        let image = NSCursor.arrow.image
        let hotSpot = NSCursor.arrow.hotSpot
        let rect = CGRect(x: point.x - hotSpot.x, y: point.y - hotSpot.y, width: image.size.width, height: image.size.height)
        context.draw(Image(nsImage: image), in: rect)
    }

    /// Same rounded dart silhouette as `SkydiveCursorOverlay` (hotspot at 0,0, y down).
    private static let dartPath: Path = {
        let path = CGMutablePath()
        let tip = CGPoint(x: 1.5, y: 1.5)
        let bottom = CGPoint(x: 7.5, y: 23.5)
        let notch = CGPoint(x: 12.6, y: 16.2)
        let right = CGPoint(x: 22.8, y: 12.2)
        path.move(to: CGPoint(x: (tip.x + bottom.x) * 0.5, y: (tip.y + bottom.y) * 0.5))
        path.addArc(tangent1End: bottom, tangent2End: notch, radius: 3.4)
        path.addArc(tangent1End: notch, tangent2End: right, radius: 2.2)
        path.addArc(tangent1End: right, tangent2End: tip, radius: 3.4)
        path.addArc(tangent1End: tip, tangent2End: bottom, radius: 2.4)
        path.closeSubpath()
        return Path(path)
    }()
}
