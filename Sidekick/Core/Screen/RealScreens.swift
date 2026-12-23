import AppKit
import NotchApps

/// The screens you can see. While an app from another desktop is open in the notch there is one more, hidden, display;
/// use these instead of `NSScreen.screens` and `NSScreen.main` so nothing is drawn on it or captured from it.
/// (`NSScreen.screens[0]` is fine for converting coordinates: the hidden display is never the primary one.)
extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    var isReal: Bool { displayID.map { !HiddenScreens.contains($0) } ?? true }

    static var real: [NSScreen] { screens.filter(\.isReal) }

    /// The screen with the notch, or else the one you're typing on.
    static var notched: NSScreen { real.first { $0.safeAreaInsets.top > 0 } ?? focused }

    /// The screen you're typing on. When that is the hidden one, its window is showing in the notch.
    static var focused: NSScreen {
        if let main, main.isReal { return main }
        return real.first { $0.safeAreaInsets.top > 0 } ?? real.first ?? screens[0]
    }

    /// The screen a point (AppKit coordinates) is on.
    static func real(at p: CGPoint) -> NSScreen? { real.first { NSMouseInRect(p, $0.frame, false) } }

    /// Where you see the pointer (AppKit coordinates). `NSEvent.mouseLocation` is on the hidden display while an app is
    /// used over a full-screen one.
    static var pointer: CGPoint {
        let p = NSEvent.mouseLocation
        guard let d = HiddenScreens.pointerOffset else { return p }
        return CGPoint(x: p.x - d.dx, y: p.y + d.dy)
    }

    /// What the real screens look like, to tell a real change from the hidden display coming or going.
    static var realLayout: [ScreenLayout] {
        real.map { ScreenLayout(id: $0.displayID ?? 0, frame: $0.frame, visible: $0.visibleFrame, scale: $0.backingScaleFactor,
                                top: $0.safeAreaInsets.top) }
    }
}

struct ScreenLayout: Equatable {
    var id: CGDirectDisplayID
    var frame: CGRect
    var visible: CGRect
    var scale: CGFloat
    var top: CGFloat
}
