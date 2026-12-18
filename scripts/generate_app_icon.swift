#!/usr/bin/env swift
// Procedurally renders the Skydive macOS app icon (clean-room CoreGraphics artwork):
// a deep-navy continuous-corner squircle holding the 7-petal cobalt Liquid-Glass Blossom
// with a sculpted Skydive dart diving through its centre. Every iconset slice (16…1024 px)
// is drawn natively at its pixel size, then compiled with `iconutil -c icns`.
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

let cobalt = (r: 53.0 / 255.0, g: 102.0 / 255.0, b: 240.0 / 255.0)
let petalCount = 7 // Canonical Skydive Blossom; keep in sync with GlassDockTileController.petalCount.

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)!
}

// MARK: - Geometry helpers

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

/// Pillowy teardrop petal pointing along +X, base at the origin.
func petalPath(length: CGFloat, width: CGFloat, transform: CGAffineTransform) -> CGPath {
    let path = CGMutablePath()
    let half = width / 2
    path.move(to: .zero)
    path.addCurve(
        to: CGPoint(x: length, y: 0),
        control1: CGPoint(x: length * 0.18, y: half * 1.25),
        control2: CGPoint(x: length * 0.98, y: half * 1.05)
    )
    path.addCurve(
        to: .zero,
        control1: CGPoint(x: length * 0.98, y: -half * 1.05),
        control2: CGPoint(x: length * 0.18, y: -half * 1.25)
    )
    path.closeSubpath()
    var t = transform
    return path.copy(using: &t) ?? path
}

/// Sculpted swept-wing dart pointing "down-left" (diving), centred on the origin.
func dartPath(scale s: CGFloat, transform: CGAffineTransform) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: 1.0 * s))            // nose
    path.addQuadCurve(to: CGPoint(x: 0.56 * s, y: -0.78 * s), control: CGPoint(x: 0.22 * s, y: -0.05 * s))
    path.addQuadCurve(to: CGPoint(x: 0, y: -0.42 * s), control: CGPoint(x: 0.22 * s, y: -0.50 * s))
    path.addQuadCurve(to: CGPoint(x: -0.56 * s, y: -0.78 * s), control: CGPoint(x: -0.22 * s, y: -0.50 * s))
    path.addQuadCurve(to: CGPoint(x: 0, y: 1.0 * s), control: CGPoint(x: -0.22 * s, y: -0.05 * s))
    path.closeSubpath()
    var t = transform
    return path.copy(using: &t) ?? path
}

// MARK: - Artwork

