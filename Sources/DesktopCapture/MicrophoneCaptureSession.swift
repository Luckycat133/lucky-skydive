import AVFoundation
import SkydiveSupport

/// Capture-only fallback for microphones `AVAudioEngine` refuses to start (`-10868` and friends, seen with
/// Bluetooth HFP and virtual devices). It never builds an input/output graph, so output format changes can't break it.
final class MicrophoneCaptureSession: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.skydive.audio.capture-session", qos: .userInteractive)
    private let onBuffer: (AVAudioPCMBuffer, AVAudioTime) -> Void

    init(device: AudioInputDevice, onBuffer: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
        self.onBuffer = onBuffer
        super.init()
        guard let microphone = AVCaptureDevice(uniqueID: device.uid) else {
            throw SkydiveError.apple("The selected microphone is no longer available.")
        }
        let input = try AVCaptureDeviceInput(device: microphone)
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
        ]
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw SkydiveError.apple("Cannot capture audio from \(microphone.localizedName).")
        }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
    }

    var isRunning: Bool { session.isRunning }

    /// Blocks until the device is running, which can take seconds over Bluetooth.
    func start() throws {
        session.startRunning()
        guard session.isRunning else {
            throw SkydiveError.apple("The microphone did not start.")
        }
    }

    func stop() {
        output.setSampleBufferDelegate(nil, queue: nil)
        session.stopRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        onBuffer(buffer, AVAudioTime(hostTime: CMClockConvertHostTimeToSystemUnits(sampleBuffer.presentationTimeStamp)))
    }

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0,
              let description = sampleBuffer.formatDescription,
              let stream = description.audioStreamBasicDescription, stream.mChannelsPerFrame > 0 else { return nil }
        // AVAudioFormat needs an explicit layout above two channels.
        let layout = stream.mChannelsPerFrame > 2
            ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | stream.mChannelsPerFrame)
            : nil
        guard let format = withUnsafePointer(to: stream, { AVAudioFormat(streamDescription: $0, channelLayout: layout) }),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
