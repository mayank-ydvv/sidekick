import CoreAudio
import CoreGraphics
import Foundation

/// Which microphone to listen with.
enum InputDevices {
    /// Bluetooth headphones have to switch to call mode before their microphone works: that loses the first second or
    /// two of what you say and makes everything sound worse. The Mac's own microphone is ready at once.
    /// Returns the device to use instead of the system's choice, or nil to leave it alone.
    static func preferred(useMacMic: Bool, defaultTransport: UInt32?, builtIn: AudioDeviceID?, lidOpen: Bool) -> AudioDeviceID? {
        guard useMacMic, lidOpen, let builtIn, let t = defaultTransport,
              t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE else { return nil }
        return builtIn
    }

    static func preferred(useMacMic: Bool) -> AudioDeviceID? {
        guard useMacMic else { return nil }
        return preferred(useMacMic: true, defaultTransport: defaultInput().flatMap(transport), builtIn: builtInMic(), lidOpen: lidOpen())
    }

    static func defaultInput() -> AudioDeviceID? {
        let id: AudioDeviceID? = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, 0)
        return id == 0 ? nil : id
    }

    static func transport(_ id: AudioDeviceID) -> UInt32? { read(id, kAudioDevicePropertyTransportType, 0) }

    /// The Mac's own microphone (nil on a Mac without one).
    static func builtInMic() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }
    }

    /// With the lid closed the built-in microphone is switched off (its screen isn't active either).
    static func lidOpen() -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return true }
        return ids.prefix(Int(n)).contains { CGDisplayIsBuiltin($0) != 0 }
    }

    static func describe(_ transport: UInt32?) -> String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        case kAudioDeviceTransportTypeUSB: "usb"
        case nil: "none"
        default: "other"
        }
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func address(_ s: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ initial: T) -> T? {
        var addr = address(s)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }
}
