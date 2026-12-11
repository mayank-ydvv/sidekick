import XCTest
@testable import Sidekick

final class SmartDictationTests: XCTestCase {
    func testAppStyles() {
        XCTAssertEqual(DictationStyle.of(bundleID: "com.tinyspeck.slackmacgap"), .chat)
        XCTAssertEqual(DictationStyle.of(bundleID: "com.apple.mail"), .email)
        XCTAssertEqual(DictationStyle.of(bundleID: "com.apple.Terminal"), .code)
        XCTAssertEqual(DictationStyle.of(bundleID: "com.jetbrains.intellij"), .code)
        XCTAssertEqual(DictationStyle.of(bundleID: "com.apple.Notes"), .document)
        XCTAssertEqual(DictationStyle.of(bundleID: nil), .document)
    }

    func testChatDropsTheFullStopOnOneLiners() {
        XCTAssertEqual(DictationStyle.chat.apply("Sounds good, see you at six."), "Sounds good, see you at six")
        XCTAssertEqual(DictationStyle.chat.apply("Running late. Start without me."), "Running late. Start without me.")
        XCTAssertEqual(DictationStyle.chat.apply("Are you coming?"), "Are you coming?")
        XCTAssertEqual(DictationStyle.chat.apply("Wait for it..."), "Wait for it...")
    }

    func testEmailEndsWithPunctuation() {
        XCTAssertEqual(DictationStyle.email.apply("Thanks for the update"), "Thanks for the update.")
        XCTAssertEqual(DictationStyle.email.apply("Can we talk?"), "Can we talk?")
    }

    func testCodeIsLiteral() {
        XCTAssertEqual(DictationStyle.code.apply("Git status."), "git status")
        XCTAssertEqual(DictationStyle.code.apply("I think the bug is here."), "I think the bug is here")
        XCTAssertEqual(DictationStyle.code.apply("API keys go in the env file"), "API keys go in the env file")
        XCTAssertEqual(DictationStyle.code.apply("iPhone build fails"), "iPhone build fails")
    }

    func testDocumentIsUnchanged() {
        XCTAssertEqual(DictationStyle.document.apply("Hello there."), "Hello there.")
    }

    func testScratchCommands() {
        XCTAssertEqual(DictationCommand.parse("Scratch that."), .scratch("scratch that"))
        XCTAssertEqual(DictationCommand.parse("never mind"), .scratch("never mind"))
        XCTAssertTrue(DictationCommand.softScratch.contains("never mind"))
        XCTAssertFalse(DictationCommand.softScratch.contains("scratch that"))
        XCTAssertNil(DictationCommand.parse("Scratch that itch on my back."))
    }

    func testRewriteCommands() {
        XCTAssertEqual(DictationCommand.parse("Make that shorter."), .rewrite("make that shorter"))
        XCTAssertEqual(DictationCommand.parse("Translate this to Hindi."), .rewrite("translate this to hindi"))
        XCTAssertEqual(DictationCommand.parse("Make it more formal"), .rewrite("make it more formal"))
        // Ordinary dictation that starts the same way.
        XCTAssertNil(DictationCommand.parse("Make it to the station by six and bring the tickets with you please."))
        XCTAssertNil(DictationCommand.parse("Hello there."))
        XCTAssertNil(DictationCommand.parse("Make"))
    }

    func testInlineScratchKeepsWhatCameAfter() {
        XCTAssertEqual(DictationCommand.dropScratched("Meet at five, scratch that, meet at six."), "Meet at six.")
        XCTAssertEqual(DictationCommand.dropScratched("Meet at five scratch that"), "")
        XCTAssertEqual(DictationCommand.dropScratched("No changes here."), "No changes here.")
    }
}

final class CircleDictationTests: XCTestCase {
    func testWriteRequestCarriesScreenAreaAndInstruction() {
        let r = DictationController.writeRequest(instruction: "reply saying yes", area: "y 100–200, x 300–400",
                                                 style: .email, jpeg: Data([1, 2, 3]), model: "m")
        XCTAssertEqual(r.model, "m")
        XCTAssertTrue(r.system.contains("y 100–200, x 300–400"))
        XCTAssertTrue(r.system.contains(DictationStyle.email.polishHint))
        XCTAssertEqual(r.turns.count, 1)
        XCTAssertEqual(r.turns[0].jpeg, Data([1, 2, 3]))
        XCTAssertTrue(r.turns[0].text.contains("reply saying yes"))
    }
}
