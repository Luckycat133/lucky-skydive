import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders crisp, collision-avoided Set-of-Marks `[N]` badges onto an in-memory screenshot JPEG
/// for the vision model (never drawn onto the user's real desktop).
/// Pairs with `click_mouse(element_id: N)` so local and cloud VLMs can ground dense UI controls visually.
public enum SetOfMarksAnnotator {
    public struct Mark: Equatable, Sendable {
        public let id: Int
        public let rect: CGRect
        public let priority: Int

        public init(id: Int, rect: CGRect, priority: Int = 0) {
            self.id = id
            self.rect = rect
            self.priority = priority
        }
    }

    /// Annotates `jpegData` with up to `maxMarks` numbered `[id]` pill badges and optional blacked-out
    /// `secureMasks` (password / macOS Secure Input rectangles) before sending frames to any model.
    public static func annotate(
        jpegData: Data,
        marks: [Mark],
        secureMasks: [CGRect] = [],
        drawCoordinateGrid: Bool = false,
        gridAxisMaxX: Int? = nil,
        gridAxisMaxY: Int? = nil,
        jpegQuality: Double = 0.72,
        maxMarks: Int = 48
    ) -> Data {
        guard (!marks.isEmpty && maxMarks > 0) || !secureMasks.isEmpty || drawCoordinateGrid else { return jpegData }
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return jpegData
        }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return jpegData }

        // Prioritize labeled interactive buttons/inputs first, then compact clickable controls over giant containers
        let eligible = marks
            .filter { m in
                m.id > 0
                    && m.rect.width >= 10 && m.rect.height >= 10
                    && m.rect.width < CGFloat(width) * 0.78
                    && m.rect.height < CGFloat(height) * 0.65
                    && m.rect.maxX > 0 && m.rect.maxY > 0
                    && m.rect.minX < CGFloat(width) && m.rect.minY < CGFloat(height)
            }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority > rhs.priority
                }
                let areaL = lhs.rect.width * lhs.rect.height
                let areaR = rhs.rect.width * rhs.rect.height
                if abs(areaL - areaR) > 120 {
                    return areaL < areaR
                }
                return lhs.id < rhs.id
            }
        let validMasks = secureMasks.filter { $0.width >= 4 && $0.height >= 4 }
        guard !eligible.isEmpty || !validMasks.isEmpty || drawCoordinateGrid else { return jpegData }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return jpegData
        }

        // Draw original screenshot in standard top-left flipped coordinates so badge coords match picture pixels
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let fontSize: CGFloat = width >= 1200 ? 11.0 : 10.0
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let badgeBg = NSColor(calibratedRed: 0.92, green: 0.24, blue: 0.18, alpha: 0.90)
        let boxStroke = NSColor(calibratedRed: 0.95, green: 0.30, blue: 0.22, alpha: 0.55)

        // 1. Privacy first: black out any password / Secure Input fields before drawing grid or badges
        for mask in validMasks {
            let clamped = mask.insetBy(dx: -2, dy: -2).intersection(CGRect(x: 0, y: 0, width: width, height: height))
            if !clamped.isNull && clamped.width >= 4 && clamped.height >= 4 {
                NSColor.black.setFill()
                NSBezierPath(roundedRect: clamped, xRadius: 3, yRadius: 3).fill()
            }
        }

        // 2. Subtle 100-unit coordinate ruler grid (top X + left/right Y ticks) in either picture pixels
        // or normalized 0..1000 space (matching Gemini / Qwen-VL native grounding coordinates).
        if drawCoordinateGrid && width >= 400 && height >= 300 {
            let maxX = gridAxisMaxX ?? width
            let maxY = gridAxisMaxY ?? height
            let gridStroke = NSColor(calibratedRed: 0.92, green: 0.22, blue: 0.16, alpha: 0.16)
            gridStroke.setStroke()
            let gridPath = NSBezierPath()
            gridPath.lineWidth = 1.0
            for gx in stride(from: 100, to: maxX, by: 100) {
                let px = (CGFloat(gx) / CGFloat(maxX)) * CGFloat(width)
                gridPath.move(to: CGPoint(x: px.rounded() + 0.5, y: 0))
                gridPath.line(to: CGPoint(x: px.rounded() + 0.5, y: CGFloat(height)))
            }
            for gy in stride(from: 100, to: maxY, by: 100) {
                let py = (CGFloat(gy) / CGFloat(maxY)) * CGFloat(height)
                gridPath.move(to: CGPoint(x: 0, y: py.rounded() + 0.5))
                gridPath.line(to: CGPoint(x: CGFloat(width), y: py.rounded() + 0.5))
            }
            gridPath.stroke()

            let rulerFont = NSFont.monospacedSystemFont(ofSize: 9.0, weight: .bold)
            let rulerAttrs: [NSAttributedString.Key: Any] = [
                .font: rulerFont,
                .foregroundColor: NSColor.white
            ]
            let rulerBg = NSColor(calibratedRed: 0.78, green: 0.14, blue: 0.14, alpha: 0.78)
            let intersectionAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold),
                .foregroundColor: NSColor(calibratedRed: 0.78, green: 0.14, blue: 0.14, alpha: 0.58)
            ]
            func drawRulerTag(_ text: String, x: CGFloat, y: CGFloat) {
                let ns = text as NSString
                let sz = ns.size(withAttributes: rulerAttrs)
                let rw = ceil(sz.width) + 4
                let rh = ceil(sz.height) + 1
                let rx = min(max(1, x), CGFloat(width) - rw - 1)
                let ry = min(max(1, y), CGFloat(height) - rh - 1)
                let r = CGRect(x: rx, y: ry, width: rw, height: rh)
                rulerBg.setFill()
                NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
                ns.draw(at: CGPoint(x: r.minX + 2, y: r.minY + 0.5), withAttributes: rulerAttrs)
            }
            for gx in stride(from: 100, to: maxX, by: 100) {
                let px = (CGFloat(gx) / CGFloat(maxX)) * CGFloat(width)
                drawRulerTag("\(gx)", x: px - 10, y: 1)
            }
            for gy in stride(from: 100, to: maxY, by: 100) {
                let py = (CGFloat(gy) / CGFloat(maxY)) * CGFloat(height)
                drawRulerTag("\(gy)", x: 1, y: py - 6)
                drawRulerTag("\(gy)", x: CGFloat(width) - 24, y: py - 6)
            }
            for gx in stride(from: 200, to: maxX, by: 200) {
                let px = (CGFloat(gx) / CGFloat(maxX)) * CGFloat(width)
                for gy in stride(from: 200, to: maxY, by: 200) {
                    let py = (CGFloat(gy) / CGFloat(maxY)) * CGFloat(height)
                    ("\(gx),\(gy)" as NSString).draw(at: CGPoint(x: px + 2, y: py + 1), withAttributes: intersectionAttrs)
                }
            }
        }

        var placedBadges: [CGRect] = []
        var drawnCount = 0

        for mark in eligible {
            if drawnCount >= maxMarks { break }
            let label = "\(mark.id)" as NSString
            let textSize = label.size(withAttributes: textAttrs)
            let badgeW = ceil(textSize.width) + 6
            let badgeH = ceil(textSize.height) + 2

            // Clamp badge inside image bounds at the element's top-left corner
            let bx = min(max(1, mark.rect.minX), CGFloat(width) - badgeW - 1)
            let by = min(max(1, mark.rect.minY), CGFloat(height) - badgeH - 1)
            let badgeRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)

            // Collision avoidance so dense rows never turn into unreadable overlapping smears
            if placedBadges.contains(where: { $0.insetBy(dx: -2, dy: -2).intersects(badgeRect) }) {
                continue
            }
            placedBadges.append(badgeRect)
            drawnCount += 1

            // Subtle outline around target control
            let clampedBox = mark.rect.intersection(CGRect(x: 0.5, y: 0.5, width: CGFloat(width) - 1, height: CGFloat(height) - 1))
            if !clampedBox.isNull && clampedBox.width >= 10 && clampedBox.height >= 10 {
                let boxPath = NSBezierPath(roundedRect: clampedBox, xRadius: 3, yRadius: 3)
                boxPath.lineWidth = 1.0
                boxStroke.setStroke()
                boxPath.stroke()
            }

            // High-contrast numbered pill badge
            let pillPath = NSBezierPath(roundedRect: badgeRect, xRadius: 3, yRadius: 3)
            badgeBg.setFill()
            pillPath.fill()
            NSColor.white.withAlphaComponent(0.85).setStroke()
            pillPath.lineWidth = 0.75
            pillPath.stroke()

            let textPoint = CGPoint(
                x: badgeRect.minX + (badgeW - textSize.width) * 0.5,
                y: badgeRect.minY + (badgeH - textSize.height) * 0.5
            )
            label.draw(at: textPoint, withAttributes: textAttrs)
        }

        NSGraphicsContext.restoreGraphicsState()

        guard (drawnCount > 0 || !validMasks.isEmpty || drawCoordinateGrid), let outImage = ctx.makeImage() else {
            return jpegData
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return jpegData
        }
        let opts: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: max(0.35, min(0.92, jpegQuality))
        ]
        CGImageDestinationAddImage(dest, outImage, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return jpegData
        }
        return mutableData as Data
    }
}
