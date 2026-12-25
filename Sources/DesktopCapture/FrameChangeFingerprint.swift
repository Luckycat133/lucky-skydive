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

/// 16×16 grayscale luma fingerprint over a `160×160` picture-pixel crop centered around `center`.
public struct LocalROIFingerprint: Equatable, Sendable {
    public static let gridSize: Int = 16
    public static let roiSize: Int = 160
    public static let meanDeltaThreshold: Double = 3.5
    public static let changedCellThreshold: Int = 6
    public static let cellDeltaThreshold: Double = 12.0

    public let lumaGrid: [Double]

    public init(lumaGrid: [Double]) {
        self.lumaGrid = lumaGrid
    }

    public init?(cgImage: CGImage, center: CGPoint) {
        let imgW = cgImage.width
        let imgH = cgImage.height
        guard imgW > 0, imgH > 0 else { return nil }

        let half = Double(Self.roiSize) / 2.0
        let cropW = min(Double(Self.roiSize), Double(imgW))
        let cropH = min(Double(Self.roiSize), Double(imgH))

        let clampedCenterX = min(max(center.x, 0), Double(imgW))
        let clampedCenterY = min(max(center.y, 0), Double(imgH))

        var originX = clampedCenterX - half
        var originY = clampedCenterY - half
        originX = min(max(originX, 0), max(0, Double(imgW) - cropW))
        originY = min(max(originY, 0), max(0, Double(imgH) - cropH))

        let cropRect = CGRect(x: originX, y: originY, width: cropW, height: cropH)
        guard let cropped = cgImage.cropping(to: cropRect) else { return nil }

        let w = Self.gridSize
        let h = Self.gridSize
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
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.lumaGrid = pixels.map { Double($0) }
    }

    public init?(imageData: Data, center: CGPoint) {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        self.init(cgImage: img, center: center)
    }

    public func hasMeaningfulChange(comparedTo other: LocalROIFingerprint) -> Bool {
        let count = min(lumaGrid.count, other.lumaGrid.count)
        guard count > 0 else { return false }

        var sumDiff = 0.0
        var changedCells = 0
        for i in 0..<count {
            let diff = abs(lumaGrid[i] - other.lumaGrid[i])
            sumDiff += diff
            if diff >= Self.cellDeltaThreshold {
                changedCells += 1
            }
        }
        let meanDiff = sumDiff / Double(count)
        return meanDiff >= Self.meanDeltaThreshold || changedCells >= Self.changedCellThreshold
    }
}
