import AVFoundation
import CoreAudio

/// Records from one particular microphone and nothing else. AVAudioEngine always opens the system's input and output
/// first, even when told to use another device, which is enough to push Bluetooth headphones into call mode.
final class DeviceMic {
    private let device: AudioDeviceID
    private let queue = DispatchQueue(label: "sidekick.mic", qos: .userInteractive)
    private var proc: AudioDeviceIOProcID?

    struct Failed: LocalizedError {
        let step: String, status: OSStatus
        var errorDescription: String? { "the mac's microphone didn't start (\(step), \(status))" }
    }

    /// Starts at once; `onBuffer` gets each piece of sound on a background queue and must not keep it.
    /// `prepare` is told the format before any sound arrives.
    init(device: AudioDeviceID, prepare: (AVAudioFormat) throws -> Void, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        self.device = device
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat, mScope: kAudioObjectPropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &asbd)
        guard status == noErr, asbd.mSampleRate > 0, let format = AVAudioFormat(streamDescription: &asbd) else {
            throw Failed(step: "format", status: status)
        }
        try prepare(format)
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input), buffer.frameLength > 0 else { return }
            onBuffer(buffer)
        }
        guard status == noErr, let proc else { throw Failed(step: "open", status: status) }
        status = AudioDeviceStart(device, proc)
        guard status == noErr else {
            stop()
            throw Failed(step: "start", status: status)
        }
    }

    /// No more sound arrives after this returns.
    func stop() {
        guard let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
        queue.sync {}
    }

    deinit { stop() }
}
