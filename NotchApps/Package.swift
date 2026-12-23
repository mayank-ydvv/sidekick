// swift-tools-version: 6.0
// Apps in the notch: opens another app's real window under the notch and puts it back afterwards.
// Based on Dropy (MIT, see LICENSE and README.md). Kept apart from the app so the two can't get tangled up.
import PackageDescription

// The same language mode as the app, always. For every system call with a completion handler, Swift 6 mode generates
// a helper with the same name as Swift 5 mode's but a different layout; with both in one program the linker keeps
// just one of them, and the other module crashes when it's called.
let mode: [SwiftSetting] = [.swiftLanguageMode(.v5), .enableUpcomingFeature("IsolatedDefaultValues")]

let package = Package(
    name: "NotchApps",
    platforms: [.macOS("14.2")],
    products: [.library(name: "NotchApps", targets: ["NotchApps", "DropyCore"])],
    targets: [
        // Rules and geometry, without any windows (unit-tested).
        .target(name: "DropyCore", swiftSettings: mode),
        // CoreGraphics' private virtual-display classes, for the hidden screen.
        .target(name: "DropyStageShim", linkerSettings: [.linkedFramework("CoreGraphics")]),
        .target(name: "NotchApps", dependencies: ["DropyCore", "DropyStageShim"], swiftSettings: mode),
    ]
)
