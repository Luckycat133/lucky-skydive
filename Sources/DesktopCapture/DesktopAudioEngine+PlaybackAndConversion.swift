import AVFoundation
import Foundation

extension DesktopAudioEngine {
        /// Plays incoming model PCM16 mono audio (e.g. from OpenAI Realtime / Gemini Live).
        /// Serialized under `engineLock` and ignored if capture/playback has been stopped so late
        /// network audio frames never resurrect a stopped `AVAudioEngine`.
        public func enqueuePlaybackPCM16(_ data: Data, sampleRate: Double = 24_000) {
            let sampleCount = data.count / MemoryLayout<Int16>.size
            guard sampleCount > 0 else { return }

            var startFailure: Error?
            engineLock.withLock {
                let canPlay = lock.withLock { isCapturing && isPlaybackEnabled }
                guard canPlay else { return }

                let fmt: AVAudioFormat? = lock.withLock {
                    if let cached = cachedPlaybackFormat, cached.sampleRate == sampleRate {
                        return cached
                    }
                    let created = AVAudioFormat(
                        commonFormat: .pcmFormatFloat32,
                        sampleRate: sampleRate,
                        channels: 1,
                        interleaved: false
                    )
                    cachedPlaybackFormat = created
                    return created
                }

                guard let fmt,
                      let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(sampleCount)),
                      let dst = buffer.floatChannelData?[0] else { return }

                buffer.frameLength = AVAudioFrameCount(sampleCount)
                data.withUnsafeBytes { raw in
                    let samples = raw.bindMemory(to: Int16.self)
                    for i in 0..<sampleCount {
                        dst[i] = Float(samples[i]) / Float(Int16.max)
                    }
                }

                if !engine.isRunning {
                    guard ProcessInfo.processInfo.systemUptime >= playbackRetryUptime else { return }
                    do {
                        try engine.start()
                    } catch {
                        playbackRetryUptime = ProcessInfo.processInfo.systemUptime + Self.playbackRetryInterval
                        startFailure = error
                        return
                    }
                }
                if !playerNode.isPlaying {
                    playerNode.play()
                }
                playerNode.scheduleBuffer(buffer)
            }
            if let startFailure {
                onAudioError?(startFailure)
            }
        }

        public func interruptPlayback() {
            engineLock.withLock {
                let canPlay = lock.withLock { isCapturing && isPlaybackEnabled }
                playerNode.stop()
                if canPlay && engine.isRunning {
                    playerNode.play()
                }
            }
        }

        /// Exposed for lifecycle verification tests without touching private CoreAudio internals.
        /// Test hook: the live tap's capture generation.
        var captureGenerationForTesting: UInt64 {
            lock.withLock { captureGeneration }
        }

        public var isAudioEngineRunning: Bool {
            engineLock.withLock { engine.isRunning }
        }

        internal func handleInputBuffer(_ buffer: AVAudioPCMBuffer, time: AVAudioTime, generation: UInt64) {
            let state = lock.withLock { () -> (active: Bool, muted: Bool, rate: Int, epoch: UInt64) in
                let active = isCapturing && captureGeneration == generation
                return (active, isMuted, Int(targetSampleRate), muteEpoch)
            }
            guard state.active else { return }

            onRawBuffer?(buffer, time)

            if state.muted {
                return
            }

            let reading = meter.process(buffer: buffer)
            // Re-check generation so an in-flight tap callback cannot overwrite reset meter state after mute/stop.
            let stillActive = lock.withLock {
                isCapturing && !isMuted && captureGeneration == generation && muteEpoch == state.epoch
            }
            guard stillActive else { return }
            onMeterReading?(reading)
            onCaptureMeterReading?(reading, generation)

            let chunk: Data? = converterLock.withLock {
                guard let outFmt = outputFormat else { return nil }
                if converter == nil ||
                    converter?.inputFormat.sampleRate != buffer.format.sampleRate ||
                    converter?.inputFormat.channelCount != buffer.format.channelCount ||
                    converter?.inputFormat.commonFormat != buffer.format.commonFormat {
                    converter = Self.makeConverter(from: buffer.format, to: outFmt)
                }
                guard let converter else { return nil }
                return Self.convertToPCM16(buffer: buffer, using: converter, outputFormat: outFmt)
            }

            guard let chunk else { return }
            let stillValid = lock.withLock {
                isCapturing && !isMuted && captureGeneration == generation && muteEpoch == state.epoch
            }
            guard stillValid else { return }
            onPCM16Chunk?(chunk, state.rate)
            onPCM16ChunkWithVAD?(chunk, state.rate, reading.isSpeaking, generation)
        }

        /// Creates an `AVAudioConverter` with explicit mono channel mapping `[0]` whenever the input
        /// is multi-channel (e.g. macOS Voice Processing I/O on Studio Display exposes 10 channels where
        /// default channel mixing silently outputs all-zero PCM16 without an explicit channelMap).
        public static func makeConverter(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) -> AVAudioConverter? {
            guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                return nil
            }
            if inputFormat.channelCount > 1 && outputFormat.channelCount == 1 {
                converter.channelMap = [0]
            }
            return converter
        }

        /// Converts an incoming hardware PCM buffer into mono interleaved Int16 PCM bytes.
        /// Accepts `.inputRanDry` alongside `.haveData` / `.endOfStream`, because Apple's
        /// resampling `AVAudioConverter` (e.g. 24kHz AirPods or 48kHz USB → 16kHz) returns
        /// `.inputRanDry` whenever a single tap buffer produces valid resampled frames without
        /// filling the entire rounded-up capacity.
        public static func convertToPCM16(
            buffer: AVAudioPCMBuffer,
            using converter: AVAudioConverter,
            outputFormat outFmt: AVAudioFormat
        ) -> Data? {
            guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return nil }
            if buffer.format.channelCount > 1 && outFmt.channelCount == 1 && converter.channelMap != [0] {
                converter.channelMap = [0]
            }
            let ratio = outFmt.sampleRate / buffer.format.sampleRate
            let outFrames = AVAudioFrameCount(max(1, Int((Double(buffer.frameLength) * ratio).rounded(.up)) + 16))
            guard let converted = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outFrames) else { return nil }

            var consumed = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error, error == nil, converted.frameLength > 0,
                  let int16Ptr = converted.int16ChannelData?[0] else {
                return nil
            }
            let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
            return Data(bytes: int16Ptr, count: byteCount)
        }
}
