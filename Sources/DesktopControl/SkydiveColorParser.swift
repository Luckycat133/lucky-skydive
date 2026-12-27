import AppKit
import CoreGraphics
import Foundation
import SkydiveSupport

public enum SkydiveColorParser {
    public static func parse(_ raw: String?, fallback: NSColor = NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 1)) -> NSColor {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallback
        }
        if raw.hasPrefix("#") {
            let hex = String(raw.dropFirst())
            var val: UInt64 = 0
            if Scanner(string: hex).scanHexInt64(&val) {
                if hex.count == 6 {
                    let r = CGFloat((val >> 16) & 0xFF) / 255.0
                    let g = CGFloat((val >> 8) & 0xFF) / 255.0
                    let b = CGFloat(val & 0xFF) / 255.0
                    return NSColor(red: r, green: g, blue: b, alpha: 1.0)
                } else if hex.count == 8 {
                    let r = CGFloat((val >> 24) & 0xFF) / 255.0
                    let g = CGFloat((val >> 16) & 0xFF) / 255.0
                    let b = CGFloat((val >> 8) & 0xFF) / 255.0
                    let a = CGFloat(val & 0xFF) / 255.0
                    return NSColor(red: r, green: g, blue: b, alpha: a)
                }
            }
        }
        switch raw.lowercased() {
        case "red": return .systemRed
        case "blue": return NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 1)
        case "green": return .systemGreen
        case "yellow": return .systemYellow
        case "orange": return .systemOrange
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "cyan", "teal": return .systemTeal
        case "white": return .white
        case "black": return .black
        case "gray", "grey": return .systemGray
        case "clear", "none": return .clear
        default: return fallback
        }
    }
}

/// Pure coordinate helper for mapping action points between a window-pinned capture image
/// and macOS global desktop points while respecting the pinned window's live screen bounds.
public struct WindowPinCoordinateMapper: Equatable, Sendable {
    public let windowID: CGWindowID
    public let windowTitle: String?
    public let windowBounds: CGRect
    public let pictureSize: CGSize

    public init(
        windowID: CGWindowID,
        windowTitle: String? = nil,
        windowBounds: CGRect,
        pictureSize: CGSize
    ) {
        self.windowID = windowID
        self.windowTitle = windowTitle
        self.windowBounds = windowBounds
        self.pictureSize = pictureSize
    }

    /// Maps a point in pinned-window picture coordinates into global macOS desktop coordinates,
    /// clamping to the pinned window bounds when `clampToWindow` is true.
    public func desktopPoint(fromPicturePoint point: CGPoint, clampToWindow: Bool = true) -> CGPoint {
        guard pictureSize.width > 0, pictureSize.height > 0 else {
            return windowBounds.origin
        }
        let rawX = windowBounds.minX + (point.x / pictureSize.width) * windowBounds.width
        let rawY = windowBounds.minY + (point.y / pictureSize.height) * windowBounds.height
        guard clampToWindow else {
            return CGPoint(x: rawX, y: rawY)
        }
        return CGPoint(
            x: min(max(rawX, windowBounds.minX), windowBounds.maxX),
            y: min(max(rawY, windowBounds.minY), windowBounds.maxY)
        )
    }

    /// Returns whether a global desktop point falls within the pinned window's live bounds.
    public func contains(desktopPoint point: CGPoint) -> Bool {
        windowBounds.contains(point)
    }
}
