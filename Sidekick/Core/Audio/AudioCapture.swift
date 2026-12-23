import AppKit
import AVFoundation
import os

/// Microphone capture → 16 kHz mono Float32 into a pre-allocated ring buffer.
/// Not an actor: the audio tap runs on a realtime thread and can't await,
/// so the buffer is guarded by an unfair lock instead (see DECISIONS.md).
final class AudioCapture: @unchecked Sendable {
    static let sampleRate: Double = 16_000
    static let maxSeconds: Double = 120

    /// Called on the main queue ~30×/s with the current RMS level (0…1).
    var onLevel: (@MainActor (Float) -> Void)?

    private var engine = AVAudioEngine()
    /// Listen with the Mac's own microphone while Bluetooth headphones are the input (see `InputDevices`).
    var useMacMic: () -> Bool = { false }
    /// Running while the Mac's own microphone is used; the engine below isn't touched then, because even asking it for
    /// its input opens the headphones' microphone.
    private var macMic: DeviceMic?
    /// The Mac's microphone couldn't be used this time: stay with the system's choice until the next press.
    private var macMicFailed = false
    private var startedAt: TimeInterval = 0
    private var restarts = 0
    /// About the last recording: how long the key was held, how much audio came in, and whether the mic switched.
    private(set) var lastHeld: TimeInterval = 0
    private(set) var lastMissedStart = false
    /// Set after the Mac wakes: the old engine can come back "running" but deaf, so build a fresh one next time.
    private var needsRebuild = false
    private var buffersSinceStart = 0
    private var wakeObserver: NSObjectProtocol?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let lock = OSAllocatedUnfairLock(initialState: RingBuffer(capacity: Int(sampleRate * maxSeconds)))
    private var lastLevelTime: TimeInterval = 0
    private(set) var isRunning = false
    /// The microphone went away while listening: what was recorded until then is still there for `stop()`.
    private var lostInput = false
    /// Counts recordings, so a check started for one can't act on the next.
    private var recording = 0
    private var configObserver: NSObjectProtocol?
    /// Called (main queue) when the input device changed and capture restarted — or failed to.
    var onDeviceChange: ((Bool) -> Void)?

