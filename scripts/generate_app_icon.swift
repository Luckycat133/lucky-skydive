#!/usr/bin/env swift
// Procedurally renders the Skydive macOS app icon (clean-room CoreGraphics artwork):
// a deep-indigo twilight squircle holding the 6-petal icy-cyan cloud Blossom with
// a frosted white-ice rim and centered soft-cornered dark-navy diving dart matching
// BlossomSurface.metal and the Skydive.app visual identity.
//
// Usage: swift scripts/generate_app_icon.swift <out.icns>

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Arguments

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: swift \(arguments.first ?? "generate_app_icon.swift") <out.icns>\n".utf8))
    exit(64)
}
let outputURL = URL(fileURLWithPath: arguments[1]).standardizedFileURL

// MARK: - Palette

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

let petalCount = 6

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)!
}

// MARK: - Geometry Helpers

/// Apple-style continuous-curvature squircle (superellipse, n = 5) inside `rect`.
func squirclePath(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let cx = rect.midX, cy = rect.midY
    let a = rect.width / 2, b = rect.height / 2
    let n: CGFloat = 5
    let steps = 360
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * copysign(pow(abs(c), 2 / n), c)
        let y = cy + b * copysign(pow(abs(s), 2 / n), s)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func smin(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat {
    let h = max(0, min(1, 0.5 + 0.5 * (b - a) / max(k, 1e-4)))
    return b * (1 - h) + a * h - k * h * (1 - h)
}

/// Exact 6-petal smooth-union SDF matching `BlossomSurface.metal`.
func sdBlossom(x: CGFloat, y: CGFloat, radius R: CGFloat) -> CGFloat {
    var d = hypot(x, y) - R * 0.54
    let ringR = R * 0.535
    let lobeR = R * 0.365
    let smoothK = R * 0.240
    for i in 0..<petalCount {
        let theta = CGFloat(i) / CGFloat(petalCount) * 2 * .pi + .pi / 2
        let cx = cos(theta) * ringR
        let cy = sin(theta) * ringR
        d = smin(d, hypot(x - cx, y - cy) - lobeR, smoothK)
    }
    return d
}

/// Builds a smooth Catmull-Rom closed CGPath tracing the zero isocontour of `sdBlossom`.
func blossomCloudPath(center: CGPoint, radius R: CGFloat) -> CGPath {
    let sampleCount = 144
    var pts: [CGPoint] = []
    pts.reserveCapacity(sampleCount)

    for i in 0..<sampleCount {
        let angle = CGFloat(i) / CGFloat(sampleCount) * 2 * .pi
        let dx = cos(angle), dy = sin(angle)
        var lo: CGFloat = R * 0.5
        var hi: CGFloat = R * 1.15
        for _ in 0..<20 {
            let mid = (lo + hi) * 0.5
            if sdBlossom(x: dx * mid, y: dy * mid, radius: R) < 0 {
                lo = mid
            } else {
                hi = mid
            }
        }
        let r = (lo + hi) * 0.5
        pts.append(CGPoint(x: center.x + dx * r, y: center.y + dy * r))
    }

    let path = CGMutablePath()
    guard pts.count >= 4 else { return path }
    path.move(to: pts[0])
    for i in 0..<sampleCount {
        let p0 = pts[(i - 1 + sampleCount) % sampleCount]
        let p1 = pts[i]
        let p2 = pts[(i + 1) % sampleCount]
        let p3 = pts[(i + 2) % sampleCount]
        let cp1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
        let cp2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        path.addCurve(to: p2, control1: cp1, control2: cp2)
    }
    path.closeSubpath()
    return path
}

/// Centered soft-cornered dark-navy diving dart tilted ~22 deg clockwise pointing right-down
/// (CGContext is y-up, so metal y is negated).
func centerDartPath(center: CGPoint, radius R: CGFloat) -> CGPath {
    let tip = CGPoint(x: center.x + 0.255 * R, y: center.y - 0.102 * R)
    let topLeft = CGPoint(x: center.x - 0.038 * R, y: center.y + 0.265 * R)
    let bottomLeft = CGPoint(x: center.x - 0.215 * R, y: center.y - 0.162 * R)
    let cornerRadius = 0.072 * R

    let midBottom = CGPoint(x: (tip.x + bottomLeft.x) * 0.5, y: (tip.y + bottomLeft.y) * 0.5)
    let path = CGMutablePath()
    path.move(to: midBottom)
    path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: cornerRadius)
    path.addArc(tangent1End: topLeft, tangent2End: tip, radius: cornerRadius)
    path.addArc(tangent1End: tip, tangent2End: bottomLeft, radius: cornerRadius)
    path.closeSubpath()
    return path
}

// MARK: - Artwork

func drawIcon(in ctx: CGContext, side: CGFloat) {
    // macOS Big Sur+ grid: 824/1024 body centred, with room for the drop shadow.
    let inset = side * (100.0 / 1024.0)
    let body = CGRect(x: inset, y: inset + side * 0.008, width: side - inset * 2, height: side - inset * 2)
    let bodySize = body.width
    let center = CGPoint(x: body.midX, y: body.midY)
    let squircle = squirclePath(in: body)
    let tiny = side <= 32

    // 1. Grounding drop shadow + twilight backdrop squircle.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.014), blur: side * 0.032, color: rgba(0, 0, 0, 0.40))
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(0.06, 0.09, 0.24))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep indigo-to-horizon twilight sky gradient matching welcome_2.png atmosphere.
    ctx.drawLinearGradient(
        gradient([rgba(0.04, 0.07, 0.22), rgba(0.14, 0.22, 0.50), rgba(0.32, 0.42, 0.72)], [0, 0.58, 1]),
        start: CGPoint(x: center.x, y: body.maxY),
        end: CGPoint(x: center.x, y: body.minY),
        options: []
    )

    // Subtle warm sunset blush near the bottom horizon.
    ctx.drawRadialGradient(
        gradient([rgba(0.95, 0.72, 0.60, 0.28), rgba(0.95, 0.72, 0.60, 0)], [0, 1]),
        startCenter: CGPoint(x: center.x + bodySize * 0.12, y: body.minY - bodySize * 0.14),
        startRadius: 0,
        endCenter: CGPoint(x: center.x + bodySize * 0.12, y: body.minY - bodySize * 0.14),
        endRadius: bodySize * 0.64,
        options: []
    )

    // Airy icy-cyan ambient bloom behind the 6-petal Blossom.
    ctx.drawRadialGradient(
        gradient([rgba(0.26, 0.76, 1.0, 0.48), rgba(0.26, 0.76, 1.0, 0)], [0, 1]),
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: bodySize * 0.46,
        options: []
    )

    // 2. Six-petal billowing icy-cyan cloud Blossom.
    let blossomR = bodySize * 0.375
    let cloudPath = blossomCloudPath(center: center, radius: blossomR)

    // Soft contact shadow behind the cloud.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.010), blur: side * 0.030, color: rgba(0.02, 0.12, 0.34, 0.46))
    ctx.addPath(cloudPath)
    ctx.setFillColor(rgba(0.24, 0.74, 0.99, 0.95))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside the 6-petal cloud for luminous cyan interior + frosted white-ice rim.
    ctx.saveGState()
    ctx.addPath(cloudPath)
    ctx.clip()

    // Base vibrant sky-cyan / turquoise interior.
    ctx.drawLinearGradient(
        gradient([rgba(0.46, 0.90, 1.00), rgba(0.24, 0.74, 0.99), rgba(0.11, 0.48, 0.95)], [0, 0.52, 1]),
        start: CGPoint(x: center.x - blossomR * 0.4, y: center.y + blossomR * 0.8),
        end: CGPoint(x: center.x + blossomR * 0.5, y: center.y - blossomR * 0.8),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Upper-left luminous turquoise pool.
    let upperPool = CGPoint(x: center.x - blossomR * 0.22, y: center.y + blossomR * 0.28)
    ctx.drawRadialGradient(
        gradient([rgba(0.58, 0.94, 1.00, 0.76), rgba(0.58, 0.94, 1.00, 0)], [0, 1]),
        startCenter: upperPool,
        startRadius: 0,
        endCenter: upperPool,
        endRadius: blossomR * 0.68,
        options: []
    )

    // Lower-right vibrant electric azure pool (never dark/black).
    let lowerPool = CGPoint(x: center.x + blossomR * 0.20, y: center.y - blossomR * 0.28)
    ctx.drawRadialGradient(
        gradient([rgba(0.08, 0.38, 0.92, 0.62), rgba(0.08, 0.38, 0.92, 0)], [0, 1]),
        startCenter: lowerPool,
        startRadius: 0,
        endCenter: lowerPool,
        endRadius: blossomR * 0.65,
        options: []
    )

    // Translucent frosted white-ice outer rim glow (feathered inward strokes inside clip).
    let rimPasses: [(widthFrac: CGFloat, alpha: CGFloat)] = tiny
        ? [(0.18, 0.38), (0.08, 0.55)]
        : [(0.26, 0.20), (0.17, 0.28), (0.10, 0.38), (0.045, 0.58)]
    for pass in rimPasses {
        ctx.saveGState()
        ctx.addPath(cloudPath)
        ctx.setStrokeColor(rgba(0.92, 0.98, 1.00, pass.alpha))
        ctx.setLineWidth(blossomR * pass.widthFrac)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    if !tiny {
        // Soft top-left glassy caustic highlight.
        let sheenCenter = CGPoint(x: center.x - blossomR * 0.28, y: center.y + blossomR * 0.42)
        ctx.drawRadialGradient(
            gradient([rgba(1, 1, 1, 0.34), rgba(1, 1, 1, 0)], [0, 1]),
            startCenter: sheenCenter,
            startRadius: 0,
            endCenter: sheenCenter,
            endRadius: blossomR * 0.58,
            options: []
        )
    }

    // 3. Centered soft-cornered dark-navy diving dart recessed inside the cyan cloud.
    let dart = centerDartPath(center: center, radius: blossomR)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.004), blur: side * 0.012, color: rgba(0.08, 0.32, 0.64, 0.42))
    ctx.addPath(dart)
    ctx.setFillColor(rgba(0.05, 0.14, 0.30, 0.94))
    ctx.fillPath()
    ctx.restoreGState()

    if !tiny {
        ctx.saveGState()
        ctx.addPath(dart)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([rgba(0.09, 0.24, 0.46, 0.55), rgba(0.04, 0.12, 0.28, 0.92)], [0, 1]),
            start: CGPoint(x: center.x - blossomR * 0.20, y: center.y + blossomR * 0.22),
            end: CGPoint(x: center.x + blossomR * 0.22, y: center.y - blossomR * 0.16),
            options: []
        )
        ctx.restoreGState()
    }

    ctx.restoreGState() // end cloud clip

    // 4. Squircle top glass sheen + hairline rim.
    ctx.drawLinearGradient(
        gradient([rgba(1, 1, 1, 0.16), rgba(1, 1, 1, 0)], [0, 1]),
        start: CGPoint(x: center.x, y: body.maxY),
        end: CGPoint(x: center.x, y: body.midY + bodySize * 0.14),
        options: []
    )
    ctx.restoreGState()

    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.24))
    ctx.setLineWidth(max(0.5, side * 0.0035))
    ctx.strokePath()
}

