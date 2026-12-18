import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct LocalDisplayInfo: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let uuid: String
    public let name: String
    public let bounds: CGRect
    public let pixelSize: CGSize
    public let scaleFactor: CGFloat
    public let isMain: Bool

    public init(
        id: CGDirectDisplayID,
        uuid: String,
        name: String,
        bounds: CGRect,
        pixelSize: CGSize,
        scaleFactor: CGFloat,
        isMain: Bool
    ) {
        self.id = id
        self.uuid = uuid
        self.name = name
        self.bounds = bounds
        self.pixelSize = pixelSize
        self.scaleFactor = scaleFactor
        self.isMain = isMain
    }
}

public enum DisplaySelection {
    public static func currentDisplays() -> [LocalDisplayInfo] {
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return [] }

        var ids = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &ids, &displayCount)

        let mainID = CGMainDisplayID()
        let screens = NSScreen.screens

        return ids.prefix(Int(displayCount)).enumerated().map { idx, displayID in
            let bounds = CGDisplayBounds(displayID)
            let mode = CGDisplayCopyDisplayMode(displayID)
            let pixW = mode.map { CGFloat($0.pixelWidth) } ?? bounds.width
            let pixH = mode.map { CGFloat($0.pixelHeight) } ?? bounds.height
            let scale = bounds.width > 0 ? pixW / bounds.width : 1.0

            let uuidRef = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
            let uuidString: String
            if let uuidRef, let str = CFUUIDCreateString(nil, uuidRef) as String? {
                uuidString = str
            } else {
                uuidString = "display-\(displayID)"
            }

            let screenName = screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
            })?.localizedName ?? "Display \(idx + 1)"

            return LocalDisplayInfo(
                id: displayID,
                uuid: uuidString,
                name: screenName,
                bounds: bounds,
                pixelSize: CGSize(width: pixW, height: pixH),
                scaleFactor: scale,
                isMain: displayID == mainID
            )
        }
    }

    /// Returns the display currently containing the mouse pointer (in CoreGraphics top-left display space).
    public static func displayContainingPointer() -> LocalDisplayInfo? {
        let displays = currentDisplays()
        guard let event = CGEvent(source: nil) else {
            return displays.first(where: \.isMain) ?? displays.first
        }
        let loc = event.location
        if let matched = displays.first(where: { $0.bounds.contains(loc) }) {
            return matched
        }
        return displays.first(where: \.isMain) ?? displays.first
    }

    /// Resolves a preferred UUID or falls back to the pointer's display / main display.
    public static func resolveDisplay(preferredUUID: String?) -> LocalDisplayInfo? {
        let displays = currentDisplays()
        if let preferredUUID, !preferredUUID.isEmpty,
           let matched = displays.first(where: { $0.uuid == preferredUUID }) {
            return matched
        }
        return displayContainingPointer()
    }
}
