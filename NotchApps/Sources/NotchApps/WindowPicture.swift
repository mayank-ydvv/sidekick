import AppKit
import ScreenCaptureKit

/// One picture of the window in the notch, taken as it closes, so what folds into the notch is the app and not a black
/// block. It exists only while the overlay closes: nothing is saved or sent. macOS needs the window's own listing for
/// it, which takes a moment, so that's looked up while the window is in use.
@MainActor
final class WindowPicture {
    private var source: (windowID: UInt32, filter: SCContentFilter)?
    private var lookup: Task<Void, Never>?

    func prepare(_ windowID: UInt32) {
        guard source?.windowID != windowID else { return }
        forget()
        guard CGPreflightScreenCaptureAccess() else { return }
        lookup = Task { [weak self] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  !Task.isCancelled, let window = content.windows.first(where: { $0.windowID == windowID }) else { return }
            self?.source = (windowID, SCContentFilter(desktopIndependentWindow: window))
        }
    }

    func forget() {
        lookup?.cancel()
        lookup = nil
        source = nil
    }

    /// Nil when it isn't there within `limit` seconds: a late picture is worse than none.
    func take(_ windowID: UInt32, size: CGSize, scale: CGFloat, limit: TimeInterval) async -> CGImage? {
        guard let source, source.windowID == windowID else { return nil }
        let settings = SCStreamConfiguration()
        settings.width = Int(size.width * scale)
        settings.height = Int(size.height * scale)
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        let answer = Answer()
        return await withCheckedContinuation { done in
            answer.done = done
            Task {
                let image = try? await SCScreenshotManager.captureImage(contentFilter: source.filter, configuration: settings)
                answer.give(image)
            }
            Task {
                try? await Task.sleep(for: .seconds(limit))
                answer.give(nil)
            }
        }
    }

    /// The first of the picture and the time limit counts.
    @MainActor
    private final class Answer {
        var done: CheckedContinuation<CGImage?, Never>?
        func give(_ image: CGImage?) {
            done?.resume(returning: image)
            done = nil
        }
    }
}
