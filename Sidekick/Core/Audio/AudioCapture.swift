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
        if needsRebuild { rebuildEngine() }
        buffersSinceStart = 0
        do {
            try installTapAndStart()
        } catch {
            // A stale engine (after sleep, or a device that came and went) often fails here: rebuild once and retry.
            Log.audio.error("capture start failed (\(error.localizedDescription, privacy: .public)); rebuilding the audio engine")
            rebuildEngine()
            try installTapAndStart()
        }
        isRunning = true
        observeConfiguration()
        // Running but deaf (no buffers at all) is the other failure mode: rebuild and restart once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.isRunning, self.buffersSinceStart == 0 else { return }
            Log.audio.error("no audio from the microphone; rebuilding the audio engine")
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.rebuildEngine()
            do { try self.installTapAndStart() } catch {
                self.isRunning = false
                self.onDeviceChange?(false)
            }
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
        Log.audio.notice("input device changed; restarting capture")
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try installTapAndStart()   // keeps what was recorded so far in the ring buffer
            onDeviceChange?(true)
        } catch {
            isRunning = false
            Log.audio.error("restart after device change failed: \(error.localizedDescription, privacy: .public)")
            onDeviceChange?(false)
        }
    }

    private func installTapAndStart() throws {
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw AudioError.noInputDevice
        }
        if converterInputFormat != inFormat {
            converter = AVAudioConverter(from: inFormat, to: targetFormat)
            converterInputFormat = inFormat
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops capture and returns everything recorded since `start()`.
    @discardableResult
    func stop() -> [Float] {
        guard isRunning else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        return lock.withLock { $0.snapshot() }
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