func drawIcon(in ctx: CGContext, side: CGFloat) {
    // macOS Big Sur+ grid: 824/1024 body centred, with room for the drop shadow.
    let inset = side * (100.0 / 1024.0)
    let body = CGRect(x: inset, y: inset + side * 0.008, width: side - inset * 2, height: side - inset * 2)
    let bodySize = body.width
    let center = CGPoint(x: body.midX, y: body.midY)
    let squircle = squirclePath(in: body)
    let tiny = side <= 32 // Simplify detail at Finder list sizes so the silhouette stays crisp.

    // 1. Grounding drop shadow + base.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.014), blur: side * 0.032, color: rgba(0, 0, 0, 0.42))
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(0.03, 0.05, 0.13))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep twilight glass body.
    ctx.drawLinearGradient(
        gradient([rgba(0.09, 0.14, 0.34), rgba(0.04, 0.06, 0.17), rgba(0.015, 0.02, 0.07)], [0, 0.55, 1]),
        start: CGPoint(x: center.x, y: body.maxY),
        end: CGPoint(x: center.x, y: body.minY),
        options: []
    )

    // Warm horizon haze along the bottom edge (dawn over the drop zone).
    ctx.drawRadialGradient(
        gradient([rgba(0.96, 0.62, 0.48, 0.30), rgba(0.96, 0.62, 0.48, 0)], [0, 1]),
        startCenter: CGPoint(x: center.x, y: body.minY - bodySize * 0.12),
        startRadius: 0,
        endCenter: CGPoint(x: center.x, y: body.minY - bodySize * 0.12),
        endRadius: bodySize * 0.62,
        options: []
    )

    // Cobalt bloom behind the Blossom.
    ctx.drawRadialGradient(
        gradient([rgba(cobalt.r, cobalt.g, cobalt.b, 0.62), rgba(cobalt.r, cobalt.g, cobalt.b, 0)], [0, 1]),
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: bodySize * 0.48,
        options: []
    )

    // Faint star field (deterministic) for large sizes only.
    if side >= 128 {
        var seed: UInt64 = 0x5EED_CAFE
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFFFF) / CGFloat(0xFFFF)
        }
        for _ in 0..<26 {
            let p = CGPoint(x: body.minX + next() * bodySize, y: body.midY + next() * bodySize * 0.5)
            let r = side * (0.0018 + next() * 0.0026)
            ctx.setFillColor(rgba(0.85, 0.90, 1.0, 0.25 + next() * 0.45))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
    }

    // 2. Seven-petal Liquid-Glass Blossom.
    let petalLength = bodySize * 0.33
    let petalWidth = bodySize * 0.205
    let petalBase = bodySize * 0.035
    for i in 0..<petalCount {
        let angle = CGFloat(i) * 2 * .pi / CGFloat(petalCount) + .pi / 2
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: angle)
            .translatedBy(x: petalBase, y: 0)
        let petal = petalPath(length: petalLength, width: petalWidth, transform: transform)
        let base = CGPoint(x: center.x + cos(angle) * petalBase, y: center.y + sin(angle) * petalBase)
        let tip = CGPoint(
            x: center.x + cos(angle) * (petalBase + petalLength),
            y: center.y + sin(angle) * (petalBase + petalLength)
        )

        // Soft contact shadow.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.006), blur: side * 0.018, color: rgba(0, 0.02, 0.12, 0.5))
        ctx.addPath(petal)
        ctx.setFillColor(rgba(cobalt.r, cobalt.g, cobalt.b, 0.62))
        ctx.fillPath()
        ctx.restoreGState()

        // Glass body: deep cobalt core → luminous sky-tinted tip.
        ctx.saveGState()
        ctx.addPath(petal)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient(
                [rgba(0.10, 0.22, 0.70, 0.92), rgba(cobalt.r, cobalt.g, cobalt.b, 0.90), rgba(0.62, 0.80, 1.0, 0.95)],
                [0, 0.48, 1]
            ),
            start: base,
            end: tip,
            options: []
        )
        if !tiny {
            // Inner refraction caustic across the petal.
            let mid = CGPoint(x: (base.x + tip.x) / 2, y: (base.y + tip.y) / 2)
            ctx.drawRadialGradient(
                gradient([rgba(0.80, 0.92, 1.0, 0.34), rgba(0.80, 0.92, 1.0, 0)], [0, 1]),
                startCenter: mid,
                startRadius: 0,
                endCenter: mid,
                endRadius: petalWidth * 0.55,
                options: []
            )
        }
        ctx.restoreGState()

        if !tiny {
            // Hairline glass rim.
            ctx.saveGState()
            ctx.addPath(petal)
            ctx.setStrokeColor(rgba(1, 1, 1, 0.42))
            ctx.setLineWidth(max(0.5, side * 0.0035))
            ctx.strokePath()
            ctx.restoreGState()

            // Specular highlight near the tip.
            let hl = CGPath(
                ellipseIn: CGRect(x: petalLength * 0.56, y: petalWidth * 0.08, width: petalLength * 0.28, height: petalWidth * 0.17),
                transform: [transform]
            )
            ctx.addPath(hl)
            ctx.setFillColor(rgba(1, 1, 1, 0.36))
            ctx.fillPath()
        }
    }

    // 3. Sculpted Skydive dart diving through the Blossom centre.
    let dartScale = bodySize * 0.20
    let dartTransform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: .pi * 0.80)
    let dart = dartPath(scale: dartScale, transform: dartTransform)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.008), blur: side * 0.03, color: rgba(0.30, 0.55, 1.0, 0.9))
    ctx.addPath(dart)
    ctx.setFillColor(rgba(1, 1, 1, 0.98))
    ctx.fillPath()
    ctx.restoreGState()

    if !tiny {
        // Bevel: shade one wing so the dart reads as sculpted, not flat.
        ctx.saveGState()
        ctx.addPath(dart)
        ctx.clip()
        let noseDir = CGPoint(x: -sin(.pi * 0.80), y: cos(.pi * 0.80))
        let side1 = CGPoint(x: center.x - noseDir.y * dartScale, y: center.y + noseDir.x * dartScale)
        let side2 = CGPoint(x: center.x + noseDir.y * dartScale, y: center.y - noseDir.x * dartScale)
        ctx.drawLinearGradient(
            gradient([rgba(0.78, 0.86, 1.0, 0), rgba(0.78, 0.86, 1.0, 0), rgba(0.55, 0.68, 0.98, 0.55)], [0, 0.5, 0.51]),
            start: side1,
            end: side2,
            options: [.drawsAfterEndLocation]
        )
        ctx.restoreGState()

        // Contrail streaming behind the dart.
        let tail = CGPoint(x: center.x - noseDir.x * dartScale * 0.5, y: center.y - noseDir.y * dartScale * 0.5)
        let trailEnd = CGPoint(x: center.x - noseDir.x * bodySize * 0.46, y: center.y - noseDir.y * bodySize * 0.46)
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(side * 0.012)
        ctx.setBlendMode(.screen)
        ctx.move(to: tail)
        ctx.addLine(to: trailEnd)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([rgba(0.85, 0.93, 1.0, 0.75), rgba(0.85, 0.93, 1.0, 0)], [0, 1]),
            start: tail,
            end: trailEnd,
            options: []
        )
        ctx.restoreGState()
    }

    // 4. Top glass sheen.
    ctx.drawLinearGradient(
        gradient([rgba(1, 1, 1, 0.20), rgba(1, 1, 1, 0)], [0, 1]),
        start: CGPoint(x: center.x, y: body.maxY),
        end: CGPoint(x: center.x, y: body.midY + bodySize * 0.12),
        options: []
    )
    ctx.restoreGState()

    // 5. Hairline rim.
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.22))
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

// MARK: - Iconset → icns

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
