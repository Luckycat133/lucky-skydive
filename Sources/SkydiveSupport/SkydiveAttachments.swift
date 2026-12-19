import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Classification of a file or image attached to a Skydive composer prompt.
public enum ComposerAttachmentKind: String, Codable, Equatable, Hashable, Sendable {
    case image
    case textFile
    case file
}

/// A pending file or image attachment attached to the Skydive composer (`PendingAppAttachments`).
public struct ComposerAttachment: Identifiable, Equatable, Hashable, Sendable {
    public static let maxImageDimension = 1280
    public static let maxTextPreviewBytes = 16 * 1024
    public static let maxRawImageFileBytes = 64 * 1024 * 1024

    public let id: UUID
    public let kind: ComposerAttachmentKind
    public let displayName: String
    public let mimeType: String
    public let byteCount: Int
    public let fileURL: URL?
    /// Downscaled max-1280px JPEG representation for multimodal model payloads & crisp thumbnail previews.
    public let imageJPEGData: Data?
    /// UTF-8 excerpt (up to 16 KB) for text, source code, JSON, Markdown, and configuration files.
    public let textPreview: String?

    public init(
        id: UUID = UUID(),
        kind: ComposerAttachmentKind,
        displayName: String,
        mimeType: String,
        byteCount: Int,
        fileURL: URL? = nil,
        imageJPEGData: Data? = nil,
        textPreview: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.mimeType = mimeType
        self.byteCount = max(0, byteCount)
        self.fileURL = fileURL
        self.imageJPEGData = imageJPEGData
        self.textPreview = textPreview
    }

    public var isImage: Bool { kind == .image }
    public var isText: Bool { kind == .textFile }

    public var base64JPEG: String? {
        imageJPEGData?.base64EncodedString()
    }

    public var symbolName: String {
        switch kind {
        case .image: return "photo"
        case .textFile: return "doc.text"
        case .file: return "doc"
        }
    }

    public var formattedByteCount: String {
        Self.formatByteCount(byteCount)
    }

    public var deduplicationKey: String? {
        fileURL?.standardizedFileURL.path
    }

