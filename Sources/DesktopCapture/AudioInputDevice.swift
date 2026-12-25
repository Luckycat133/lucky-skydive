import CoreAudio
import Foundation

/// The macOS default input device, read directly from the CoreAudio HAL.
struct AudioInputDevice: Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String

    /// `nil` when macOS has no usable default input (e.g. a Mac Studio whose headphones are disconnected).
    /// Starting `AVAudioEngine` input in that state fails with an opaque `-10868`.
    static func systemDefault() -> AudioInputDevice? {
        var id = AudioDeviceID(kAudioObjectUnknown)
        guard read(kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &id),
              id != kAudioObjectUnknown,
              hasInputChannels(id) else { return nil }

        // Not every driver implements the property, so only an explicit "not alive" rules a device out.
        var alive: UInt32 = 1
        if read(kAudioDevicePropertyDeviceIsAlive, of: id, into: &alive), alive == 0 { return nil }

        var uid: Unmanaged<CFString>?
        guard read(kAudioDevicePropertyDeviceUID, of: id, into: &uid), let uid else { return nil }
        return AudioInputDevice(id: id, uid: uid.takeRetainedValue() as String)
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout T) -> Bool {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) == noErr
        }
    }

    private static func hasInputChannels(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.contains { $0.mNumberChannels > 0 }
    }
}
