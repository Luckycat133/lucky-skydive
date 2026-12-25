import CoreGraphics
import Foundation

public struct DisplayThumbnailSlot: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let displayUUID: String
    public let displayName: String
    public let bounds: CGRect
    /// Rect in composite picture coordinates (origin top-left).
    public let thumbnailRect: CGRect
    public let isActivePrimary: Bool
    public let hasMousePointer: Bool

    public init(
        displayID: CGDirectDisplayID,
        displayUUID: String,
        displayName: String,
        bounds: CGRect,
        thumbnailRect: CGRect,
        isActivePrimary: Bool,
        hasMousePointer: Bool
    ) {
        self.displayID = displayID
        self.displayUUID = displayUUID
        self.displayName = displayName
        self.bounds = bounds
        self.thumbnailRect = thumbnailRect
        self.isActivePrimary = isActivePrimary
        self.hasMousePointer = hasMousePointer
    }
}

/// Geometry & thumbnail strip metadata for Skydive's `MultiDisplayComposition`.
public struct DisplayStripLayout: Equatable, Sendable {
    public let primaryViewportSize: CGSize
    public let compositeSize: CGSize
    public let stripHeight: CGFloat
    public let slots: [DisplayThumbnailSlot]

    public init(
        primaryViewportSize: CGSize,
        compositeSize: CGSize,
        stripHeight: CGFloat,
        slots: [DisplayThumbnailSlot]
    ) {
        self.primaryViewportSize = primaryViewportSize
        self.compositeSize = compositeSize
        self.stripHeight = stripHeight
        self.slots = slots
    }

    /// Returns the display slot if the picture coordinate falls inside one of the bottom thumbnails.
    public func hitTestThumbnail(atPicturePoint point: CGPoint) -> DisplayThumbnailSlot? {
        slots.first { $0.thumbnailRect.contains(point) }
    }

    public func promptDescription() -> String {
        guard slots.count > 1 else { return "" }
        let lines = slots.enumerated().map { idx, slot -> String in
            let r = slot.thumbnailRect
            let flags = [
                slot.isActivePrimary ? "ACTIVE_VIEW" : nil,
                slot.hasMousePointer ? "MOUSE_DISPLAY (red outline)" : nil
            ].compactMap { $0 }.joined(separator: ", ")
            let suffix = flags.isEmpty ? "" : " [\(flags)]"
            return "- Display #\(idx + 1) \"\(slot.displayName)\" (uuid: \(slot.displayUUID)): bounds=(\(Int(slot.bounds.minX)),\(Int(slot.bounds.minY)),\(Int(slot.bounds.width))×\(Int(slot.bounds.height))), thumbnail_rect=(\(Int(r.minX)),\(Int(r.minY)),\(Int(r.maxX)),\(Int(r.maxY)))\(suffix)"
        }
        return """
        ## Multi-Display Strip Composition
        - The main viewport occupies y: 0..\(Int(primaryViewportSize.height)).
        - A thumbnail strip of all \(slots.count) connected displays is appended at the bottom (y: \(Int(primaryViewportSize.height))..\(Int(compositeSize.height))).
        - A red outline marks the display containing the mouse cursor. Call `switch_display` (or click a thumbnail) to switch focus to another display.
        \(lines.joined(separator: "\n"))
        """
    }
}

