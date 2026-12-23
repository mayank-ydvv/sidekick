import XCTest
@testable import NotchApps

final class WindowSizesTests: XCTestCase {
    /// An empty store of its own, so tests never touch the real one.
    private func emptyDefaults(_ name: String) -> UserDefaults {
        let suite = "WindowSizesTests." + name
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    func testRemembersWhatAnAppReallyTakes() {
        let defaults = emptyDefaults("remember")
        let asked = CGSize(width: 884, height: 499), real = CGSize(width: 980, height: 600)
        XCTAssertNil(WindowSizes.real(for: "com.example.a", asked: asked, in: defaults))
        WindowSizes.remember(real, for: "com.example.a", asked: asked, in: defaults)
        XCTAssertEqual(WindowSizes.real(for: "com.example.a", asked: asked, in: defaults), real)
        // Rounding is no difference, another app or another size is.
        XCTAssertEqual(WindowSizes.real(for: "com.example.a", asked: CGSize(width: 884.4, height: 499), in: defaults), real)
        XCTAssertNil(WindowSizes.real(for: "com.example.b", asked: asked, in: defaults))
        XCTAssertNil(WindowSizes.real(for: "com.example.a", asked: CGSize(width: 1100, height: 700), in: defaults))
    }

    func testIgnoresDamagedEntries() {
        let defaults = emptyDefaults("damaged")
        defaults.set(["com.example.a": [884.0, 499.0, 0.0, 600.0], "com.example.b": "x"], forKey: WindowSizes.key)
        XCTAssertNil(WindowSizes.real(for: "com.example.a", asked: CGSize(width: 884, height: 499), in: defaults))
        XCTAssertNil(WindowSizes.real(for: "com.example.b", asked: CGSize(width: 884, height: 499), in: defaults))
    }
}
