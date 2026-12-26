import AppKit
import CoreGraphics
import Foundation

@MainActor
extension DesktopDrawingOverlay {
    /// One transparent overlay panel + canvas per physical display.
    final class DisplayBoard {
        let displayUUID: String
        let panel: NSPanel
        let canvas: DrawingCanvasView
        var displayBounds: CGRect

        init(displayUUID: String, panel: NSPanel, canvas: DrawingCanvasView, displayBounds: CGRect) {
            self.displayUUID = displayUUID
            self.panel = panel
            self.canvas = canvas
            self.displayBounds = displayBounds
        }
    }
}
