import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Lightweight Accessibility element descriptor used by `VisualTextSnapper` for 0 ms exact label grounding.
public struct AXLabeledRect: Equatable, Sendable {
    public let id: Int
    public let label: String
    public let rect: CGRect

    public init(id: Int, label: String, rect: CGRect) {
        self.id = id
        self.label = label
        self.rect = rect
    }
}

/// Result of snapping a coarse model click + target label to the exact pixel center of the UI control.
public struct TextSnapMatch: Equatable, Sendable {
    public enum Source: String, Sendable {
        case accessibility
        case localCropOCR
    }

    public let picturePoint: CGPoint
    public let matchedText: String
    public let source: Source
    public let score: Double
    public let latencyMs: Double

    public init(picturePoint: CGPoint, matchedText: String, source: Source, score: Double, latencyMs: Double) {
        self.picturePoint = picturePoint
        self.matchedText = matchedText
        self.source = source
        self.score = score
        self.latencyMs = latencyMs
    }
}

/// Zero-drift hybrid visual grounding snapper:
/// 1. 0 ms Accessibility label lookup (exact rect center across visible windows)
/// 2. ~150–250 ms local Apple Vision Crop-OCR around the model's coarse `(x, y)` coordinate
///    so even Electron/WebView/Canvas apps with missing AX trees hit small buttons with < 2 px error.
public enum VisualTextSnapper {
    /// Computes normalized similarity in `[0, 1]` between requested `target` label and a candidate
    /// AX/OCR string (tolerant of leading icon glyphs like `"C 新聊天"` or 1-char OCR typos on tiny text).
    public static func matchScore(target rawTarget: String, candidate rawCandidate: String) -> Double {
        let target = normalize(rawTarget)
        let candidate = normalize(rawCandidate)
        guard !target.isEmpty, !candidate.isEmpty else { return 0 }

        if candidate == target { return 1.0 }
        // Direct substring match — penalize huge paragraphs containing a 2-char word
        if candidate.contains(target) {
            let ratio = Double(target.count) / Double(max(candidate.count, 1))
            if candidate.count <= target.count + 4 {
                return 0.94
            }
            return 0.72 + 0.18 * min(1.0, ratio)
        }
        if target.contains(candidate) && candidate.count >= 2 && candidate.count * 2 >= target.count {
            return 0.78
        }

        // Character-level fuzzy overlap (handles 1-char OCR noise on small CJK/Latin UI labels,
        // e.g. "新聊天" vs "C 新鞍天" -> 2/3 overlap within compact length)
        let tChars = Array(target)
        let cChars = Array(candidate)
        guard tChars.count >= 2, cChars.count <= tChars.count + 5 else { return 0 }

        var remaining = cChars
        var hits = 0
        for ch in tChars {
            if let idx = remaining.firstIndex(of: ch) {
                hits += 1
                remaining.remove(at: idx)
            }
        }
        guard hits >= 2 else { return 0 }
        let recall = Double(hits) / Double(tChars.count)
        let precision = Double(hits) / Double(max(cChars.count, 1))
        // Favor high target recall while ensuring candidate isn't a long unrelated sentence
        let blended = recall * 0.78 + precision * 0.22
        return recall >= 0.65 ? blended : 0
    }

    private static func normalize(_ raw: String) -> String {
        let stripped = raw
            .lowercased()
            .unicodeScalars
            .filter { scalar in
                CharacterSet.alphanumerics.contains(scalar)
                    || (0x4E00...0x9FFF).contains(scalar.value)
                    || (0x3400...0x4DBF).contains(scalar.value)
                    || (0x3040...0x30FF).contains(scalar.value)
                    || (0xAC00...0xD7AF).contains(scalar.value)
            }
        return String(String.UnicodeScalarView(stripped))
    }

    private static let warmUpLock = NSLock()
    private static var didWarmUp = false

