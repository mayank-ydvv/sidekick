import AppKit
import XCTest
@testable import Sidekick

@MainActor
final class ScreenPresenceTests: XCTestCase {
    private func display(_ id: String, type: Int) -> [String: Any] {
        ["Display Identifier": id, "Current Space": ["type": type, "id64": 3]]
    }

    func testFullscreenSpaceOnThisDisplay() {
        XCTAssertTrue(FullscreenDetector.isFullscreen([display("ABC-1", type: 4)], displayID: "abc-1"))
    }

    func testNormalDesktopIsNotFullscreenEvenWithAMaximisedWindow() {
        XCTAssertFalse(FullscreenDetector.isFullscreen([display("ABC-1", type: 0)], displayID: "ABC-1"))
    }

    func testOtherDisplaysFullscreenDoesntCount() {
        let spaces = [display("EXT-2", type: 4), display("ABC-1", type: 0)]
        XCTAssertFalse(FullscreenDetector.isFullscreen(spaces, displayID: "ABC-1"))
        XCTAssertTrue(FullscreenDetector.isFullscreen(spaces, displayID: "EXT-2"))
    }

    func testSharedSpacesUseTheMainEntry() {
        XCTAssertTrue(FullscreenDetector.isFullscreen([display("Main", type: 4)], displayID: "ABC-1"))
        XCTAssertFalse(FullscreenDetector.isFullscreen([], displayID: "ABC-1"))
    }

    func testNotchHidesOnlyForAFullScreenVideo() {
        func hides(_ space: Bool, _ front: String?, _ media: String?, playing: Bool = true, hidden: Bool = false) -> Bool {
            NotchController.hidesForVideo(fullscreenSpace: space, frontApp: front, mediaApp: media, playing: playing, hiddenNow: hidden)
        }
        // A video playing full screen in the browser or a player app: hidden.
        XCTAssertTrue(hides(true, "com.google.Chrome", "com.google.Chrome"))
        XCTAssertTrue(hides(true, "com.apple.TV", "com.apple.tv"))
        XCTAssertTrue(hides(true, "com.google.Chrome", "com.google.Chrome.helper"))
        // A chat app full screen (nothing playing, or music from another app): the notch stays.
        XCTAssertFalse(hides(true, "net.whatsapp.WhatsApp", nil))
        XCTAssertFalse(hides(true, "net.whatsapp.WhatsApp", "com.spotify.client"))
        XCTAssertFalse(hides(true, nil, "com.google.Chrome"))
        // Not full screen: never hidden.
        XCTAssertFalse(hides(false, "com.google.Chrome", "com.google.Chrome"))
        // Pausing the full-screen video keeps it hidden; an old paused tab doesn't hide a newly full-screen browser.
        XCTAssertTrue(hides(true, "com.google.Chrome", "com.google.Chrome", playing: false, hidden: true))
        XCTAssertFalse(hides(true, "com.google.Chrome", "com.google.Chrome", playing: false, hidden: false))
        // A different app that merely shares a prefix doesn't count.
        XCTAssertFalse(hides(true, "com.google.Chrome", "com.google.ChromeCanary"))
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

final class SecretFileTests: XCTestCase {
    func testSecretsPersistOwnerOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("secrets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = SecretFile(directory: dir)
        XCTAssertTrue(a.set("gsk_test", for: "groq-api-key"))
        XCTAssertEqual(SecretFile(directory: dir).get("groq-api-key"), "gsk_test")   // survives a reload
        let file = dir.appendingPathComponent("secrets.json").path
        let perms = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
        let dirPerms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirPerms, 0o700)
        a.set(nil, for: "groq-api-key")
        XCTAssertNil(SecretFile(directory: dir).get("groq-api-key"))
        XCTAssertFalse(a.migrated)
        a.markMigrated()
        XCTAssertTrue(SecretFile(directory: dir).migrated)
    }
}
