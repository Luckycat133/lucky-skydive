import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import SkydiveSupport

extension DesktopInput {
    // MARK: - Coordinate Mapping & Guard Rails

    /// Pure testable coordinate transform mapping a click inside an `inspect_region` zoomed crop
    /// directly back to exact Quartz desktop coordinates (supporting both pixel and `0..1000` modes).
    public static func mapZoomPointToDesktop(
        point: CGPoint,
        zoomImageSize: CGSize,
        zoomDesktopRect: CGRect,
        isNorm1000: Bool
    ) -> CGPoint {
        let nx: CGFloat
        let ny: CGFloat
        if isNorm1000 {
            nx = min(1.0, max(0.0, point.x / 1000.0))
            ny = min(1.0, max(0.0, point.y / 1000.0))
        } else {
            nx = zoomImageSize.width > 0 ? min(1.0, max(0.0, point.x / zoomImageSize.width)) : 0.5
            ny = zoomImageSize.height > 0 ? min(1.0, max(0.0, point.y / zoomImageSize.height)) : 0.5
        }
        return CGPoint(
            x: (zoomDesktopRect.minX + nx * zoomDesktopRect.width).rounded(),
            y: (zoomDesktopRect.minY + ny * zoomDesktopRect.height).rounded()
        )
    }

    public func desktopPoint(from picturePoint: CGPoint) -> CGPoint {
        lock.lock()
        let bounds = displayBounds
        let pic = pictureSize
        let keepBelowMenu = _settings.keepMouseBelowMenuBar
        let avoidDock = _settings.avoidDock
        lock.unlock()

        let nx = pic.width > 0 ? (picturePoint.x / pic.width) : 0.5
        let ny = pic.height > 0 ? (picturePoint.y / pic.height) : 0.5
        var x = bounds.minX + max(0, min(1, nx)) * bounds.width
        var y = bounds.minY + max(0, min(1, ny)) * bounds.height

        if keepBelowMenu {
            y = max(bounds.minY + 26, y)
        }
        if avoidDock {
            y = min(bounds.maxY - 10, y)
        }
        x = max(bounds.minX, min(bounds.maxX - 1, x))
        return CGPoint(x: x, y: y)
    }

    internal func getCurrentLocation() -> CGPoint {
        lock.lock()
        defer { lock.unlock() }
        return currentLocation
    }

