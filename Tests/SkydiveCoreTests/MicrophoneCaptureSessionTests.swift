import AVFoundation
import XCTest
@testable import DesktopCapture

final class MicrophoneCaptureSessionTests: XCTestCase {
    private func roundTrip(channels: AVAudioChannelCount) throws -> (source: AVAudioPCMBuffer, result: AVAudioPCMBuffer) {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, interleaved: false, channelLayout: layout)
        let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        source.frameLength = 480
        for c in 0..<Int(channels) {
            for i in 0..<480 { source.floatChannelData![c][i] = c == 0 ? sinf(Float(i) * 0.1) * 0.5 : 0 }
        }
        let sample = try CMSampleBuffer(
            dataBuffer: nil,
            dataReady: false,
            formatDescription: format.formatDescription,
            numSamples: 480,
            presentationTimeStamp: .zero,
            packetDescriptions: []
        ) { _ in noErr }
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: source.audioBufferList
        ), noErr)
        return (source, try XCTUnwrap(MicrophoneCaptureSession.pcmBuffer(from: sample)))
    }

    func testSampleBufferConversionKeepsFormatAndAudio() throws {
        let (source, result) = try roundTrip(channels: 1)
        XCTAssertEqual(result.format.sampleRate, 24_000)
        XCTAssertEqual(result.frameLength, 480)
        for i in 0..<480 { XCTAssertEqual(result.floatChannelData![0][i], source.floatChannelData![0][i]) }
    }

    /// Multi-channel interfaces must not crash or produce silent PCM16.
    func testMultiChannelSampleBufferConvertsToAudiblePCM16() throws {
        let (_, result) = try roundTrip(channels: 10)
        XCTAssertEqual(result.format.channelCount, 10)
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let converter = try XCTUnwrap(DesktopAudioEngine.makeConverter(from: result.format, to: target))
        let data = try XCTUnwrap(DesktopAudioEngine.convertToPCM16(buffer: result, using: converter, outputFormat: target))
        let peak = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        XCTAssertGreaterThan(peak, 8_000)
    }
}
