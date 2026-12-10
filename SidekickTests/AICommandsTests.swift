import Carbon.HIToolbox
import XCTest
@testable import Sidekick

final class AICommandsTests: XCTestCase {
    func testStarterCommandsHaveDistinctUsableKeys() {
        let chords = AICommand.defaults.compactMap(\.chord)
        XCTAssertEqual(chords.count, AICommand.defaults.count)
        XCTAssertEqual(Set(chords).count, chords.count)
        for c in AICommand.defaults {
            XCTAssertNil(AICommands.chordProblem(c.chord!, for: c.id, commands: AICommand.defaults, home: .home), c.name)
            XCTAssertFalse(c.instruction.isEmpty)
            XCTAssertEqual(c.name, c.name.lowercased())
        }
    }

    func testPlanPrefersSelectionThenCopyThenClipboard() {
        let sel = AICommands.plan(output: .replace, selection: "teh cat", copied: nil, clipboard: "other")
        XCTAssertEqual(sel, .init(text: "teh cat", source: .selection, autoReplace: true))
        let copied = AICommands.plan(output: .replace, selection: "  ", copied: "from chrome", clipboard: "other")
        XCTAssertEqual(copied, .init(text: "from chrome", source: .copied, autoReplace: false))
        let clip = AICommands.plan(output: .show, selection: nil, copied: nil, clipboard: "long article")
        XCTAssertEqual(clip, .init(text: "long article", source: .clipboard, autoReplace: false))
        XCTAssertEqual(AICommands.plan(output: .show, selection: "x", copied: nil, clipboard: nil)?.autoReplace, false)
        XCTAssertNil(AICommands.plan(output: .show, selection: "", copied: "\n", clipboard: nil))
        XCTAssertEqual(AICommands.plan(output: .show, selection: String(repeating: "a", count: 30_000), copied: nil, clipboard: nil)?.text.count,
                       AICommands.maxInput)
    }

    func testCleanStripsWrappersButKeepsSpacing() {
        XCTAssertEqual(AICommands.clean("\"The cat sat.\"", input: "teh cat sat"), "The cat sat.")
        XCTAssertEqual(AICommands.clean("\"quoted\"", input: "\"qouted\""), "\"quoted\"")
        XCTAssertEqual(AICommands.clean("```swift\nlet x = 1\n```", input: "let x =1"), "let x = 1")
        XCTAssertEqual(AICommands.clean("Hello there", input: "helo there "), "Hello there ")
        XCTAssertEqual(AICommands.clean("  fixed\n", input: " fxed"), " fixed")
    }

    func testChordRules() {
        let cmds = AICommand.defaults
        let grammar = cmds[0].chord!
        XCTAssertEqual(AICommands.chordProblem(grammar, for: "explain", commands: cmds, home: .home), "already used for fix grammar")
        XCTAssertEqual(AICommands.chordProblem(.home, for: "x", commands: cmds, home: .home), "already opens the notch chat")
        XCTAssertNotNil(AICommands.chordProblem(KeyChord(keyCode: kVK_ANSI_G, modifiers: [.shift]), for: "x", commands: cmds, home: .home))
        XCTAssertNil(AICommands.chordProblem(KeyChord(keyCode: kVK_ANSI_K, modifiers: [.control, .shift, .command]), for: "x", commands: cmds, home: .home))
    }

    func testLookupSkipsDisabledAndEmptyCommands() {
        var cmds = AICommand.defaults
        let g = cmds[0].chord!
        XCTAssertEqual(AICommands.command(for: g, in: cmds)?.id, "grammar")
        cmds[0].enabled = false
        XCTAssertNil(AICommands.command(for: g, in: cmds))
        var custom = AICommand.custom()
        custom.chord = KeyChord(keyCode: kVK_ANSI_K, modifiers: [.control, .shift, .command])
        XCTAssertNil(AICommands.command(for: custom.chord!, in: [custom]))
        XCTAssertFalse(AppEnvironment.chords([custom]).contains(custom.chord!))
    }

    func testOldSettingsGetStarterCommands() throws {
        let old = try JSONDecoder().decode(SettingsData.self, from: Data("{\"fastModel\":\"m\"}".utf8))
        XCTAssertEqual(old.aiCommands, AICommand.defaults)
        var edited = SettingsData()
        edited.aiCommands[1].chord = nil
        let round = try JSONDecoder().decode(SettingsData.self, from: JSONEncoder().encode(edited))
        XCTAssertNil(round.aiCommands[1].chord)
    }

    func testSecretClipboardsAreNeverUsed() {
        XCTAssertEqual(AICommands.safeClipboard("meeting notes", types: ["public.utf8-plain-text"]), "meeting notes")
        XCTAssertNil(AICommands.safeClipboard("hunter2", types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        XCTAssertNil(AICommands.safeClipboard("4111 1111 1111 1111", types: ["public.utf8-plain-text"]))
        XCTAssertNil(AICommands.safeClipboard(nil, types: []))
    }

    func testSystemPromptsMatchOutput() {
        XCTAssertTrue(AICommands.system(for: AICommand.defaults[0]).contains("ONLY the rewritten text"))
        XCTAssertTrue(AICommands.system(for: AICommand.defaults[3]).contains("Answer directly"))
    }
}