/// Composites a primary display image with a bottom thumbnail strip of all attached displays
/// (red outline around the active mouse display), mirroring Skydive's `MultiDisplayComposition`.
public enum MultiDisplayComposer {
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let backdropFillColor = CGColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)
    private static let separatorFillColor = CGColor(red: 1, green: 1, blue: 1, alpha: 0.18)
    private static let placeholderFillColor = CGColor(red: 0.16, green: 0.20, blue: 0.28, alpha: 1.0)
    private static let pointerOutlineColor = CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)
    private static let primaryOutlineColor = CGColor(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.95)
    private static let defaultOutlineColor = CGColor(red: 1, green: 1, blue: 1, alpha: 0.35)
    public static func computeLayout(
        primarySize: CGSize,
        displays: [LocalDisplayInfo],
        primaryDisplayID: CGDirectDisplayID,
        pointerDisplayID: CGDirectDisplayID
    ) -> DisplayStripLayout {
        guard displays.count > 1, primarySize.width > 0, primarySize.height > 0 else {
            return DisplayStripLayout(
                primaryViewportSize: primarySize,
                compositeSize: primarySize,
                stripHeight: 0,
                slots: []
            )
        }

        let padding: CGFloat = 12
        let gap: CGFloat = 12
        let stripHeight = max(110, min(176, (primarySize.height * 0.16).rounded()))
        let thumbMaxH = stripHeight - padding * 2
        let availableW = primarySize.width - padding * 2 - gap * CGFloat(displays.count - 1)
        let perSlotMaxW = max(80, availableW / CGFloat(displays.count))

        var thumbSizes: [CGSize] = []
        for d in displays {
            let aspect = d.bounds.height > 0 ? d.bounds.width / d.bounds.height : 16.0 / 9.0
            var w = thumbMaxH * aspect
            var h = thumbMaxH
            if w > perSlotMaxW {
                w = perSlotMaxW
                h = w / max(0.3, aspect)
            }
            thumbSizes.append(CGSize(width: w.rounded(), height: h.rounded()))
        }

        let totalRowW = thumbSizes.reduce(0) { $0 + $1.width } + gap * CGFloat(displays.count - 1)
        var cursorX = max(padding, ((primarySize.width - totalRowW) * 0.5).rounded())
        var slots: [DisplayThumbnailSlot] = []

        for (idx, d) in displays.enumerated() {
            let sz = thumbSizes[idx]
            let y = primarySize.height + padding + ((thumbMaxH - sz.height) * 0.5).rounded()
            let rect = CGRect(x: cursorX, y: y, width: sz.width, height: sz.height)
            slots.append(DisplayThumbnailSlot(
                displayID: d.id,
                displayUUID: d.uuid,
                displayName: d.name,
                bounds: d.bounds,
                thumbnailRect: rect,
                isActivePrimary: d.id == primaryDisplayID,
                hasMousePointer: d.id == pointerDisplayID
            ))
            cursorX += sz.width + gap
        }

        let compositeSize = CGSize(width: primarySize.width, height: primarySize.height + stripHeight)
        return DisplayStripLayout(
            primaryViewportSize: primarySize,
            compositeSize: compositeSize,
            stripHeight: stripHeight,
            slots: slots
        )
    }

    public static func compose(
        primaryImage: CGImage,
        primaryDisplay: LocalDisplayInfo,
        allDisplays: [LocalDisplayInfo],
        imagesByDisplayID: [CGDirectDisplayID: CGImage],
        pointerDisplayID: CGDirectDisplayID
    ) -> (image: CGImage, layout: DisplayStripLayout)? {
        let primarySize = CGSize(width: primaryImage.width, height: primaryImage.height)
        let layout = computeLayout(
            primarySize: primarySize,
            displays: allDisplays,
            primaryDisplayID: primaryDisplay.id,
            pointerDisplayID: pointerDisplayID
        )
        guard !layout.slots.isEmpty else { return nil }

        let w = Int(layout.compositeSize.width)
        let h = Int(layout.compositeSize.height)
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: rgbColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Fill dark backdrop for the bottom thumbnail strip
        ctx.setFillColor(backdropFillColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // CGContext origin is bottom-left; draw primary display at top
        let primaryDrawRect = CGRect(x: 0, y: layout.stripHeight, width: primarySize.width, height: primarySize.height)
        ctx.draw(primaryImage, in: primaryDrawRect)

        // Subtle separator line
        ctx.setFillColor(separatorFillColor)
        ctx.fill(CGRect(x: 0, y: layout.stripHeight - 1, width: primarySize.width, height: 1))

        for slot in layout.slots {
            // Flip top-left slot rect to CGContext bottom-left Y
            let flippedY = layout.compositeSize.height - slot.thumbnailRect.maxY
            let drawRect = CGRect(
                x: slot.thumbnailRect.minX,
                y: flippedY,
                width: slot.thumbnailRect.width,
                height: slot.thumbnailRect.height
            )

            if let thumbImg = imagesByDisplayID[slot.displayID] {
                ctx.saveGState()
                let clipPath = CGPath(roundedRect: drawRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.addPath(clipPath)
                ctx.clip()
                ctx.draw(thumbImg, in: drawRect)
                ctx.restoreGState()
            } else {
                ctx.setFillColor(placeholderFillColor)
                ctx.fill(drawRect)
            }

            // Red outline for active mouse display; subtle cobalt/white border otherwise
            let borderPath = CGPath(roundedRect: drawRect.insetBy(dx: -1.5, dy: -1.5), cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.addPath(borderPath)
            if slot.hasMousePointer {
                ctx.setStrokeColor(pointerOutlineColor)
                ctx.setLineWidth(3.0)
            } else if slot.isActivePrimary {
                ctx.setStrokeColor(primaryOutlineColor)
                ctx.setLineWidth(2.2)
            } else {
                ctx.setStrokeColor(defaultOutlineColor)
                ctx.setLineWidth(1.2)
            }
            ctx.strokePath()
        }

        guard let composed = ctx.makeImage() else { return nil }
        return (composed, layout)
    }
}
