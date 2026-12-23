import CoreMedia
import CoreVideo
import DropyCore
import Foundation
import QuartzCore
import ScreenCaptureKit

/// Host time helpers. ScreenCaptureKit's `displayTime` and `mach_absolute_time`
/// share the mach clock; Core Animation's media time is checked against it at runtime.
enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func milliseconds(fromMach value: UInt64) -> Double {
        Double(value) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
    }

    static func nowMilliseconds() -> Double { milliseconds(fromMach: mach_absolute_time()) }

    /// Core Animation media time minus converted mach time, taking the tightest of
    /// several paired reads.
    static func coreAnimationOffsetMilliseconds() -> Double {
        (0..<5).map { _ -> Double in
            let before = nowMilliseconds()
            let media = CACurrentMediaTime() * 1_000
            let after = nowMilliseconds()
            return media - (before + after) / 2
        }.min { abs($0) < abs($1) } ?? .infinity
    }
}

struct CaptureCounts {
    var statuses: [String: Int]
    var presented: Int
    var unchanged: Int

    /// Differences from an earlier snapshot, as a log-safe string.
    func delta(since earlier: CaptureCounts) -> String {
        let keys = Set(statuses.keys).union(earlier.statuses.keys).sorted()
        let status = keys.map { "\($0)=+\((statuses[$0] ?? 0) - (earlier.statuses[$0] ?? 0))" }
            .joined(separator: ",")
        return "[\(status)] presented=+\(presented - earlier.presented) unchanged=+\(unchanged - earlier.unchanged)"
    }
}

/// The time Dropy last sent input to a source, for the latency trace. Written by the
/// input router on the main thread, read on the capture queue.
final class LatencyMarks: @unchecked Sendable {
    static let shared = LatencyMarks()
    private let lock = NSLock()
    private var lastInput: Double?

    func markInput() { lock.withLock { lastInput = HostClock.nowMilliseconds() } }
    var latestInput: Double? { lock.withLock { lastInput } }
}

/// Carries one complete frame's timestamps from the capture callback to presentation.
final class FrameStamp: @unchecked Sendable {
    let displayMilliseconds: Double?
    let callbackMilliseconds: Double
    let recorder: CaptureMetricsRecorder
    private let outcomeLock = NSLock()
    private var finalOutcome = false
    /// Stage times, only with `SIDEKICK_NOTCH_DEBUG_FRAME_TRACE=1`; logged at the final outcome.
    private var trace: FrameTrace?

    /// Tracing is a development measurement: off unless explicitly requested.
    static let tracing = ProcessInfo.processInfo.environment["SIDEKICK_NOTCH_DEBUG_FRAME_TRACE"] == "1"

    init(displayMilliseconds: Double?, callbackMilliseconds: Double, recorder: CaptureMetricsRecorder) {
        self.displayMilliseconds = displayMilliseconds
        self.callbackMilliseconds = callbackMilliseconds
        self.recorder = recorder
        if Self.tracing {
            var trace = FrameTrace(display: displayMilliseconds, callback: callbackMilliseconds)
            trace.input = LatencyMarks.shared.latestInput
            self.trace = trace
        }
    }

    /// Records a stage time on the trace, if tracing.
    func mark(_ update: (inout FrameTrace, Double) -> Void) {
        guard Self.tracing else { return }
        let now = HostClock.nowMilliseconds()
        outcomeLock.withLock { if trace != nil { update(&trace!, now) } }
    }

    /// A draw of this frame was committed; returns its index for the presentation result.
    func beginDraw() -> Int? {
        guard Self.tracing else { return nil }
        let now = HostClock.nowMilliseconds()
        return outcomeLock.withLock {
            trace?.draws.append(.init(committed: now, presented: nil))
            return trace.map { $0.draws.count - 1 }
        }
    }

    func finishDraw(_ index: Int?, presented: Double?) {
        guard let index else { return }
        outcomeLock.withLock {
            guard let count = trace?.draws.count, index < count else { return }
            trace?.draws[index].presented = presented
        }
    }

    /// A frame can retry several drawables but has only one final outcome.
    func claimFinalOutcome() -> Bool {
        let (claimed, line): (Bool, String?) = outcomeLock.withLock {
            guard !finalOutcome else { return (false, nil) }
            finalOutcome = true
            return (true, trace?.logLine)
        }
        if let line { NSLog("notch apps: frame trace: %@", line) }
        return claimed
    }
}