func renderPNG(pixels: Int, to url: URL) throws {
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw NSError(domain: "generate_app_icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot create \(pixels)px context"])
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    drawIcon(in: ctx, side: CGFloat(pixels))

    guard
        let image = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw NSError(domain: "generate_app_icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot encode \(url.lastPathComponent)"])
    }
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "generate_app_icon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Cannot write \(url.path)"])
    }
}

// MARK: - Iconset -> icns

let fm = FileManager.default
let workDir = fm.temporaryDirectory.appendingPathComponent("SkydiveIcon-\(UUID().uuidString)", isDirectory: true)
let iconset = workDir.appendingPathComponent("SkydiveAppIcon.iconset", isDirectory: true)

do {
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: workDir) }

    let slices: [(name: String, pixels: Int)] = [16, 32, 128, 256, 512].flatMap { pt in
        [("icon_\(pt)x\(pt).png", pt), ("icon_\(pt)x\(pt)@2x.png", pt * 2)]
    }
    for slice in slices {
        try renderPNG(pixels: slice.pixels, to: iconset.appendingPathComponent(slice.name))
    }

    try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", outputURL.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        throw NSError(domain: "generate_app_icon", code: 4, userInfo: [NSLocalizedDescriptionKey: "iconutil failed with status \(iconutil.terminationStatus)"])
    }
    print("Wrote \(outputURL.path) (\(slices.count) slices, 16–1024 px)")
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
