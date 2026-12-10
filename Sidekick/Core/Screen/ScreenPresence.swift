import AppKit

/// Is the Mac pointer hidden right now — by any app?
/// Video players hide it while a video plays: native apps through the window server ("hide until the mouse
/// moves"), web players with CSS `cursor: none`, which swaps in a fully transparent cursor image. We check both.
@MainActor
enum PointerVisibility {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CursorIsVisible = @convention(c) (Int32) -> Bool

    /// WindowServer's own flag (SkyLight). Looked up at runtime, so a missing symbol just disables this check.
    private static let windowServerCheck: (() -> Bool)? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let main = dlsym(h, "SLSMainConnectionID"), let vis = dlsym(h, "SLSCursorIsVisible") else { return nil }
        let connection = unsafeBitCast(main, to: MainConnection.self)()
        let isVisible = unsafeBitCast(vis, to: CursorIsVisible.self)
        return { isVisible(connection) }
    }()

    static func isHidden() -> Bool {
        if let check = windowServerCheck, !check() { return true }
        guard let cursor = NSCursor.currentSystem else { return false }
        return isTransparent(cursor.image)
    }

    /// True when no pixel of the image has any alpha (a `cursor: none` cursor).
    static func isTransparent(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        let w = min(cg.width, 128), h = min(cg.height, 128)
        guard w > 0, h > 0 else { return true }
        var alpha = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &alpha, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return !alpha.contains { $0 > 8 }
    }
}

/// Is an app in native full screen (a video, a game) on this screen?
/// A full-screen Space has no Dock window and one app window covering the whole screen below the menu bar.
@MainActor
enum FullscreenDetector {
    struct WindowInfo: Equatable {
        var owner: String
        var pid: pid_t
        var layer: Int
        var bounds: CGRect   // CoreGraphics coordinates (top-left origin of the primary display)
    }

    static func isFullscreen(on screen: NSScreen) -> Bool {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let windows = raw.compactMap { d -> WindowInfo? in
            guard let layer = d[kCGWindowLayer as String] as? Int,
                  let b = d[kCGWindowBounds as String] as? [String: Double],
                  let pid = d[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            return WindowInfo(owner: d[kCGWindowOwnerName as String] as? String ?? "", pid: pid, layer: layer,
                              bounds: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0))
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        return isFullscreen(windows, screen: cgRect(screen.frame, primaryHeight: primaryHeight),
                            menuBar: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness),
                            ownPID: ProcessInfo.processInfo.processIdentifier)
    }

    /// Pure rule (tested): no Dock window on the screen, and an app window spans it edge to edge.
    nonisolated static func isFullscreen(_ windows: [WindowInfo], screen: CGRect, menuBar: CGFloat, ownPID: pid_t) -> Bool {
        let dockHere = windows.contains { $0.owner == "Dock" && $0.layer == 20 && $0.bounds.intersects(screen) }
        guard !dockHere else { return false }
        return windows.contains { w in
            w.layer == 0 && w.pid != ownPID
                && w.bounds.minX <= screen.minX + 1 && w.bounds.maxX >= screen.maxX - 1
                && w.bounds.maxY >= screen.maxY - 1 && w.bounds.height >= screen.height - menuBar - 2
        }
    }

    nonisolated static func cgRect(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}
