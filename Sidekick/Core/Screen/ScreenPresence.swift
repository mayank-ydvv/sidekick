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
/// Asks the window server what kind of Space each display is showing: a full-screen Space is type 4, a normal
/// desktop type 0. (Guessing from window sizes and the Dock's window broke with an auto-hiding Dock and a
/// maximised window.)
@MainActor
enum FullscreenDetector {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let copySpaces: (() -> [[String: Any]])? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let main = dlsym(h, "SLSMainConnectionID"), let copy = dlsym(h, "SLSCopyManagedDisplaySpaces") else { return nil }
        let connection = unsafeBitCast(main, to: MainConnection.self)()
        let fn = unsafeBitCast(copy, to: CopySpaces.self)
        return { (fn(connection)?.takeRetainedValue() as? [[String: Any]]) ?? [] }
    }()

    nonisolated static let fullscreenSpaceType = 4

    static func isFullscreen(on screen: NSScreen) -> Bool {
        guard let copySpaces,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue(),
              let id = CFUUIDCreateString(nil, uuid) as String? else { return false }
        return isFullscreen(copySpaces(), displayID: id)
    }

    /// Pure rule (tested). With "Displays have separate Spaces" off there is one entry, called "Main".
    nonisolated static func isFullscreen(_ displays: [[String: Any]], displayID: String) -> Bool {
        let entry = displays.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(displayID) == .orderedSame }
            ?? displays.first { ($0["Display Identifier"] as? String) == "Main" }
        guard let current = entry?["Current Space"] as? [String: Any] else { return false }
        return (current["type"] as? Int) == fullscreenSpaceType
    }
}
