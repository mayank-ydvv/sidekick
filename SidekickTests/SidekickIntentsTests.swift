import XCTest
@testable import Sidekick

final class SidekickIntentsTests: XCTestCase {
    func testNoteTitle() {
        XCTAssertEqual(QuickNoteTitle.make(title: "Groceries", text: "milk"), "Groceries")
        XCTAssertEqual(QuickNoteTitle.make(title: "  ", text: "Call the dentist about Tuesday's appointment please"), "call the dentist about tuesday's appointment")
        XCTAssertEqual(QuickNoteTitle.make(title: nil, text: ""), "note")
    }
}
