import AppKit
import CoreImage
import NotchApps
import ScreenCaptureKit

/// Films the notch while an app in it closes, for `-appsProbeStep away`: small pictures named by how many milliseconds
/// after the close they were drawn, so a flash or a pause can be seen. For test windows only: it films whatever is there.
final class AppsProbeFilm: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [(at: CFTimeInterval, image: CGImage)] = []
    private var stream: SCStream?
    private let context = CIContext()

    /// `area` is in points from the screen's top left corner.
    func start(area: CGRect, shrink: CGFloat = 2) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { !HiddenScreens.contains($0.displayID) }) else { return }
        let c = SCStreamConfiguration()
        c.sourceRect = area
        c.width = Int(area.width / shrink)
        c.height = Int(area.height / shrink)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        c.showsCursor = false
        c.queueDepth = 8
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: c, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "film"))
        try await s.startCapture()
        stream = s
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let pixels = buffer.imageBuffer else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        // When it was on screen, not when it reached us.
        let shown = (info?[.displayTime] as? UInt64).map { CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits($0)) } ?? CACurrentMediaTime()
        let image = CIImage(cvPixelBuffer: pixels)
        guard let picture = context.createCGImage(image, from: image.extent) else { return }
        lock.withLock { frames.append((shown, picture)) }
    }

    /// Stops and saves what was filmed from just before `start` on. Returns how many pictures.
    func save(since start: CFTimeInterval, to folder: URL) async -> Int {
        try? await stream?.stopCapture()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = lock.withLock { frames }
        // The last picture before the close too: that's what was there.
        let first = all.lastIndex { $0.at < start } ?? 0
        for f in all[first...] {
            let name = String(format: "%04d.png", max(Int((f.at - start) * 1000), 0))
            try? NSBitmapImageRep(cgImage: f.image).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
        return all.count - first
    }
}