    /// Pre-warms Apple Vision's CoreML/ANE text recognition pipeline asynchronously on a tiny blank
    /// image at app startup so the very first real `click X Y "label"` snap runs in ~70–150 ms
    /// instead of paying a multi-second first-run model compile stall on the user's first click.
    public static func warmUpAsync() {
        let shouldRun = warmUpLock.withLock { () -> Bool in
            guard !didWarmUp else { return false }
            didWarmUp = true
            return true
        }
        guard shouldRun else { return }
        Task.detached(priority: .utility) {
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: 64,
                height: 32,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            guard let img = ctx.makeImage() else { return }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = ["zh-Hans", "en-US"]
            req.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: img, options: [:])
            try? handler.perform([req])
        }
    }

    /// Runs `snap(...)` off the calling actor so Vision OCR never blocks `@MainActor`.
    public static func snapAsync(
        targetText: String,
        nearPicturePoint: CGPoint?,
        inJPEGData jpegData: Data,
        axElements: [AXLabeledRect] = []
    ) async -> TextSnapMatch? {
        await Task.detached(priority: .userInitiated) {
            snap(
                targetText: targetText,
                nearPicturePoint: nearPicturePoint,
                inJPEGData: jpegData,
                axElements: axElements
            )
        }.value
    }

    /// Snaps `targetText` (optionally near `nearPicturePoint`) to an exact picture-pixel coordinate
    /// using 0 ms AX lookup first, followed by fast local-crop Apple Vision OCR if needed.
    public static func snap(
        targetText: String,
        nearPicturePoint: CGPoint?,
        inJPEGData jpegData: Data,
        axElements: [AXLabeledRect] = []
    ) -> TextSnapMatch? {
        let trimmed = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()

        // Stage 1: 0 ms Accessibility exact/fuzzy match
        if !axElements.isEmpty {
            var bestAX: (el: AXLabeledRect, score: Double, dist: Double)?
            for el in axElements {
                guard !el.label.isEmpty, el.rect.width >= 6, el.rect.height >= 6 else { continue }
                let s = matchScore(target: trimmed, candidate: el.label)
                guard s >= 0.72 else { continue }
                let center = CGPoint(x: el.rect.midX, y: el.rect.midY)
                let dist: Double = nearPicturePoint.map { Double(hypot($0.x - center.x, $0.y - center.y)) } ?? 0
                if nearPicturePoint != nil, dist > 420 { continue }
                if let current = bestAX {
                    let scoreDiff = s - current.score
                    if scoreDiff > 0.08 || (abs(scoreDiff) <= 0.08 && dist < current.dist) {
                        bestAX = (el, s, dist)
                    }
                } else {
                    bestAX = (el, s, dist)
                }
            }
            if let hit = bestAX {
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                return TextSnapMatch(
                    picturePoint: CGPoint(x: hit.el.rect.midX.rounded(), y: hit.el.rect.midY.rounded()),
                    matchedText: hit.el.label,
                    source: .accessibility,
                    score: hit.score,
                    latencyMs: ms
                )
            }
        }

        // Stage 2: Fast local-crop Apple Vision OCR (~120–240 ms on a compact patch around `nearPicturePoint`)
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let fullImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let imgW = CGFloat(fullImage.width)
        let imgH = CGFloat(fullImage.height)
        guard imgW >= 64, imgH >= 64 else { return nil }

        let cropRect: CGRect
        if let near = nearPicturePoint {
            let halfW: CGFloat = 120
            let halfH: CGFloat = 90
            let x0 = max(0, min(imgW - 40, floor(near.x - halfW)))
            let y0 = max(0, min(imgH - 40, floor(near.y - halfH)))
            let x1 = min(imgW, ceil(near.x + halfW))
            let y1 = min(imgH, ceil(near.y + halfH))
            cropRect = CGRect(x: x0, y: y0, width: max(40, x1 - x0), height: max(40, y1 - y0))
        } else {
            // Pure label click without coordinates: only scan compact frames to stay fast
            guard imgW * imgH <= 1600 * 1000 else { return nil }
            cropRect = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        }

        guard let cropped = fullImage.cropping(to: cropRect) else { return nil }
        let ocrImage = upscaleIfSmall(cropped, maxScale: 2) ?? cropped

        let request = VNRecognizeTextRequest()
        // Use `.accurate` for small local crops (~150–230 ms); use `.fast` when scanning full frames
        // so dense CJK text screens never stall for tens of seconds.
        request.recognitionLevel = nearPicturePoint != nil ? .accurate : .fast
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: ocrImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        var bestOCR: (pt: CGPoint, text: String, score: Double, dist: Double)?
        for obs in (request.results ?? []) {
            for candidate in obs.topCandidates(2) {
                let s = matchScore(target: trimmed, candidate: candidate.string)
                guard s >= 0.60 else { continue }
                // If Vision grouped adjacent toolbar/menu labels onto one line, snap tightly to
                // the matched substring's bounding box rather than the entire line center.
                var bb = obs.boundingBox
                if let subRange = candidate.string.range(
                    of: trimmed,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ), let subBox = try? candidate.boundingBox(for: subRange)?.boundingBox {
                    bb = subBox
                }
                // Vision boundingBox uses bottom-left origin; project back to top-left picture pixels
                let cx = cropRect.minX + (bb.minX + bb.width * 0.5) * cropRect.width
                let cy = cropRect.minY + (1.0 - (bb.minY + bb.height * 0.5)) * cropRect.height
                let pt = CGPoint(x: cx.rounded(), y: cy.rounded())
                let dist: Double = nearPicturePoint.map { Double(hypot($0.x - pt.x, $0.y - pt.y)) } ?? 0
                if let current = bestOCR {
                    let scoreDiff = s - current.score
                    if scoreDiff > 0.08 || (abs(scoreDiff) <= 0.08 && dist < current.dist) {
                        bestOCR = (pt, candidate.string, s, dist)
                    }
                } else {
                    bestOCR = (pt, candidate.string, s, dist)
                }
            }
        }

        guard let hit = bestOCR else { return nil }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        return TextSnapMatch(
            picturePoint: hit.pt,
            matchedText: hit.text,
            source: .localCropOCR,
            score: hit.score,
            latencyMs: ms
        )
    }

    private static func upscaleIfSmall(_ image: CGImage, maxScale: Int) -> CGImage? {
        guard maxScale > 1, image.width <= 420, image.height <= 420 else { return nil }
        let newW = image.width * maxScale
        let newH = image.height * maxScale
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage()
    }
}
