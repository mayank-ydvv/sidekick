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
