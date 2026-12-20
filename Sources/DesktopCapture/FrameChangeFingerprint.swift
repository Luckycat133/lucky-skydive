import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// Lightweight downsampled luma fingerprint (32×18 = 576 bins) for fast visual frame-change detection.
/// Filters out tiny blinking-caret noise while catching real UI transitions.
public struct FrameChangeFingerprint: Equatable, Sendable, Codable {
    public static let gridWidth: Int = 32
    public static let gridHeight: Int = 18
    public static let defaultNoiseThreshold: Double = 0.004

    public let values: [Double]

    public init(values: [Double]) {
        self.values = values
    }

    /// Computes a 32×18 luma fingerprint from a `CGImage`.
    public init?(cgImage: CGImage) {
        let w = Self.gridWidth
        let h = Self.gridHeight
        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.values = pixels.map { Double($0) / 255.0 }
    }

    /// Computes a 32×18 luma fingerprint from encoded image data (e.g. JPEG/PNG).
    public init?(imageData: Data) {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        self.init(cgImage: img)
    }

    /// Mean absolute luma difference in `[0, 1]` between two fingerprints.
    public func meanAbsDiff(to other: FrameChangeFingerprint) -> Double {
        let count = min(values.count, other.values.count)
        guard count > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<count {
            sum += abs(values[i] - other.values[i])
        }
        return sum / Double(count)
    }

    /// Returns `true` when `meanAbsDiff(to: other)` exceeds `threshold`.
    public func hasMeaningfulChange(comparedTo other: FrameChangeFingerprint, threshold: Double = defaultNoiseThreshold) -> Bool {
        meanAbsDiff(to: other) > threshold
    }
}
