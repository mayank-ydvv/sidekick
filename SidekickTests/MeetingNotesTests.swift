import XCTest
@testable import Sidekick

final class MeetingNotesTests: XCTestCase {
    private let sr = Int(AudioCapture.sampleRate)
    private func tone(_ seconds: Double, _ amp: Float = 0.2) -> [Float] {
        (0..<Int(Double(sr) * seconds)).map { amp * sin(Float($0) * 0.05) }
    }
    private func quiet(_ seconds: Double) -> [Float] { Array(repeating: 0, count: Int(Double(sr) * seconds)) }

    func testTurnsFollowWhoIsTalking() {
        // them 0–4 s, then you 6–10 s.
        let system = tone(4) + quiet(6)
        let mic = quiet(6) + tone(4)
        let t = MeetingTranscript.turns(mic: mic, system: system)
        XCTAssertEqual(t.map(\.speaker), [.others, .me])
        XCTAssertEqual(Double(t[0].range.lowerBound) / Double(sr), 0, accuracy: 0.6)
        XCTAssertEqual(Double(t[1].range.lowerBound) / Double(sr), 6, accuracy: 0.6)
    }

    func testCallSoundWinsOverMicEcho() {
        // The mic hears the speakers while they talk: that's them, not you.
        let t = MeetingTranscript.turns(mic: tone(5, 0.05), system: tone(5))
        XCTAssertEqual(t.map(\.speaker), [.others])
    }

    func testShortPausesStayInOneTurn() {
        let mic = tone(2) + quiet(1.5) + tone(2)
        let t = MeetingTranscript.turns(mic: mic, system: quiet(5.5))
        XCTAssertEqual(t.count, 1)
    }

    func testSilenceAndBlipsMakeNoTurns() {
        XCTAssertTrue(MeetingTranscript.turns(mic: quiet(10), system: quiet(10)).isEmpty)
        XCTAssertTrue(MeetingTranscript.turns(mic: tone(0.4) + quiet(5), system: quiet(5)).isEmpty)
        XCTAssertTrue(MeetingTranscript.turns(mic: [], system: []).isEmpty)
        // Arrays of different lengths never crash.
        _ = MeetingTranscript.turns(mic: tone(1), system: quiet(8) + tone(3))
    }

    func testRenderMergesASpeakersLines() {
        let text = MeetingTranscript.render([
            .init(at: 1, speaker: .others, text: "can we ship friday?"),
            .init(at: 5, speaker: .others, text: "qa is done."),
            .init(at: 75, speaker: .me, text: "yes, friday works."),
        ])
        XCTAssertEqual(text, "[00:01] them: can we ship friday? qa is done.\n[01:15] you: yes, friday works.")
    }

    func testPiecesSplitAtLines() {
        let text = (1...10).map { "line \($0) " + String(repeating: "x", count: 40) }.joined(separator: "\n")
        let p = MeetingTranscript.pieces(text, maxChars: 120)
        XCTAssertGreaterThan(p.count, 1)
        XCTAssertTrue(p.allSatisfy { $0.count <= 120 })
        XCTAssertEqual(p.joined(separator: "\n"), text)
    }

    func testTitleIsSplitOff() {
        let (t, rest) = MeetingTranscript.splitTitle("title: **Q3 Launch Sync**\n## summary\nwe agreed.")
        XCTAssertEqual(t, "q3 launch sync")
        XCTAssertEqual(rest, "## summary\nwe agreed.")
        let (none, same) = MeetingTranscript.splitTitle("## summary\nhi")
        XCTAssertNil(none)
        XCTAssertEqual(same, "## summary\nhi")
    }

    func testWhisperNoiseIsDropped() {
        XCTAssertTrue(MeetingTranscript.isNoise("Thank you."))
        XCTAssertTrue(MeetingTranscript.isNoise(" . "))
        XCTAssertFalse(MeetingTranscript.isNoise("Thank you for the update on the budget."))
    }

    func testNotesTag() {
        var p = TagParser()
        let events = p.push("on it [NOTES action=\"start\"] done")
        XCTAssertTrue(events.contains(.tag(.notes(action: "start"))))
    }
}
