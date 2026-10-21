import XCTest
@testable import Sidekick

final class TranscriptNoiseTests: XCTestCase {
    func testStrayHindiSymbolsAreRemovedFromEnglish() {
        let t = TalkCoordinator.cleanTranscript("ॐ ॐ Hi, Sidekick, How are you?")
        XCTAssertEqual(t, "Hi, Sidekick, How are you?")
        XCTAssertEqual(VoiceSelector.language(of: t), "en")
        XCTAssertTrue(PromptBuilder.languageLine(for: t).contains("English"))
    }

    func testRealHindiStaysHindi() {
        let t = TalkCoordinator.cleanTranscript("नमस्ते, आप कैसे हो?")
        XCTAssertEqual(t, "नमस्ते, आप कैसे हो?")
        XCTAssertEqual(VoiceSelector.language(of: t), "hi")
        // A sentence that's mostly English with one stray character is English.
        XCTAssertEqual(VoiceSelector.language(of: "क Hi Sidekick, what's on my screen?"), "en")
    }

    func testLoneFillerWordsAreNotQuestions() {
        for f in ["and", "So.", "Um", "Thank you.", "you", "Hmm..."] { XCTAssertTrue(TalkCoordinator.isFillerOnly(f), f) }
        for q in ["Hi Sidekick", "yes", "what's up", "open safari"] { XCTAssertFalse(TalkCoordinator.isFillerOnly(q), q) }
    }
}