/// Thread-safe per-stream metrics. The capture queue, the main thread and Metal's
/// presentation callbacks all report here; the summary is logged once at stop.
final class CaptureMetricsRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var metrics: CaptureSessionMetrics
    private let requestedAt: Double
    private var startedAt: Double?
    private var finished = false

    init(windowID: UInt32, requestedAt: Double) {
        metrics = CaptureSessionMetrics(windowID: windowID)
        metrics.presentClockOffsetMilliseconds = HostClock.coreAnimationOffsetMilliseconds()
        self.requestedAt = requestedAt
    }

    func startReturned() {
        let now = HostClock.nowMilliseconds()
        lock.withLock {
            startedAt = now
            metrics.startMilliseconds = now - requestedAt
        }
    }

    /// Records a frame's status; returns a stamp for complete frames with an image.
    func recordFrame(_ sampleBuffer: CMSampleBuffer, image: CVPixelBuffer?) -> FrameStamp? {
        let callback = HostClock.nowMilliseconds()
        let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]])?.first
        let status = (info?[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:))
        let display = (info?[.displayTime] as? UInt64).map(HostClock.milliseconds(fromMach:))
        return lock.withLock {
            metrics.recordStatus(status.map(Self.name) ?? "unknown")
            guard status == .complete, let image else { return nil }
            if metrics.firstFrameMilliseconds == nil {
                metrics.firstFrameMilliseconds = callback - requestedAt
                metrics.width = CVPixelBufferGetWidth(image)
                metrics.height = CVPixelBufferGetHeight(image)
                metrics.pixelFormat = fourCharacterCode(CVPixelBufferGetPixelFormatType(image))
            }
            if let display { metrics.recordCaptureToCallback(callback - display) }
            return FrameStamp(displayMilliseconds: display, callbackMilliseconds: callback,
                              recorder: self)
        }
    }

    func recordMailboxDrop() { lock.withLock { metrics.mailboxDrops += 1 } }

    func recordUnchanged() { lock.withLock { metrics.unchanged += 1 } }

    /// Running totals for experiments that compare before and after an action.
    func counts() -> CaptureCounts {
        lock.withLock {
            CaptureCounts(statuses: metrics.statusCounts, presented: metrics.presented,
                          unchanged: metrics.unchanged)
        }
    }

    /// Raw timing evidence, fetched only by an explicitly enabled benchmark session.
    func benchmarkSnapshot() -> [String: Any] {
        lock.withLock {
            ["presented": metrics.presented, "statuses": metrics.statusCounts,
             "mailboxDrops": metrics.mailboxDrops, "notPresented": metrics.notPresented,
             "frameAgeMs": metrics.frameAge, "callbackToPresentMs": metrics.callbackToPresent,
             "captureToCallbackMs": metrics.captureToCallback,
             "clockOffsetMs": metrics.presentClockOffsetMilliseconds,
             "sampleLimit": CaptureSessionMetrics.sampleLimit]
        }
    }

    func recordRateChange(idle: Bool) {
        lock.withLock {
            if idle { metrics.idleRateSwitches += 1 } else { metrics.fullRateSwitches += 1 }
        }
    }

    /// `presentedTime` is Core Animation media time in seconds, or zero when the
    /// compositor never showed the drawable.
    func recordPresented(_ stamp: FrameStamp, presentedTime: CFTimeInterval, draw: Int? = nil) {
        lock.withLock {
            guard presentedTime > 0 else {
                metrics.drawableMisses += 1
                return
            }
            let presented = presentedTime * 1_000 - metrics.presentClockOffsetMilliseconds
            stamp.finishDraw(draw, presented: presented)
            guard stamp.claimFinalOutcome() else { return }
            metrics.recordPresented(
                callbackToPresent: presented - stamp.callbackMilliseconds,
                frameAge: stamp.displayMilliseconds.map { presented - $0 })
        }
    }

    func recordNotPresented(_ stamp: FrameStamp) {
        lock.withLock {
            if stamp.claimFinalOutcome() { metrics.notPresented += 1 }
        }
    }

    /// Logs the summary once. Later calls, e.g. a second stop path, are ignored.
    func finish(reason: String) {
        let line: String? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let duration = (HostClock.nowMilliseconds() - (startedAt ?? requestedAt)) / 1_000
            return metrics.summary(durationSeconds: duration, stopReason: reason)
        }
        if let line { NSLog("notch apps: capture metrics: %@", line) }
    }

    private static func name(_ status: SCFrameStatus) -> String {
        switch status {
        case .complete: "complete"
        case .idle: "idle"
        case .blank: "blank"
        case .suspended: "suspended"
        case .started: "started"
        case .stopped: "stopped"
        @unknown default: "other"
        }
    }
}
