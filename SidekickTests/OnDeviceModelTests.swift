import XCTest
@testable import Sidekick

final class OnDeviceModelTests: XCTestCase {
    private func req(_ turns: [GeminiTurn], system: String = "be nice") -> GeminiRequest {
        GeminiRequest(model: "m", system: system, turns: turns, thinkingLevel: "off")
    }

    func testDeltaFromCumulativeSnapshots() {
        XCTAssertEqual(OnDeviceModel.delta(previous: "", current: "one"), "one")
        XCTAssertEqual(OnDeviceModel.delta(previous: "one", current: "one, two"), ", two")
        XCTAssertEqual(OnDeviceModel.delta(previous: "one, two", current: "one, two"), "")
        // A rewritten snapshot (not a continuation) is passed through whole.
        XCTAssertEqual(OnDeviceModel.delta(previous: "abc", current: "xyz"), "xyz")
    }

    func testSingleTurnIsThePrompt() {
        let (i, p) = OnDeviceModel.fit(req([GeminiTurn(role: .user, text: "hi")]))
        XCTAssertEqual(i, "be nice")
        XCTAssertEqual(p, "hi")
    }

    func testHistoryIsFoldedIntoThePrompt() {
        let (_, p) = OnDeviceModel.fit(req([GeminiTurn(role: .user, text: "my name is sam"),
                                            GeminiTurn(role: .model, text: "hey sam"),
                                            GeminiTurn(role: .user, text: "what's my name?")]))
        XCTAssertTrue(p.contains("User: my name is sam"))
        XCTAssertTrue(p.contains("You: hey sam"))
        XCTAssertTrue(p.hasSuffix("what's my name?"))
    }

    func testOldHistoryIsDroppedFirst() {
        let long = String(repeating: "x", count: 1_500)
        let (_, p) = OnDeviceModel.fit(req([GeminiTurn(role: .user, text: "OLD " + long),
                                            GeminiTurn(role: .model, text: "NEW " + long),
                                            GeminiTurn(role: .user, text: "now")]))
        XCTAssertFalse(p.contains("OLD"))
        XCTAssertTrue(p.contains("NEW"))
    }

    func testScreenshotIsDroppedAndTheModelIsTold() {
        let (i, p) = OnDeviceModel.fit(req([GeminiTurn(role: .user, text: "what's this?", jpeg: Data([1, 2, 3]))]))
        XCTAssertTrue(i.contains("could NOT be sent"))
        XCTAssertEqual(p, "what's this?")
        let (plain, _) = OnDeviceModel.fit(req([GeminiTurn(role: .user, text: "hi")]))
        XCTAssertFalse(plain.contains("could NOT be sent"))
    }

    func testLongSystemPromptKeepsStartAndEnd() {
        let system = "RULES " + String(repeating: "a", count: 10_000) + " CONTEXT"
        let (i, _) = OnDeviceModel.fit(req([GeminiTurn(role: .user, text: "hi")], system: system))
        XCTAssertLessThanOrEqual(i.count, OnDeviceModel.systemBudget)
        XCTAssertTrue(i.hasPrefix("RULES"))
        XCTAssertTrue(i.hasSuffix("CONTEXT"))
    }

    func testOnDeviceAnswersAreFree() {
        let meter = CostMeter(prices: [:], dailyBudgetUSD: 1)
        XCTAssertEqual(meter.cost(model: OnDeviceModel.tag, usage: TokenUsage(inputTokens: 1_000_000, outputTokens: 1_000_000)), 0)
    }
}
