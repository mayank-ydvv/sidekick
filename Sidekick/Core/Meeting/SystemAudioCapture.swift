import CoreMedia
import Foundation
import os
import NotchApps
import ScreenCaptureKit

/// The Mac's sound output (the other people on a call), as 16 kHz mono Float32. Uses ScreenCaptureKit, so it's
/// covered by the screen recording permission Sidekick already has. Sidekick's own voice is left out.
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "sidekick.system-audio")
    private let buffer = OSAllocatedUnfairLock(initialState: [Float]())
    /// Never hold more than this (a stalled reader must not grow memory forever): 3 minutes.
    static let maxSamples = Int(AudioCapture.sampleRate * 180)

    var isRunning: Bool { stream != nil }

    func start() async throws {
        guard stream == nil else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { !HiddenScreens.contains($0.displayID) }) else { throw ScreenCapturer.CaptureError.noDisplay }
        let filter = ScreenCapturer.filterExcludingSidekick(display: display, content: content)
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(AudioCapture.sampleRate)
        config.channelCount = 1
        // Video is required but unused: keep it tiny and slow.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        buffer.withLock { $0.removeAll() }
        stream = s
    }

    func stop() async {
        guard let s = stream else { return }
        stream = nil
        try? await s.stopCapture()
    }

    /// Everything captured since the last drain.
    func drain() -> [Float] {
        buffer.withLock { b in defer { b.removeAll(keepingCapacity: true) }; return b }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid, let samples = Self.floats(sb), !samples.isEmpty else { return }
        buffer.withLock { b in
            b.append(contentsOf: samples)
            if b.count > Self.maxSamples { b.removeFirst(b.count - Self.maxSamples) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.audio.error("system audio stopped: \(error.localizedDescription, privacy: .public)")
        self.stream = nil
    }

    /// First channel of a Float32 PCM sample buffer.
    private static func floats(_ sb: CMSampleBuffer) -> [Float]? {
        var out: [Float]?
        try? sb.withAudioBufferList { list, _ in
            guard let first = list.first, let data = first.mData else { return }
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            out = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
        }
        return out
    }
}
