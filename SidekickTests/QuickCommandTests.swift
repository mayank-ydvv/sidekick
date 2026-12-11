import XCTest
@testable import Sidekick

final class QuickCommandTests: XCTestCase {
    func testParsesPlainOpenAndQuit() {
        XCTAssertEqual(QuickCommand.parse("open apple music")?.1, "apple music")
        XCTAssertEqual(QuickCommand.parse("Hey Sidekick, could you open Apple Music for me please?")?.1, "apple music")
        XCTAssertEqual(QuickCommand.parse("launch the Safari app")?.1, "safari")
        XCTAssertEqual(QuickCommand.parse("switch to slack")?.1, "slack")
        XCTAssertEqual(QuickCommand.parse("bhai open whatsapp")?.1, "whatsapp")
        let q = QuickCommand.parse("quit Spotify now")
        XCTAssertEqual(q?.0, .quit)
        XCTAssertEqual(q?.1, "spotify")
    }

    func testLeavesRealRequestsToTheAI() {
        XCTAssertNil(QuickCommand.parse("what is apple music"))
        XCTAssertNil(QuickCommand.parse("open safari and search for flights"))
        XCTAssertNil(QuickCommand.parse("open the file i was working on yesterday"))
        XCTAssertNil(QuickCommand.parse("open youtube in a new tab"))
        XCTAssertNil(QuickCommand.parse("start a timer for five minutes please and remind me"))
        XCTAssertNil(QuickCommand.parse("open"))
    }

    func testMatchesInstalledAppNames() {
        let apps = ["Music", "Safari", "Google Chrome", "Visual Studio Code", "System Settings", "Spotify", "Notes", "TV", "WhatsApp"]
        XCTAssertEqual(QuickCommand.match("apple music", among: apps), "Music")
        XCTAssertEqual(QuickCommand.match("music", among: apps), "Music")
        XCTAssertEqual(QuickCommand.match("chrome", among: apps), "Google Chrome")
        XCTAssertEqual(QuickCommand.match("vs code", among: apps), "Visual Studio Code")
        XCTAssertEqual(QuickCommand.match("settings", among: apps), "System Settings")
        XCTAssertEqual(QuickCommand.match("whats app", among: apps), "WhatsApp")
        XCTAssertEqual(QuickCommand.match("spot", among: apps), "Spotify")
        XCTAssertNil(QuickCommand.match("youtube", among: apps))
        XCTAssertNil(QuickCommand.match("n", among: apps))
    }

    func testFindsMusicOnThisMac() {
        XCTAssertNotNil(QuickCommand.installedApps()["Music"])
    }
}

final class ThinkingLevelTests: XCTestCase {
    func testLearnedMinimumRaisesOnlyLowerLevels() {
        XCTAssertEqual(GeminiClient.atLeast("minimal", "low"), "low")
        XCTAssertEqual(GeminiClient.atLeast("high", "low"), "high")
        XCTAssertEqual(GeminiClient.atLeast("minimal", nil), "minimal")
        XCTAssertEqual(GeminiClient.atLeast("off", "low"), "off")
        XCTAssertEqual(GeminiClient.atLeast("minimal", "off"), "off")
    }
}
