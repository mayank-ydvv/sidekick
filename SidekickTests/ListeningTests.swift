import CoreAudio
import XCTest
@testable import Sidekick

/// Hearing the whole sentence: which microphone is used, and noticing when the start was cut off.
final class ListeningTests: XCTestCase {
    private let bt = kAudioDeviceTransportTypeBluetooth

    func testUsesTheMacsMicWithBluetoothHeadphones() {
        XCTAssertEqual(InputDevices.preferred(useMacMic: true, defaultTransport: bt, builtIn: 7, lidOpen: true), 7)
        XCTAssertEqual(InputDevices.preferred(useMacMic: true, defaultTransport: kAudioDeviceTransportTypeBluetoothLE, builtIn: 7, lidOpen: true), 7)
    }

    func testLeavesOtherMicsAlone() {
        XCTAssertNil(InputDevices.preferred(useMacMic: false, defaultTransport: bt, builtIn: 7, lidOpen: true), "turned off in settings")
        XCTAssertNil(InputDevices.preferred(useMacMic: true, defaultTransport: kAudioDeviceTransportTypeUSB, builtIn: 7, lidOpen: true), "a USB mic was chosen on purpose")
        XCTAssertNil(InputDevices.preferred(useMacMic: true, defaultTransport: kAudioDeviceTransportTypeBuiltIn, builtIn: 7, lidOpen: true))
        XCTAssertNil(InputDevices.preferred(useMacMic: true, defaultTransport: bt, builtIn: 7, lidOpen: false), "the lid is closed: that mic is off")
        XCTAssertNil(InputDevices.preferred(useMacMic: true, defaultTransport: bt, builtIn: nil, lidOpen: true), "a Mac without a mic")
        XCTAssertNil(InputDevices.preferred(useMacMic: true, defaultTransport: nil, builtIn: 7, lidOpen: true))
    }

    private func audio(silent: Double, speech: Double) -> [Float] {
        [Float](repeating: 0, count: Int(silent * 16_000)) + [Float](repeating: 0.1, count: Int(speech * 16_000))
    }

    func testNoticesAMissedStart() {
        // Held 4 s, the mic switched, 1.5 s arrived.
        XCTAssertTrue(AudioCapture.missedStart(held: 4, samples: audio(silent: 0, speech: 1.5), restarted: true))
        XCTAssertTrue(AudioCapture.missedStart(held: 4, samples: audio(silent: 2, speech: 1.9), restarted: true))
        // A small gap, or a long request that only lost its first second, is still worth answering.
        XCTAssertFalse(AudioCapture.missedStart(held: 4, samples: audio(silent: 0, speech: 3.6), restarted: true))
        XCTAssertFalse(AudioCapture.missedStart(held: 12, samples: audio(silent: 0, speech: 11), restarted: true))
        // Just pausing before talking isn't a missed start.
        XCTAssertFalse(AudioCapture.missedStart(held: 4, samples: audio(silent: 2, speech: 2), restarted: false))
    }

    func testNamingSeveralThingsOnScreenIsntAnEcho() {
        let hint = "Sidekick, Release, Order, release notes, order total, Team calendar."
        XCTAssertFalse(TalkCoordinator.echoesPrompt("Mark where release notes and order total are written.", hint))
        XCTAssertFalse(TalkCoordinator.echoesPrompt("Circle release notes, order total and team calendar", hint))
        XCTAssertTrue(TalkCoordinator.echoesPrompt("Sidekick, Release, Order, release notes, order total.", hint))
    }

    func testOrdinaryTextOnScreenHelpsListening() {
        let phrases = Vocabulary.phrases(in: ["travel plans", "travel plans", "Go", "https://example.com/a/b", "release notes for july",
                                              "a long line of body text that nobody would ever name", "12:30 4/5"])
        XCTAssertEqual(phrases, ["travel plans", "release notes for july"])
        // Many names on screen still leave room for them.
        let p = Vocabulary.prompt(screen: (0..<100).map { "Name\($0) Person" }, phrases: ["travel plans"], memory: [], dictionary: [])
        XCTAssertTrue(p?.contains("travel plans") == true)
        XCTAssertLessThanOrEqual(p?.count ?? 0, 310)
    }
}
