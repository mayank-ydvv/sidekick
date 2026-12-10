import AppKit
import XCTest
@testable import Sidekick

@MainActor
final class ScreenPresenceTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    private let dock = FullscreenDetector.WindowInfo(owner: "Dock", pid: 10, layer: 20, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956))
    private func app(_ r: CGRect, pid: pid_t = 50) -> FullscreenDetector.WindowInfo {
        .init(owner: "Video", pid: pid, layer: 0, bounds: r)
    }

    func testFullscreenVideoBelowTheNotch() {
        let w = app(CGRect(x: 0, y: 33, width: 1470, height: 923))
        XCTAssertTrue(FullscreenDetector.isFullscreen([w], screen: screen, menuBar: 32, ownPID: 1))
    }

    func testFullscreenBehindTheNotch() {
        let w = app(CGRect(x: 0, y: 0, width: 1470, height: 956))
        XCTAssertTrue(FullscreenDetector.isFullscreen([w], screen: screen, menuBar: 32, ownPID: 1))
    }

    func testDockPresentMeansNormalSpaceEvenWithBigWindow() {
        let w = app(CGRect(x: 0, y: 33, width: 1470, height: 923))
        XCTAssertFalse(FullscreenDetector.isFullscreen([dock, w], screen: screen, menuBar: 32, ownPID: 1))
    }

    func testSmallWindowIsNotFullscreen() {
        let w = app(CGRect(x: 100, y: 100, width: 800, height: 600))
        XCTAssertFalse(FullscreenDetector.isFullscreen([w], screen: screen, menuBar: 32, ownPID: 1))
    }

    func testOwnWindowsAndOtherScreensDontCount() {
        let own = app(CGRect(x: 0, y: 33, width: 1470, height: 923), pid: 1)
        XCTAssertFalse(FullscreenDetector.isFullscreen([own], screen: screen, menuBar: 32, ownPID: 1))
        // Dock on another display doesn't make this one "normal".
        let otherDock = FullscreenDetector.WindowInfo(owner: "Dock", pid: 10, layer: 20, bounds: CGRect(x: 1470, y: 0, width: 1920, height: 1080))
        let w = app(CGRect(x: 0, y: 33, width: 1470, height: 923))
        XCTAssertTrue(FullscreenDetector.isFullscreen([otherDock, w], screen: screen, menuBar: 32, ownPID: 1))
    }

    func testCGRectFlipsToTopLeftOrigin() {
        let r = FullscreenDetector.cgRect(CGRect(x: 1470, y: 100, width: 1920, height: 1080), primaryHeight: 956)
        XCTAssertEqual(r, CGRect(x: 1470, y: -224, width: 1920, height: 1080))
    }

    func testTransparentCursorImageCountsAsHidden() {
        XCTAssertTrue(PointerVisibility.isTransparent(NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }))
        XCTAssertFalse(PointerVisibility.isTransparent(NSCursor.arrow.image))
        let dot = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.setFill(); NSRect(x: 7, y: 7, width: 2, height: 2).fill(); return true
        }
        XCTAssertFalse(PointerVisibility.isTransparent(dot))
    }
}

final class GeminiKeyCheckTests: XCTestCase {
    func testOnlyKeyRejectionsRefuseTheKey() {
        XCTAssertFalse(GeminiError.couldNotCheck(GeminiError.http(400, "API key not valid")))
        XCTAssertFalse(GeminiError.couldNotCheck(GeminiError.http(403, "forbidden")))
        XCTAssertTrue(GeminiError.couldNotCheck(GeminiError.http(429, "quota")))
        XCTAssertTrue(GeminiError.couldNotCheck(GeminiError.http(503, "busy")))
        XCTAssertTrue(GeminiError.couldNotCheck(URLError(.notConnectedToInternet)))
        XCTAssertFalse(GeminiError.couldNotCheck(GeminiError.badResponse))
    }
}