    func start() throws {
        guard !isRunning else { return }
        lock.withLock { $0.reset() }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.needsRebuild = true
            }
        }
        macMicFailed = false
        lostInput = false
        recording += 1
        let mine = recording
        restarts = 0
        lastMissedStart = false
        startedAt = ProcessInfo.processInfo.systemUptime
        buffersSinceStart = 0
        if !startMacMic() { try startEngine() }
        isRunning = true
        // Running but deaf (no buffers at all) is the other failure mode: rebuild and restart once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.isRunning, self.recording == mine, self.buffersSinceStart == 0 else { return }
            Log.audio.error("no audio from the microphone; rebuilding the audio engine")
            self.macMicFailed = true
            self.stopInput()
            self.needsRebuild = true
            do { try self.startEngine() } catch {
                self.isRunning = false
                self.lostInput = true
                self.onDeviceChange?(false)
            }
        }
    }

    /// Listens with the Mac's own microphone if that's the one to use. False: use the engine and the system's choice.
    private func startMacMic() -> Bool {
        guard !macMicFailed, let id = InputDevices.preferred(useMacMic: useMacMic()) else { return false }
        do {
            macMic = try DeviceMic(device: id, prepare: { [self] in try prepareConverter(for: $0) }, onBuffer: { [weak self] in self?.process($0) })
            return true
        } catch {
            Log.audio.error("\(error.localizedDescription, privacy: .public); using the system's microphone")
            macMicFailed = true
            return false
        }
    }

    private func startEngine() throws {
        if needsRebuild { rebuildEngine() }
        do {
            try installTapAndStart()
        } catch {
            // A stale engine (after sleep, or a device that came and went) often fails here: rebuild once and retry.
            Log.audio.error("capture start failed (\(error.localizedDescription, privacy: .public)); rebuilding the audio engine")
            rebuildEngine()
            try installTapAndStart()
        }
        observeConfiguration()
    }

    /// Stops whichever microphone is in use, keeping what was recorded.
    private func stopInput() {
        if let macMic {
            macMic.stop()
            self.macMic = nil
        } else {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    /// A brand-new engine (old one torn down), re-observing configuration changes.
    private func rebuildEngine() {
        needsRebuild = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine = AVAudioEngine()
        converter = nil
        converterInputFormat = nil
        observeConfiguration()
    }

    private func observeConfiguration() {
        guard configObserver == nil else { return }
        // The engine stops itself when the input device or its format changes; restart on the new device.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.deviceChanged()
        }
    }

    /// UI tests: behave as if the input device just changed.
    func simulateDeviceChange() { deviceChanged() }

    private func deviceChanged() {
        guard isRunning else { return }
        guard macMic == nil else { return }   // headphones coming and going doesn't matter to the Mac's own microphone
        Log.audio.notice("input device changed; restarting capture")
        restarts += 1
        stopInput()
        do {
            if !startMacMic() { try installTapAndStart() }   // keeps what was recorded so far in the ring buffer
            onDeviceChange?(true)
        } catch {
            isRunning = false
            lostInput = true
            Log.audio.error("restart after device change failed: \(error.localizedDescription, privacy: .public)")
            onDeviceChange?(false)
        }
    }

    private func installTapAndStart() throws {
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        try prepareConverter(for: inFormat)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    private func prepareConverter(for inFormat: AVAudioFormat) throws {
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw AudioError.noInputDevice }
        guard converterInputFormat != inFormat else { return }
        converter = AVAudioConverter(from: inFormat, to: targetFormat)
        converterInputFormat = inFormat
    }

    /// Stops capture and returns everything recorded since `start()`.
    @discardableResult
    func stop() -> [Float] {
        guard isRunning || lostInput else { return [] }
        let mic = macMic != nil ? "built-in" : InputDevices.describe(InputDevices.defaultInput().flatMap(InputDevices.transport))
        if isRunning { stopInput() }
        isRunning = false
        lostInput = false
        let samples = lock.withLock { $0.snapshot() }
        lastHeld = ProcessInfo.processInfo.systemUptime - startedAt
        lastMissedStart = Self.missedStart(held: lastHeld, samples: samples, restarted: restarts > 0)
        Log.audio.notice("listened \(Int(self.lastHeld * 1000))ms, got \(samples.count / 16)ms, mic \(mic, privacy: .public), restarts \(self.restarts)\(self.lastMissedStart ? ", missed the start" : "", privacy: .public)")
        return samples
    }

    /// The microphone switched while you were talking and a good part of what you said never arrived
    /// (missing, or pure digital silence at the start): better to ask again than to answer half a sentence.
    static func missedStart(held: TimeInterval, samples: [Float], restarted: Bool) -> Bool {
        guard restarted, held > 0 else { return false }
        let silent = samples.prefix(while: { $0 == 0 }).count
        let got = Double(samples.count - silent) / sampleRate
        let lost = held - got
        return lost > 0.8 && lost > held * 0.3
    }

    /// Everything recorded since the last drain, keeping capture running (meeting notes).
    func drain() -> [Float] {
        lock.withLock { b in defer { b.reset() }; return b.snapshot() }
    }

    /// Current buffer contents without stopping (always-on mode).
    func peek() -> [Float] {
        lock.withLock { $0.snapshot() }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        buffersSinceStart &+= 1   // only compared with 0 (liveness), so a racy increment is fine
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let ptr = UnsafeBufferPointer(start: ch, count: Int(out.frameLength))
        lock.withLockUnchecked { $0.append(ptr) }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLevelTime >= 1.0 / 30.0, let onLevel {
            lastLevelTime = now
            // Map RMS to a perceptual 0…1 range.
            let level = min(1, VAD.rms(ptr) * 12)
            DispatchQueue.main.async { MainActor.assumeIsolated { onLevel(level) } }
        }
    }

    enum AudioError: LocalizedError {
        case noInputDevice
        var errorDescription: String? { "no microphone found" }
    }
}
