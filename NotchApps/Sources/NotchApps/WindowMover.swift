import AppKit
import DropyCore

/// Moves another app's window without holding up Sidekick. Accessibility calls wait until the other app answers, which
/// a busy one can take seconds for. On the main thread that froze the animation, and key presses with it.
enum WindowMover {
    /// One at a time and in order, so two moves of a window can't mix.
    private static let queue = DispatchQueue(label: "notch-apps.window-mover", qos: .userInteractive)

    private struct Window: @unchecked Sendable { let element: AXUIElement }

    static func find(_ identity: WindowIdentity) async throws -> WindowPlacer.Lookup {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try WindowPlacer.find(identity) }) }
        }
    }

    /// Makes the window its app's front window and, with `frontmost`, the app the front one.
    static func raise(_ element: AXUIElement, frontmost pid: pid_t? = nil) async {
        await run(element) { window in
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            // As an Accessibility client Sidekick can set the app frontmost directly. macOS 14's cooperative
            // activation otherwise only honours a request the active app yields to.
            if let pid {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
        }
    }

    /// Not on the queue: a window must not wait for another app that is slow to come forward.
    static func makeFrontmost(_ pid: pid_t) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInteractive).async {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                done.resume()
            }
        }
    }

    /// Someone waiting for a window to be gone from `origin`.
    struct Leaving: Sendable {
        let windowID: UInt32
        let origin: CGPoint
        let left: @MainActor @Sendable () -> Void
    }

    /// Returns once the window server shows the window somewhere else, or after a moment. An app says it moved its window
    /// a little before that's on screen.
    static func left(_ origin: CGPoint, windowID: UInt32) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { waitUntilGone(windowID, from: origin); done.resume() }
        }
    }

    private static func waitUntilGone(_ windowID: UInt32, from origin: CGPoint) {
        for _ in 0..<30 {
            guard let now = WindowPlacer.windowServerInfo(windowID)?.bounds.origin,
                  abs(now.x - origin.x) < 1, abs(now.y - origin.y) < 1 else { return }
            usleep(2_000)
        }
    }

    /// Moves and resizes the window, telling `leaving` as soon as it's gone from its old place. Returns where it really went (apps can refuse a size, and macOS keeps windows
    /// below the menu bar), or nil when the app didn't say.
    static func move(_ element: AXUIElement, to frame: CGRect, leaving: Leaving? = nil) async -> CGRect? {
        await run(element) { window in
            let size = try? WindowPlacer.sizeValue(window, kAXSizeAttribute)
            try? WindowPlacer.setPosition(frame.origin, of: window)
            if let leaving {
                // A window whose own place is right here doesn't go anywhere: it's simply uncovered.
                let stays = abs(frame.minX - leaving.origin.x) < 1 && abs(frame.minY - leaving.origin.y) < 1
                if !stays { waitUntilGone(leaving.windowID, from: leaving.origin) }
                Task { @MainActor in leaving.left() }
            }
            // Each can be held back by the other, so the position is set again after the size. A window that already has
            // the size isn't asked: one with a fixed size answers that with an error.
            if !(size.map { same($0, frame.size) } ?? false) {
                try? WindowPlacer.setSize(frame.size, of: window)
                try? WindowPlacer.setPosition(frame.origin, of: window)
            }
            var seen = Self.frame(of: window)
            if seen != frame {
                // Some apps apply a new size a moment later.
                Thread.sleep(forTimeInterval: 0.04)
                seen = Self.frame(of: window)
                if let now = seen, now.origin != frame.origin {
                    try? WindowPlacer.setPosition(frame.origin, of: window)
                    seen = Self.frame(of: window)
                }
            }
            return seen
        }
    }

    static func state(of element: AXUIElement, identity: WindowIdentity) async -> WindowPlacementState? {
        await run(element) { try? WindowPlacer.readState($0, identity: identity) }
    }

    /// Waits for a move that is under way. For quitting, which has to know where the window is.
    static func finish() { queue.sync {} }

    static func same(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1 }

    private static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = try? WindowPlacer.pointValue(window, kAXPositionAttribute),
              let size = try? WindowPlacer.sizeValue(window, kAXSizeAttribute) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func run<T: Sendable>(_ element: AXUIElement, _ work: @escaping @Sendable (AXUIElement) -> T) async -> T {
        let window = Window(element: element)
        return await withCheckedContinuation { done in
            queue.async { done.resume(returning: work(window.element)) }
        }
    }
}
