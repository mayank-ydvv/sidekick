import CoreGraphics
import os

/// Which displays are Sidekick's own hidden one. macOS lists it like any other display, so everything that asks
/// "which screens are there" has to leave it out. Usable from any thread.
public enum HiddenScreens {
    /// The identity given to it in DropyStageShim.m.
    static let vendor: UInt32 = 0xD70E
    static let model: UInt32 = 0x5747

    private static let created = OSAllocatedUnfairLock(initialState: Set<CGDirectDisplayID>())

    private static let handedOver = OSAllocatedUnfairLock<CGVector?>(initialState: nil)

    /// While an app is used over a full-screen one, the real pointer is on the hidden screen. This is how far (points,
    /// y down) from where the person sees it; nil the rest of the time.
    public internal(set) static var pointerOffset: CGVector? {
        get { handedOver.withLock { $0 } }
        set { handedOver.withLock { $0 = newValue } }
    }

    static func add(_ id: CGDirectDisplayID) { created.withLock { _ = $0.insert(id) } }

    /// Also true for one that is just going away, or that another copy of Sidekick made.
    public static func contains(_ id: CGDirectDisplayID) -> Bool {
        created.withLock { $0.contains(id) } || (CGDisplayVendorNumber(id) == vendor && CGDisplayModelNumber(id) == model)
    }
}