    /// Creates a `ComposerAttachment` from a local file URL, automatically classifying images,
    /// UTF-8 text/code files (with up to 16 KB excerpt), and general binary files.
    public static func fromFileURL(_ url: URL) -> ComposerAttachment? {
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL else { return nil }

        let accessed = standardized.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                standardized.stopAccessingSecurityScopedResource()
            }
        }

        guard let values = try? standardized.resourceValues(forKeys: [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentTypeKey,
            .localizedNameKey
        ]) else {
            return nil
        }

        if values.isDirectory == true {
            return nil
        }

        let displayName = standardized.lastPathComponent.isEmpty
            ? (values.localizedName ?? "Attachment")
            : standardized.lastPathComponent
        let fileSize = max(0, values.fileSize ?? 0)
        let contentType = values.contentType
            ?? UTType(filenameExtension: standardized.pathExtension)
            ?? .data
        let mimeType = contentType.preferredMIMEType ?? Self.fallbackMIMEType(for: standardized.pathExtension)

        // 1. Image files: decode and downscale to max 1280px JPEG.
        if Self.isImageType(contentType, pathExtension: standardized.pathExtension) {
            guard fileSize > 0, fileSize <= maxRawImageFileBytes,
                  let rawData = try? Data(contentsOf: standardized, options: .mappedIfSafe),
                  let jpegData = encodeDownscaledJPEG(from: rawData, maxDimension: maxImageDimension) else {
                return nil
            }
            return ComposerAttachment(
                kind: .image,
                displayName: displayName,
                mimeType: "image/jpeg",
                byteCount: jpegData.count,
                fileURL: standardized,
                imageJPEGData: jpegData,
                textPreview: nil
            )
        }

        // 2. Text / source / config files: read bounded UTF-8 excerpt up to 16 KB.
        let knownText = Self.isTextType(contentType, pathExtension: standardized.pathExtension)
        if knownText {
            if let excerpt = readTextExcerpt(from: standardized, maxBytes: maxTextPreviewBytes) {
                return ComposerAttachment(
                    kind: .textFile,
                    displayName: displayName,
                    mimeType: mimeType,
                    byteCount: fileSize,
                    fileURL: standardized,
                    imageJPEGData: nil,
                    textPreview: excerpt
                )
            }
        } else if fileSize > 0, fileSize <= 64 * 1024,
                  let excerpt = readTextExcerpt(from: standardized, maxBytes: maxTextPreviewBytes) {
            // Heuristic fallback for extensionless or custom UTF-8 text files without NUL bytes.
            return ComposerAttachment(
                kind: .textFile,
                displayName: displayName,
                mimeType: mimeType == "application/octet-stream" ? "text/plain" : mimeType,
                byteCount: fileSize,
                fileURL: standardized,
                imageJPEGData: nil,
                textPreview: excerpt
            )
        }

        // 3. Arbitrary binary file metadata attachment.
        return ComposerAttachment(
            kind: .file,
            displayName: displayName,
            mimeType: mimeType,
            byteCount: fileSize,
            fileURL: standardized,
            imageJPEGData: nil,
            textPreview: nil
        )
    }

    /// Creates an image `ComposerAttachment` from in-memory image bytes (PNG, JPEG, TIFF, HEIC, etc.),
    /// downscaling the longest edge to at most 1280px JPEG.
    public static func fromImageData(_ data: Data, name: String = "Image.jpg") -> ComposerAttachment? {
        guard let jpegData = encodeDownscaledJPEG(from: data, maxDimension: maxImageDimension) else {
            return nil
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Image.jpg" : trimmedName
        return ComposerAttachment(
            kind: .image,
            displayName: resolvedName,
            mimeType: "image/jpeg",
            byteCount: jpegData.count,
            fileURL: nil,
            imageJPEGData: jpegData,
            textPreview: nil
        )
    }

    /// Creates a UTF-8 text attachment directly from in-memory text (truncated cleanly to 16 KB).
    public static func fromTextSnippet(_ text: String, name: String = "Snippet.txt") -> ComposerAttachment? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let rawData = Data(text.utf8)
        let excerpt = truncateUTF8(rawData, maxBytes: maxTextPreviewBytes)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ComposerAttachment(
            kind: .textFile,
            displayName: trimmedName.isEmpty ? "Snippet.txt" : trimmedName,
            mimeType: "text/plain",
            byteCount: rawData.count,
            fileURL: nil,
            imageJPEGData: nil,
            textPreview: excerpt
        )
    }

    // MARK: - Formatting & Classification Helpers

    public static func formatByteCount(_ bytes: Int) -> String {
        let value = max(0, bytes)
        if value < 1024 {
            return "\(value) B"
        }
        let kb = Double(value) / 1024.0
        if kb < 1024.0 {
            return kb >= 100 ? "\(Int(kb.rounded())) KB" : String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "webp", "bmp"
    ]

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "jsonl", "yaml", "yml", "toml",
        "swift", "py", "js", "mjs", "cjs", "ts", "tsx", "jsx", "rs", "go",
        "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "metal",
        "java", "kt", "kts", "rb", "php", "sh", "zsh", "bash", "fish",
        "sql", "csv", "tsv", "log", "xml", "html", "htm", "css", "scss", "less",
        "env", "ini", "conf", "cfg", "plist", "pbxproj", "xcconfig",
        "graphql", "gql", "proto", "dockerfile", "gitignore", "makefile"
    ]

    private static func isImageType(_ type: UTType, pathExtension: String) -> Bool {
        if type.conforms(to: .image) && !type.conforms(to: .svg) {
            return true
        }
        return imageExtensions.contains(pathExtension.lowercased())
    }

    private static func isTextType(_ type: UTType, pathExtension: String) -> Bool {
        if type.conforms(to: .text)
            || type.conforms(to: .sourceCode)
            || type.conforms(to: .json)
            || type.conforms(to: .xml)
            || type.conforms(to: .propertyList)
            || type.conforms(to: .yaml)
            || type.conforms(to: .shellScript)
            || type.conforms(to: .script)
            || type.conforms(to: .html)
            || type.conforms(to: .svg) {
            return true
        }
        return textExtensions.contains(pathExtension.lowercased())
    }

    private static func fallbackMIMEType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "md", "markdown": return "text/markdown"
        case "json", "jsonl": return "application/json"
        case "yaml", "yml": return "application/yaml"
        case "swift", "py", "ts", "tsx", "js", "rs", "go", "sh", "txt", "log": return "text/plain"
        case "csv": return "text/csv"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }

    private static func readTextExcerpt(from url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let chunk = try? handle.read(upToCount: maxBytes + 4) else { return nil }
        if chunk.isEmpty { return "" }
        if chunk.contains(0) { return nil }
        return truncateUTF8(chunk, maxBytes: maxBytes)
    }

    private static func truncateUTF8(_ data: Data, maxBytes: Int) -> String {
        var slice = data.count > maxBytes ? data.prefix(maxBytes) : data[...]
        while !slice.isEmpty {
            if let decoded = String(data: Data(slice), encoding: .utf8) {
                return decoded
            }
            slice = slice.dropLast()
        }
        return ""
    }

    private static func encodeDownscaledJPEG(from data: Data, maxDimension: Int) -> Data? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        var targetMaxPixel = maxDimension
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int {
            let longestEdge = max(width, height)
            if longestEdge > 0 {
                targetMaxPixel = min(maxDimension, longestEdge)
            }
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixel
        ]
        guard let decodedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        let imageToEncode = flattenAlphaIfNeeded(decodedImage) ?? decodedImage
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let encodeOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.82
        ]
        CGImageDestinationAddImage(destination, imageToEncode, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    private static func flattenAlphaIfNeeded(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return image
        default:
            break
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return image
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

/// Outcome of attempting to enqueue a single `ComposerAttachment`.
public enum ComposerAttachmentEnqueueOutcome: Equatable, Sendable {
    case added
    case duplicate
    case maxCountReached(maxCount: Int)
    case maxTotalBytesReached(maxTotalBytes: Int)
}

/// Bounded queue enforcing attachment count, total byte budget, and URL deduplication.
public struct ComposerAttachmentQueue: Equatable, Sendable {
    public static let defaultMaxCount = 6
    public static let defaultMaxTotalBytes = 12 * 1024 * 1024

    public let maxCount: Int
    public let maxTotalBytes: Int
    public private(set) var items: [ComposerAttachment]

    public init(
        items: [ComposerAttachment] = [],
        maxCount: Int = defaultMaxCount,
        maxTotalBytes: Int = defaultMaxTotalBytes
    ) {
        self.maxCount = max(1, maxCount)
        self.maxTotalBytes = max(1, maxTotalBytes)
        self.items = []
        for item in items {
            _ = add(item)
        }
    }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    public var totalByteCount: Int {
        items.reduce(0) { $0 + $1.byteCount }
    }

    @discardableResult
    public mutating func add(_ attachment: ComposerAttachment) -> ComposerAttachmentEnqueueOutcome {
        if items.contains(where: { $0.id == attachment.id }) {
            return .duplicate
        }
        if let key = attachment.deduplicationKey,
           items.contains(where: { $0.deduplicationKey == key }) {
            return .duplicate
        }
        if items.count >= maxCount {
            return .maxCountReached(maxCount: maxCount)
        }
        if totalByteCount + attachment.byteCount > maxTotalBytes {
            return .maxTotalBytesReached(maxTotalBytes: maxTotalBytes)
        }
        items.append(attachment)
        return .added
    }

    public mutating func remove(id: UUID) {
        items.removeAll { $0.id == id }
    }

    public mutating func clear() {
        items.removeAll()
    }

    public mutating func drain() -> [ComposerAttachment] {
        let snapshot = items
        items.removeAll()
        return snapshot
    }
}

/// Compact session telemetry summary (`ProductUsage` / `SessionUsage`) for the HUD usage platter.
public struct SessionUsageSummary: Equatable, Hashable, Codable, Sendable {
    public var turns: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedTokens: Int
    public var estimatedActiveSeconds: TimeInterval
    public var modelName: String

    public init(
        turns: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cachedTokens: Int = 0,
        estimatedActiveSeconds: TimeInterval = 0,
        modelName: String = ""
    ) {
        self.turns = max(0, turns)
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cachedTokens = max(0, cachedTokens)
        self.estimatedActiveSeconds = max(0, estimatedActiveSeconds)
        self.modelName = modelName
    }

    public var totalTokens: Int {
        inputTokens + outputTokens
    }

    public var shortModelName: String {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Model" }
        if let slash = trimmed.lastIndex(of: "/") {
            let tail = String(trimmed[trimmed.index(after: slash)...])
            if !tail.isEmpty { return tail }
        }
        return trimmed
    }

    public var formattedTotalTokens: String {
        Self.formatTokenCount(totalTokens)
    }

    public var formattedInputTokens: String {
        Self.formatTokenCount(inputTokens)
    }

    public var formattedOutputTokens: String {
        Self.formatTokenCount(outputTokens)
    }

    public var formattedCachedTokens: String {
        Self.formatTokenCount(cachedTokens)
    }

    public var formattedActiveDuration: String {
        let totalSeconds = Int(estimatedActiveSeconds.rounded())
        if totalSeconds < 60 {
            return "\(totalSeconds)s"
        }
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%dh %02dm", hours, minutes)
        }
        return seconds == 0 ? "\(minutes)m" : "\(minutes)m \(seconds)s"
    }

    /// Concise single-line label for the translucent `UsageActivityPillView`.
    public var badgeLabel: String {
        if turns == 0 && totalTokens == 0 {
            return "\(shortModelName) · Ready"
        }
        let turnWord = turns == 1 ? "turn" : "turns"
        var parts = ["\(turns) \(turnWord)", "\(formattedTotalTokens) tok"]
        if cachedTokens > 0 {
            parts.append("\(formattedCachedTokens) cached")
        } else if estimatedActiveSeconds >= 1 {
            parts.append(formattedActiveDuration)
        }
        return parts.joined(separator: " · ")
    }

    public static func from(
        statistics: EngineStatisticsSnapshot,
        modelName: String,
        cachedTokens: Int = 0,
        estimatedActiveSeconds: TimeInterval = 0
    ) -> SessionUsageSummary {
        SessionUsageSummary(
            turns: statistics.turns,
            inputTokens: statistics.inputTokens,
            outputTokens: statistics.outputTokens,
            cachedTokens: cachedTokens,
            estimatedActiveSeconds: estimatedActiveSeconds,
            modelName: modelName
        )
    }

    public static func formatTokenCount(_ count: Int) -> String {
        let value = max(0, count)
        if value < 1_000 {
            return "\(value)"
        }
        if value < 1_000_000 {
            let k = Double(value) / 1_000.0
            return k >= 100 ? "\(Int(k.rounded()))K" : String(format: "%.1fK", k)
        }
        let m = Double(value) / 1_000_000.0
        return String(format: "%.2fM", m)
    }
}