    internal func checkCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelledFlag
    }

    // MARK: - Smooth Pointer Motion (Logarithmic calibration at 600pt)

    internal func movePointer(to target: CGPoint, explicitSpeed: Double?, draggingButton: MouseButtonKind? = nil) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("macOS is blocking keyboard and mouse events. Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }

        let start = CGEvent(source: nil)?.location ?? getCurrentLocation()
        let dx = target.x - start.x
        let dy = target.y - start.y
        let distance = hypot(dx, dy)

        if distance < 1.5 {
            postMouseMove(to: target, draggingButton: draggingButton)
            return
        }

        let durationSeconds: Double
        if let explicitSpeed, explicitSpeed.isFinite, explicitSpeed >= 1.0 {
            durationSeconds = min(2.5, distance / explicitSpeed)
        } else {
            let presetRate = settings.cursorSpeed.pointsPerSecond
            if !presetRate.isFinite {
                durationSeconds = 0
            } else {
                // Logarithmic timing calibrated to presetRate at 600 desktop points (matching Skydive)
                let baseAt600 = 600.0 / presetRate
                let logFactor = log2(1.0 + distance / 150.0) / log2(1.0 + 600.0 / 150.0)
                durationSeconds = max(0.035, min(1.2, baseAt600 * logFactor))
            }
        }

        if durationSeconds <= 0.015 {
            postMouseMove(to: target, draggingButton: draggingButton)
            return
        }

        let steps = max(4, min(60, Int((durationSeconds * 60.0).rounded())))
        let stepNs = UInt64((durationSeconds / Double(steps)) * 1_000_000_000.0)

        for i in 1...steps {
            if checkCancelled() { throw SkydiveError.cancelled }
            let t = Double(i) / Double(steps)
            // Smooth ease-in-out cubic curve
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            let pt = CGPoint(x: start.x + dx * eased, y: start.y + dy * eased)
            postMouseMove(to: pt, draggingButton: draggingButton)
            try await Task.sleep(nanoseconds: stepNs)
        }
    }

    /// Continuous smooth polyline drag for drawing (Preview Markup, Freeform, Canvas) and drag-and-drop.
    /// Always emits dense `mouseDragged` events (~120Hz / <=6pt spacing) even in `.fast` mode so canvas apps
    /// never drop strokes or draw jagged teleport jumps, with zero stop-start pause at intermediate vertices.
    internal func performSmoothDrag(
        points: [CGPoint],
        button: MouseButtonKind,
        explicitSpeed: Double?
    ) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("macOS is blocking keyboard and mouse events. Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        guard let first = points.first, let last = points.last else { return }

        try await movePointer(to: first, explicitSpeed: nil)
        postMouseButton(button: button, down: true, at: first, clickCount: 1)
        let dragHoldMs = settings.cursorSpeed == .fast ? 4 : 12
        try await Task.sleep(for: .milliseconds(dragHoldMs))

        let dragRate: Double = {
            if let explicitSpeed, explicitSpeed.isFinite, explicitSpeed >= 10.0 {
                return explicitSpeed
            }
            switch settings.cursorSpeed {
            case .fast: return 3600.0
            case .balanced: return 1450.0
            case .deliberate: return 650.0
            }
        }()

        for segIdx in 0..<(points.count - 1) {
            let p0 = points[segIdx]
            let p1 = points[segIdx + 1]
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let dist = hypot(dx, dy)
            if dist < 0.5 { continue }

            // Dense enough (~7pt per sample, capped per segment) for silky curves in drawing apps
            let samplesByDist = Int(ceil(dist / 7.0))
            let steps = max(2, min(40, samplesByDist))
            let segDuration = min(0.28, max(0.010, dist / dragRate))
            let stepNs = UInt64((segDuration / Double(steps)) * 1_000_000_000.0)

            for i in 1...steps {
                if checkCancelled() {
                    postMouseButton(button: button, down: false, at: p0, clickCount: 1)
                    throw SkydiveError.cancelled
                }
                let t = Double(i) / Double(steps)
                let pt = CGPoint(x: p0.x + dx * t, y: p0.y + dy * t)
                postMouseMove(to: pt, draggingButton: button)
                if stepNs >= 1_500_000 {
                    try await Task.sleep(nanoseconds: stepNs)
                }
            }
        }

        postMouseMove(to: last, draggingButton: button)
        try await Task.sleep(for: .milliseconds(dragHoldMs))
        postMouseButton(button: button, down: false, at: last, clickCount: 1)
    }

    internal func postMouseMove(to point: CGPoint, draggingButton: MouseButtonKind?) {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch draggingButton {
        case .left:
            type = .leftMouseDragged; cgButton = .left
        case .right:
            type = .rightMouseDragged; cgButton = .right
        case .middle:
            type = .otherMouseDragged; cgButton = .center
        case nil:
            type = .mouseMoved; cgButton = .left
        }

        lock.lock()
        currentLocation = point
        let flags = heldModifiers
        lock.unlock()

        onCursorMove?(point)
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }

    internal func performClick(at point: CGPoint, button: MouseButtonKind, count: ClickCountKind) async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveError.permissionDenied("Allow Skydive in System Settings → Privacy & Security → Accessibility.")
        }
        onCursorClick?(point, button)
        let totalClicks = Int(count.numericCount)
        for clickIndex in 1...totalClicks {
            if checkCancelled() { throw SkydiveError.cancelled }
            postMouseButton(button: button, down: true, at: point, clickCount: Int64(clickIndex))
            try await Task.sleep(for: .milliseconds(max(18, settings.pressMilliseconds)))
            postMouseButton(button: button, down: false, at: point, clickCount: Int64(clickIndex))
            if clickIndex < totalClicks {
                try await Task.sleep(for: .milliseconds(55))
            }
        }
    }

    internal func postMouseButton(button: MouseButtonKind, down: Bool, at point: CGPoint, clickCount: Int64) {
        let (type, cgButton): (CGEventType, CGMouseButton) = {
            switch (button, down) {
            case (.left, true): return (.leftMouseDown, .left)
            case (.left, false): return (.leftMouseUp, .left)
            case (.right, true): return (.rightMouseDown, .right)
            case (.right, false): return (.rightMouseUp, .right)
            case (.middle, true): return (.otherMouseDown, .center)
            case (.middle, false): return (.otherMouseUp, .center)
            }
        }()

        lock.lock()
        currentLocation = point
        if down { heldButtons.insert(button) } else { heldButtons.remove(button) }
        let flags = heldModifiers
        lock.unlock()

        if let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) {
            event.setIntegerValueField(.mouseEventClickState, value: clickCount)
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }

    internal func postScroll(deltaY: Int32, deltaX: Int32) {
        if let event = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) {
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
            onSyntheticEventMarker?(true)
            event.post(tap: .cghidEventTap)
            onSyntheticEventMarker?(false)
        }
    }
}
