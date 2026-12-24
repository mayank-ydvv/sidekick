import Carbon.HIToolbox
import NotchApps
import XCTest
@testable import Sidekick

final class AppsInNotchTests: XCTestCase {
    private func on(_ favorites: [String] = []) -> AppsInNotchSettings {
        var s = AppsInNotchSettings()
        s.on = true
        s.favorites = favorites
        return s
    }

    func testOffTakesNoKeys() {
        var s = on(["com.example.one"])
        s.on = false
        XCTAssertTrue(s.chords.isEmpty)
        XCTAssertNil(s.action(for: s.chord))
        XCTAssertFalse(SettingsData().apps.on)
    }

    func testKeys() {
        let s = on(["com.example.one", "com.example.two"])
        let one = KeyChord(keyCode: kVK_ANSI_1, modifiers: [.control, .command])
        let two = KeyChord(keyCode: kVK_ANSI_2, modifiers: [.control, .command])
        let three = KeyChord(keyCode: kVK_ANSI_3, modifiers: [.control, .command])
        XCTAssertEqual(s.chords, [s.chord, one, two])
        XCTAssertEqual(s.action(for: s.chord), .toggle)
        XCTAssertEqual(s.action(for: two), .favorite("com.example.two"))
        XCTAssertNil(s.action(for: three))
        // ⌃⌥1 is left alone: holding ⌃⌥ is push to talk.
        XCTAssertNil(s.action(for: KeyChord(keyCode: kVK_ANSI_1, modifiers: [.control, .option])))
        // Only nine have keys.
        XCTAssertEqual(on((1...12).map { "com.example.\($0)" }).chords.count, 10)
    }

    func testChordProblems() {
        let s = on()
        XCTAssertNil(s.chordProblem(s.chord, home: .home, commands: AICommand.defaults))
        XCTAssertNotNil(s.chordProblem(.home, home: .home, commands: []))
        XCTAssertNotNil(s.chordProblem(AICommand.defaults[0].chord!, home: .home, commands: AICommand.defaults))
        XCTAssertNotNil(s.chordProblem(KeyChord(keyCode: kVK_ANSI_4, modifiers: [.control, .command]), home: .home, commands: []))
        XCTAssertNotNil(s.chordProblem(KeyChord(keyCode: kVK_Space, modifiers: [.shift]), home: .home, commands: []))
        XCTAssertEqual(AICommands.chordProblem(s.chord, for: "x", commands: [], home: .home, apps: s.chords), "already opens an app in the notch")
    }

    func testSettingsSurviveUnknownValues() throws {
        let raw = #"{"on":true,"size":"gigantic","favorites":["com.example.one"]}"#
        let s = try JSONDecoder().decode(AppsInNotchSettings.self, from: Data(raw.utf8))
        XCTAssertTrue(s.on)
        XCTAssertEqual(s.size, .medium)
        XCTAssertEqual(s.favorites, ["com.example.one"])
        var all = SettingsData()
        all.apps = s
        XCTAssertEqual(try JSONDecoder().decode(SettingsData.self, from: JSONEncoder().encode(all)).apps, s)
    }

    func testTheKeysShowTheListUnlessAskedForTheLastApp() throws {
        XCTAssertFalse(on().options.opensLastApp)
        // 0.21.0 saved "opensLastApp": true for everyone who never touched the choice.
        let old = try JSONDecoder().decode(AppsInNotchSettings.self, from: Data(#"{"on":true,"opensLastApp":true}"#.utf8))
        XCTAssertFalse(old.options.opensLastApp)
        var s = on()
        s.reopensLastApp = true
        let saved = try JSONDecoder().decode(AppsInNotchSettings.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(saved.options.opensLastApp)
    }

    func testHiddenScreenStaysOnlyForFavoritesKeptReady() {
        var s = on(["com.example.one"])
        XCTAssertTrue(s.options.otherDesktops)
        XCTAssertFalse(s.options.keepsReady, "made only when needed unless asked for")
        s.keepsReady = true
        let engine = s.options
        XCTAssertTrue(engine.keepsReady)
        // Switched off, nothing asks for one, whatever else is set.
        s.otherDesktops = false
        XCTAssertFalse(s.options.otherDesktops)
        XCTAssertTrue(s.options.overFullScreen)
        s.overFullScreen = false
        XCTAssertFalse(s.options.overFullScreen)
    }

    @MainActor func testAnimationChoice() throws {
        XCTAssertEqual(AppsInNotchSettings().animation, "balanced")
        let old = try JSONDecoder().decode(AppsInNotchSettings.self, from: Data(#"{"on":true}"#.utf8))
        XCTAssertEqual(old.animation, "balanced")
        XCTAssertNil(NotchAnimations.runCommand(["Sidekick"]), "a normal start")
        XCTAssertNil(NotchAnimations.runCommand(["Sidekick", "-uiTest", "YES"]))
        let a = NotchAnimations()
        XCTAssertEqual(a.builtIn.map(\.id), ["rapid", "balanced", "smooth"])
        XCTAssertTrue(a.examples.count >= 5)
        XCTAssertTrue(a.isUsed(builtIn: "balanced"))
    }

    @MainActor func testRealScreensLeaveOutTheHiddenOne() {
        // Every screen counts, except the hidden one of a Sidekick in use while the tests run.
        let seen = NSScreen.screens.filter { $0.localizedName != "Sidekick hidden screen" }
        XCTAssertEqual(NSScreen.real, seen)
        XCTAssertEqual(NSScreen.realLayout.count, seen.count)
        XCTAssertTrue(seen.allSatisfy { !HiddenScreens.contains($0.displayID ?? 0) })
        XCTAssertTrue(NSScreen.focused.isReal)
    }

    func testVoice() {
        func check(_ text: String, _ verb: QuickCommand.Verb, _ name: String, line: UInt = #line) {
            let r = QuickCommand.parseNotch(text)
            XCTAssertEqual(r?.0, verb, text, line: line)
            XCTAssertEqual(r?.1, name, text, line: line)
        }
        check("open WhatsApp in the notch", .open, "whatsapp")
        check("Hey Sidekick, could you open Apple Music in the notch, please?", .open, "apple music")
        check("put spotify up in the notch", .open, "spotify")
        check("show me my notes in the notch", .open, "notes")
        check("Open the Safari app in the knotch.", .open, "safari")
        check("bring up slack under the notch", .open, "slack")
        check("close whatsapp in the notch", .quit, "whatsapp")
        check("close the app in the notch", .quit, "")
        check("close the notch app", .quit, "")
        for text in ["open whatsapp", "open the notch", "what's in the notch", "open notes and write in the notch",
                     "how do i open an app in the notch", "open the file i was working on yesterday"] {
            XCTAssertNil(QuickCommand.parseNotch(text), text)
        }
    }

    @MainActor
    func testVoiceFindsTheApp() {
        guard case .notch(let id, _)? = QuickCommand.resolve("open apple music in the notch") else { return XCTFail("not understood") }
        XCTAssertEqual(id, "com.apple.Music")
        XCTAssertNil(QuickCommand.resolve("open qwertyapp in the notch"))
    }
}
