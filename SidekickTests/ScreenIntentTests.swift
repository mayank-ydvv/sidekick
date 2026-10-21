import XCTest
@testable import Sidekick

final class ScreenIntentTests: XCTestCase {
    func testScreenRequestsAreDetected() {
        for s in ["solve the first question on my screen and give me the whole detailed ans of it",
                  "what's this?", "explain this error", "summarize this page", "solve it", "Can you see my tab?",
                  "answer question number 3", "translate this paragraph", "what am I looking at"] {
            XCTAssertTrue(ScreenIntent.mentionsScreen(s), s)
        }
    }

    func testOrdinaryQuestionsDontCaptureTheScreen() {
        for s in ["what's the capital of france", "write me a poem about rain", "how do I learn swift quickly?",
                  "remind me what we talked about yesterday", "give me a recipe for pasta"] {
            XCTAssertFalse(ScreenIntent.mentionsScreen(s), s)
        }
    }

    func testVoiceSendsTheScreenOnlyWhenUseful() {
        for q in ["what's on my screen", "how do I export this as PDF", "where is the save button", "teach me to make a chart",
                  "fix the grammar in what I wrote", "what does this error mean", "solve the first question"] {
            XCTAssertTrue(ScreenIntent.voiceNeedsScreen(q, inked: false, teaching: false, previousUsedScreen: false), q)
        }
        for q in ["hi sidekick how are you", "what's the capital of japan", "tell me a fun fact", "thanks", "set a timer for 5 minutes"] {
            XCTAssertFalse(ScreenIntent.voiceNeedsScreen(q, inked: false, teaching: false, previousUsedScreen: false), q)
        }
        XCTAssertTrue(ScreenIntent.voiceNeedsScreen("and then?", inked: false, teaching: false, previousUsedScreen: true))
        XCTAssertTrue(ScreenIntent.voiceNeedsScreen("hmm", inked: true, teaching: false, previousUsedScreen: false))
    }
}
