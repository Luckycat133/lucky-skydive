import AppKit
import ApplicationServices
import Metal
import MetalKit
import Observation
import QuartzCore
import SwiftUI

// MARK: - Title Shimmer

/// Smooth metallic sheen that sweeps across an active task title, mirroring Skydive's
/// `TitleShimmer` activity-platter treatment. The sheen is masked to the glyphs, so it
/// never bleeds onto the glass capsule, and it is fully disabled under Reduce Motion.
struct TitleShimmer: ViewModifier {
    var isActive: Bool
    /// Full cycle length: sweep (≈70%) followed by a calm rest (≈30%).
    var period: Double = 2.6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let sheenCore = Color(red: 0.93, green: 0.97, blue: 1.0)
    private static let sheenCobalt = Color(red: 0.42, green: 0.66, blue: 1.0)

    func body(content: Content) -> some View {
        content.overlay {
            if isActive && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let phase = t.truncatingRemainder(dividingBy: period) / period
                    GeometryReader { geo in
                        let width = max(1, geo.size.width)
                        let band = max(34, width * 0.42)
                        let progress = Self.smoothstep(min(1, phase / 0.7))
                        let centerX = -band + (width + band * 2) * CGFloat(progress)

                        LinearGradient(
                            stops: [
                                .init(color: Self.sheenCobalt.opacity(0), location: 0.0),
                                .init(color: Self.sheenCobalt.opacity(0.55), location: 0.34),
                                .init(color: Self.sheenCore.opacity(0.95), location: 0.5),
                                .init(color: Self.sheenCobalt.opacity(0.55), location: 0.66),
                                .init(color: Self.sheenCobalt.opacity(0), location: 1.0),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: band, height: geo.size.height * 3)
                        .rotationEffect(.degrees(18))
                        .position(x: centerX, y: geo.size.height / 2)
                        .opacity(phase < 0.7 ? 1 : 0)
                    }
                }
                .mask(content)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    private static func smoothstep(_ x: Double) -> Double {
        let c = max(0, min(1, x))
        return c * c * (3 - 2 * c)
    }
}

/// Tactile press → recoil → settle pulse applied to the composer capsule on submit.
struct SubmitRecoilEffect: ViewModifier {
    var trigger: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Values {
        var scale: CGFloat = 1
        var lift: CGFloat = 0
    }

    func body(content: Content) -> some View {
        let staticMotion = reduceMotion
        return content.keyframeAnimator(initialValue: Values(), trigger: trigger) { view, value in
            view
                .scaleEffect(staticMotion ? 1 : value.scale)
                .offset(y: staticMotion ? 0 : value.lift)
        } keyframes: { _ in
            KeyframeTrack(\.scale) {
                CubicKeyframe(0.955, duration: 0.08)
                SpringKeyframe(1.018, duration: 0.17, spring: .bouncy)
                SpringKeyframe(1.0, duration: 0.26, spring: .smooth)
            }
            KeyframeTrack(\.lift) {
                CubicKeyframe(1.5, duration: 0.08)
                SpringKeyframe(-2.0, duration: 0.17, spring: .bouncy)
                SpringKeyframe(0, duration: 0.26, spring: .smooth)
            }
        }
    }
}

extension View {
    func titleShimmer(active: Bool = true) -> some View {
        modifier(TitleShimmer(isActive: active))
    }

    func submitRecoil(trigger: Int) -> some View {
        modifier(SubmitRecoilEffect(trigger: trigger))
    }
}

// MARK: - Magnetic Composer Placement

/// Horizontal magnetic snap anchors for the floating composer panel.
public enum ComposerPlacementAnchor: String, CaseIterable, Sendable {
    case left
    case center
    case right

    /// Gap between the visible glass edge and the screen edge.
    public static let edgeMargin: CGFloat = 14
    /// How far release velocity projects the panel before choosing the nearest anchor (seconds).
    public static let momentumProjection: CGFloat = 0.2

    private static let defaultsKey = "skydive.composerPlacementAnchor"

    public static var stored: ComposerPlacementAnchor {
        get {
            UserDefaults.standard.string(forKey: defaultsKey).flatMap(ComposerPlacementAnchor.init(rawValue:)) ?? .center
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    /// Panel origin X for this anchor. `contentInset` is the transparent horizontal padding
    /// around the visible glass so edge anchors align the *glass*, not the window bounds.
    public func originX(panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> CGFloat {
        switch self {
        case .left:
            return visible.minX + Self.edgeMargin - contentInset
        case .center:
            return visible.midX - panelWidth / 2
        case .right:
            return visible.maxX - Self.edgeMargin + contentInset - panelWidth
        }
    }

    /// Nearest anchor to a panel whose centre sits at `midX`.
    static func nearest(toMidX midX: CGFloat, panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> ComposerPlacementAnchor {
        allCases.min { lhs, rhs in
            let l = abs(lhs.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset) + panelWidth / 2 - midX)
            let r = abs(rhs.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset) + panelWidth / 2 - midX)
            return l < r
        } ?? .center
    }

    /// Momentum-aware resolution: a quick flick carries the panel to the next anchor
    /// even when released short of the midpoint.
    static func resolve(releaseMidX: CGFloat, velocityX: CGFloat, panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> ComposerPlacementAnchor {
        let projected = releaseMidX + velocityX * momentumProjection
        return nearest(toMidX: projected, panelWidth: panelWidth, in: visible, contentInset: contentInset)
    }

    /// Origin X during an interactive drag: free between the edge anchors, rubber-banded beyond.
    static func rubberBandedOriginX(_ rawX: CGFloat, panelWidth: CGFloat, in visible: CGRect, contentInset: CGFloat) -> CGFloat {
        let minX = ComposerPlacementAnchor.left.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset)
        let maxX = ComposerPlacementAnchor.right.originX(panelWidth: panelWidth, in: visible, contentInset: contentInset)
        if rawX < minX { return minX - rubberBand(minX - rawX, limit: 56) }
        if rawX > maxX { return maxX + rubberBand(rawX - maxX, limit: 56) }
        return rawX
    }

    /// iOS-style asymptotic rubber band: tracks 1:1 at first, then resists towards `limit`.
    static func rubberBand(_ overshoot: CGFloat, limit: CGFloat) -> CGFloat {
        let sign: CGFloat = overshoot < 0 ? -1 : 1
        let x = abs(overshoot)
        return sign * limit * (1 - 1 / (x * 0.55 / limit + 1))
    }
}

// MARK: - Dynamic Liquid-Glass Dock Tile & Six-Petal Blossom Artwork

/// Lifecycle position of the Blossom relative to the macOS Dock tile.
public enum DockFlightState: String, Hashable, Sendable {
    case seated
    case away
    case landing
}

