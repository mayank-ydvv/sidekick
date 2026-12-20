import XCTest
@testable import Sidekick

final class BrowserToolsTests: XCTestCase {
    private let safari = BrowserTools.known[0]
    private let chrome = BrowserTools.known.first { $0.name == "Chrome" }!

    func testScriptsUseEachBrowsersWords() {
        XCTAssertTrue(BrowserTools.listScript(safari).contains("name of tab t of window w"))
        XCTAssertTrue(BrowserTools.listScript(safari).contains("current tab of window w"))
        XCTAssertTrue(BrowserTools.listScript(chrome).contains("title of tab t of window w"))
        XCTAssertTrue(BrowserTools.listScript(chrome).contains("active tab index of window w"))
        XCTAssertTrue(BrowserTools.switchScript(chrome, window: 2, tab: 5).contains("set active tab index of window 2 to 5"))
        XCTAssertTrue(BrowserTools.switchScript(safari, window: 1, tab: 3).contains("set current tab of window 1 to tab 3 of window 1"))
    }

    func testParseTabs() {
        let out = "1\t1\tfalse\tInbox\thttps://mail.example.com\n1\t2\ttrue\tDocs\thttps://docs.example.com/a\tb\nbad line\n"
        let tabs = BrowserTools.parseTabs(out, browser: "Chrome")
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(tabs[1], .init(browser: "Chrome", window: 1, index: 2, active: true, title: "Docs", url: "https://docs.example.com/a\tb"))
        XCTAssertTrue(BrowserTools.format(tabs).contains("[Chrome w1 t2 · active] Docs"))
    }

    func testLabelScores() {
        XCTAssertEqual(BrowserTools.score(label: "Email address", query: "email address"), 3)
        XCTAssertEqual(BrowserTools.score(label: "Email address", query: "email"), 2)
        XCTAssertEqual(BrowserTools.score(label: "Your work email", query: "email"), 1)
        XCTAssertEqual(BrowserTools.score(label: "Phone", query: "email"), 0)
        XCTAssertEqual(BrowserTools.score(label: "", query: "email"), 0)
    }

    func testOutwardFacingClicksAsk() {
        for label in ["Send", "Place order", "Buy now", "Delete account", "Sign up", "Post", "Submit form"] {
            XCTAssertTrue(BrowserTools.isOutwardFacing(label), label)
        }
        for label in ["Next", "Show more", "Pricing", "Sign in", "Search", "Read the docs"] {
            XCTAssertFalse(BrowserTools.isOutwardFacing(label), label)
        }
    }

    func testRiskyBrowserClicksNeedApprovalEvenOnAutoApprove() {
        XCTAssertTrue(AgentRunner.isRisky(AgentRunner.FunctionCall(name: "browser_click", args: ["text": "Send"])))
        XCTAssertFalse(AgentRunner.isRisky(AgentRunner.FunctionCall(name: "browser_click", args: ["text": "Next page"])))
        XCTAssertTrue(ComputerUse.isComputerUse("browser_fill"))
        XCTAssertFalse(ComputerUse.isComputerUse("browser_read"))
        XCTAssertTrue(AgentRunner.readOnlyTools.contains("browser_tabs"))
    }
}

/// Clicking the media card finds the browser tab that's playing.
final class MediaTabTests: XCTestCase {
    private func tab(_ w: Int, _ i: Int, _ title: String, _ url: String, active: Bool = false) -> BrowserTools.Tab {
        BrowserTools.Tab(browser: "Safari", window: w, index: i, active: active, title: title, url: url)
    }

    func testFindsTheTabByWhatsPlaying() {
        let tabs = [tab(1, 1, "Inbox (3) – Mail", "https://mail.example.com", active: true),
                    tab(1, 2, "(2) Lofi beats to study to - YouTube", "https://www.youtube.com/watch?v=abc"),
                    tab(1, 3, "Cooking pasta - YouTube", "https://www.youtube.com/watch?v=def")]
        XCTAssertEqual(BrowserTools.mediaTab(tabs, title: "Lofi beats to study to", artist: "Some Channel")?.index, 2)
        // Spotify's "Song • Artist" title.
        let spotify = [tab(1, 1, "Docs", "https://docs.example.com"), tab(2, 1, "Night Drive • The Band", "https://open.spotify.com/")]
        XCTAssertEqual(BrowserTools.mediaTab(spotify, title: "Night Drive", artist: "The Band")?.window, 2)
    }

    func testFallsBackToAMediaSite() {
        // Netflix's tab is just "Netflix": pick it over unrelated tabs.
        let tabs = [tab(1, 1, "Search results", "https://www.google.com/search?q=x", active: true),
                    tab(1, 2, "Netflix", "https://www.netflix.com/watch/123")]
        XCTAssertEqual(BrowserTools.mediaTab(tabs, title: "Episode 4", artist: "")?.index, 2)
        XCTAssertNil(BrowserTools.mediaTab([tab(1, 1, "Notes", "https://notes.example.com")], title: "Episode 4", artist: ""))
    }

    func testTiesGoToTheActiveTabInTheFrontWindow() {
        let tabs = [tab(2, 1, "YouTube", "https://www.youtube.com/", active: true),
                    tab(1, 3, "YouTube", "https://www.youtube.com/"),
                    tab(1, 4, "YouTube", "https://www.youtube.com/", active: true)]
        let best = BrowserTools.mediaTab(tabs, title: "x", artist: "")
        XCTAssertEqual(best?.window, 1)
        XCTAssertEqual(best?.index, 4)
    }

    func testMediaSites() {
        XCTAssertTrue(BrowserTools.isMediaSite("https://music.youtube.com/watch?v=1"))
        XCTAssertTrue(BrowserTools.isMediaSite("https://www.hotstar.com/in"))
        XCTAssertFalse(BrowserTools.isMediaSite("https://notyoutube.com/"))
        XCTAssertFalse(BrowserTools.isMediaSite("not a url"))
    }
}
