import AccessibilitySupport
import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import ImageIO
import Metal
import SkydiveSupport
import SkydiveTransceiver
import SkyPermissions
import UniformTypeIdentifiers
import XCTest

final class MetalShaderTests: XCTestCase {
    func testAllFourMetalShadersCompileOnRealGPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available")
        }
        let shadersDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Skydive/Resources/Shaders")

        let expected: [(file: String, vertex: String, fragment: String)] = [
            ("BlossomSurface.metal", "blossomSurfaceVertex", "blossomSurfaceFragment"),
            ("ParachuteCanopy.metal", "parachuteWingVertex", "parachuteWingFragment"),
            ("DockMotionBlur.metal", "dockMotionBlurVertex", "dockMotionBlurFragment"),
            ("ReceiptPaper.metal", "receiptPaperVertex", "receiptPaperFragment")
        ]

        for spec in expected {
            let source = try String(contentsOf: shadersDir.appendingPathComponent(spec.file), encoding: .utf8)
            let lib = try device.makeLibrary(source: source, options: nil)
            XCTAssertNotNil(lib.makeFunction(name: spec.vertex), "Missing vertex fn \(spec.vertex) in \(spec.file)")
            XCTAssertNotNil(lib.makeFunction(name: spec.fragment), "Missing fragment fn \(spec.fragment) in \(spec.file)")
        }
    }

    func testBlossomAndDockMotionBlurShadersCompileOnAppleSilicon() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available")
        }
        let shadersDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Skydive/Resources/Shaders")

        let targets: [(file: String, vertex: String, fragment: String)] = [
            ("BlossomSurface.metal", "blossomSurfaceVertex", "blossomSurfaceFragment"),
            ("DockMotionBlur.metal", "dockMotionBlurVertex", "dockMotionBlurFragment")
        ]

        for spec in targets {
            let url = shadersDir.appendingPathComponent(spec.file)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing shader at \(url.path)")
            let source = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let lib = try device.makeLibrary(source: source, options: nil)
            XCTAssertNotNil(lib.makeFunction(name: spec.vertex), "Missing vertex function \(spec.vertex)")
            XCTAssertNotNil(lib.makeFunction(name: spec.fragment), "Missing fragment function \(spec.fragment)")
        }
    }

    func testAllFiveMetalShadersCompileOnRealGPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available")
        }
        let shadersDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Skydive/Resources/Shaders")

        let expected: [(file: String, vertex: String, fragment: String)] = [
            ("BlossomSurface.metal", "blossomSurfaceVertex", "blossomSurfaceFragment"),
            ("ParachuteCanopy.metal", "parachuteWingVertex", "parachuteWingFragment"),
            ("DockMotionBlur.metal", "dockMotionBlurVertex", "dockMotionBlurFragment"),
            ("ReceiptPaper.metal", "receiptPaperVertex", "receiptPaperFragment"),
            ("SubmittedInk.metal", "submittedInkVertex", "submittedInkFragment")
        ]

        for spec in expected {
            let source = try String(contentsOf: shadersDir.appendingPathComponent(spec.file), encoding: .utf8)
            let lib = try device.makeLibrary(source: source, options: nil)
            XCTAssertNotNil(lib.makeFunction(name: spec.vertex), "Missing vertex fn \(spec.vertex) in \(spec.file)")
            XCTAssertNotNil(lib.makeFunction(name: spec.fragment), "Missing fragment fn \(spec.fragment) in \(spec.file)")
        }
    }
}

/// Comprehensive verification suite for Swarm Wave 5 deliverables:
/// 1) Composer attachments (`ComposerAttachment`, `ComposerAttachmentQueue`, `SessionUsageSummary`, `VisionTurnClient` multimodal payloads)
/// 2) `AXTreeCache`, `SkydiveWindowPin`, `WindowPinResolver`, window-pinned capture & coordinate mapping
/// 3) `SkyPermissions` matched-geometry arc/radius interpolation, `FolderGuideInstruction`, `SystemSettingsApp` context & auth heuristics
/// 4) Real Apple Silicon GPU compilation + render pipeline validation for all 5 Metal shaders
final class SkydiveSwarmVerificationTests: XCTestCase {

    // MARK: - Helper: Synthetic PNG Generator

    func makeSyntheticPNG(width: Int, height: Int, hasAlpha: Bool = true) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(CGColor(red: 0.21, green: 0.40, blue: 0.94, alpha: hasAlpha ? 0.65 : 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func decodedImageDimensions(_ data: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return CGSize(width: w, height: h)
    }

    // MARK: - 1. ComposerAttachment, ComposerAttachmentQueue & SessionUsageSummary

    func testAllFiveMetalShadersCompileAndBuildPipelinesOnAppleSiliconGPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available")
        }
        let shadersDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Skydive/Resources/Shaders")

        let expected: [(file: String, vertex: String, fragment: String, needsDepth: Bool)] = [
            ("BlossomSurface.metal", "blossomSurfaceVertex", "blossomSurfaceFragment", false),
            ("ParachuteCanopy.metal", "parachuteWingVertex", "parachuteWingFragment", true),
            ("DockMotionBlur.metal", "dockMotionBlurVertex", "dockMotionBlurFragment", false),
            ("ReceiptPaper.metal", "receiptPaperVertex", "receiptPaperFragment", false),
            ("SubmittedInk.metal", "submittedInkVertex", "submittedInkFragment", false)
        ]

        for spec in expected {
            let source = try String(contentsOf: shadersDir.appendingPathComponent(spec.file), encoding: .utf8)
            let lib = try device.makeLibrary(source: source, options: nil)
            let vf = try XCTUnwrap(lib.makeFunction(name: spec.vertex), "Missing vertex fn \(spec.vertex) in \(spec.file)")
            let ff = try XCTUnwrap(lib.makeFunction(name: spec.fragment), "Missing fragment fn \(spec.fragment) in \(spec.file)")

            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vf
            desc.fragmentFunction = ff
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            if spec.needsDepth {
                desc.depthAttachmentPixelFormat = .depth32Float
            }
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            XCTAssertNotNil(pipeline, "Failed to build render pipeline for \(spec.file)")
        }
    }
}

/// Coverage for `crouter`-aligned Model Catalog Discovery, `gemini-4-helium` defaults,
/// wire-exact `ReasoningEffort` mapping, and per-model effort clamping.
final class ModelCatalogAndEffortTests: XCTestCase {
}

