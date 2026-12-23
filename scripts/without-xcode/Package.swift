// swift-tools-version: 5.10
// Builds Sidekick with only Apple's Command Line Tools. build.sh copies this next to links to the sources and runs it
// there; the Xcode project (project.yml) is the main definition, so keep settings that matter in both.
import PackageDescription

let vendor = "\(Context.packageDirectory)/vendor"
let sparkle = "\(vendor)/Sparkle/Sparkle.xcframework/macos-arm64_x86_64"
let imports = ["-I", "\(vendor)/sherpa/include", "-F", sparkle]

let package = Package(
    name: "SidekickWithoutXcode",
    platforms: [.macOS("14.2")],
    dependencies: [.package(name: "GRDB", path: "vendor/GRDB"), .package(name: "NotchApps", path: "notchapps")],
    targets: [
        .target(name: "ArgmaxCore", path: "vendor/WhisperKit/Sources/ArgmaxCore"),
        .target(name: "WhisperKit", dependencies: ["ArgmaxCore"], path: "vendor/WhisperKit/Sources/WhisperKit"),
        // The app is a library so the tests can link it too; its `main` gets another name that launcher.c calls.
        .target(name: "Sidekick", dependencies: ["WhisperKit", .product(name: "GRDB", package: "GRDB"),
                                                  .product(name: "NotchApps", package: "NotchApps")], path: "app",
                exclude: ["Info.plist", "Sidekick.entitlements", "Resources"],
                swiftSettings: [.unsafeFlags(imports + ["-strict-concurrency=minimal",
                                                        "-Xfrontend", "-entry-point-function-name", "-Xfrontend", "Sidekick_main"])],
                linkerSettings: [.unsafeFlags(["-L", "\(vendor)/sherpa/lib", "-F", sparkle, "-framework", "Sparkle",
                                               "-lsherpa-onnx-c-api", "-lonnxruntime",
                                               "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "SidekickApp", dependencies: ["Sidekick"], path: "launcher"),
        // The Command Line Tools have no XCTest: a small stand-in runs the same test files.
        .target(name: "XCTest", path: "xctest"),
        .target(name: "SidekickTests", dependencies: ["Sidekick", "XCTest", .product(name: "NotchApps", package: "NotchApps")], path: "tests", swiftSettings: [.unsafeFlags(imports)]),
        .executableTarget(name: "RunTests", dependencies: ["SidekickTests", "XCTest"], path: "runner", swiftSettings: [.unsafeFlags(imports)]),
    ]
)
