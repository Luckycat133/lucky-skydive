import AVFoundation
import CoreMedia
import Foundation
import SkydiveSupport

/// Local MP4 task session recorder mirroring `DesktopCapture.DesktopRecording`.
public final class DesktopRecording: @unchecked Sendable {
    public struct Configuration: Codable, Hashable, Sendable {
        public var enabled: Bool
        public var includeMicrophone: Bool
        public var directoryPath: String
        public var rotationMinutes: Int

        public init(
            enabled: Bool = false,
            includeMicrophone: Bool = true,
            directoryPath: String = SkydiveConstants.defaultRecordingsURL.path,
            rotationMinutes: Int = 15
        ) {
            self.enabled = enabled
            self.includeMicrophone = includeMicrophone
            self.directoryPath = directoryPath
            self.rotationMinutes = rotationMinutes
        }
    }

    private static let fileNameDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        return formatter
    }()

    private let queue = DispatchQueue(label: "com.skydive.capture.recording")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var startedSession = false
    private var currentURL: URL?

    public init() {}

    public func start(configuration: Configuration, videoSize: CGSize) throws -> URL {
        let dir = URL(fileURLWithPath: configuration.directoryPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let stamp = Self.fileNameDateFormatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("Skydive-\(stamp).mp4")

        let assetWriter = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: max(2, Int(videoSize.width) & ~1),
            AVVideoHeightKey: max(2, Int(videoSize.height) & ~1),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 3_500_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        if assetWriter.canAdd(vInput) {
            assetWriter.add(vInput)
        }

        var aInput: AVAssetWriterInput?
        if configuration.includeMicrophone {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 48_000,
                AVEncoderBitRateKey: 96_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(input) {
                assetWriter.add(input)
                aInput = input
            }
        }

        guard assetWriter.startWriting() else {
            let error = assetWriter.error ?? SkydiveError.apple("Cannot open the movie file.")
            assetWriter.cancelWriting()
            removePartialFileIfExists(at: url)
            throw error
        }

        queue.sync {
            self.writer = assetWriter
            self.videoInput = vInput
            self.audioInput = aInput
            self.startedSession = false
            self.currentURL = url
        }
        return url
    }

    public func appendVideoSample(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, let writer = self.writer,
                  let videoInput = self.videoInput else { return }

            if writer.status == .failed {
                self.cancelAndCleanupLocked(removeFile: true)
                return
            }
            guard writer.status == .writing, videoInput.isReadyForMoreMediaData else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { return }
            if !self.startedSession {
                writer.startSession(atSourceTime: pts)
                self.startedSession = true
            }
            if !videoInput.append(sampleBuffer) || writer.status == .failed {
                self.cancelAndCleanupLocked(removeFile: true)
            }
        }
    }

    public func finish() async -> URL? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, let writer = self.writer else {
                    continuation.resume(returning: nil)
                    return
                }
                let url = self.currentURL
                if writer.status == .failed {
                    self.cancelAndCleanupLocked(removeFile: true)
                    continuation.resume(returning: nil)
                    return
                }
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                self.writer = nil
                self.videoInput = nil
                self.audioInput = nil
                self.startedSession = false
                self.currentURL = nil

                writer.finishWriting { [weak self] in
                    if writer.status == .failed {
                        if let url {
                            self?.removePartialFileIfExists(at: url)
                        }
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: url)
                    }
                }
            }
        }
    }

    private func cancelAndCleanupLocked(removeFile: Bool) {
        let url = currentURL
        writer?.cancelWriting()
        writer = nil
        videoInput = nil
        audioInput = nil
        startedSession = false
        currentURL = nil
        if removeFile, let url {
            removePartialFileIfExists(at: url)
        }
    }

    private func removePartialFileIfExists(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
