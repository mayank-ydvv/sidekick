import AppKit
import Carbon.HIToolbox
import Observation

/// A one-key AI command: select text anywhere, press its keys, and sidekick rewrites it in place ("fix grammar") or
/// answers about it in a small card ("summarize"). With nothing selected it works on what's on the clipboard.
struct AICommand: Codable, Equatable, Identifiable, Sendable {
    enum Output: String, Codable, Sendable, CaseIterable {
        /// Rewrite the selected text in place.
        case replace
        /// Show the answer in a card.
        case show
    }

    var id: String
    var name: String
    var instruction: String
    var output: Output
    var chord: KeyChord?
    var enabled = true

    static let defaults: [AICommand] = [
        AICommand(id: "grammar", name: "fix grammar",
                  instruction: "Fix the spelling, grammar and punctuation. Keep the wording, tone, language and formatting otherwise exactly the same.",
                  output: .replace, chord: KeyChord(keyCode: kVK_ANSI_G, modifiers: [.control, .shift, .command])),
        AICommand(id: "shorter", name: "make it shorter",
                  instruction: "Make this noticeably shorter and clearer. Keep the meaning, tone, language and any names, numbers or links.",
                  output: .replace, chord: KeyChord(keyCode: kVK_ANSI_S, modifiers: [.control, .shift, .command])),
        AICommand(id: "translate", name: "translate to english",
                  instruction: "Translate this into natural English. If it's already English, return it unchanged.",
                  output: .replace, chord: KeyChord(keyCode: kVK_ANSI_T, modifiers: [.control, .shift, .command])),
        AICommand(id: "summarize", name: "summarize",
                  instruction: "Summarize this in a few short bullet points, most important first.",
                  output: .show, chord: KeyChord(keyCode: kVK_ANSI_U, modifiers: [.control, .shift, .command])),
        AICommand(id: "explain", name: "explain",
                  instruction: "Explain this simply, as if to a smart friend who's new to the topic. Keep it short.",
                  output: .show, chord: KeyChord(keyCode: kVK_ANSI_E, modifiers: [.control, .shift, .command])),
    ]

    static func custom() -> AICommand {
        AICommand(id: UUID().uuidString, name: "new command", instruction: "", output: .show, chord: nil)
    }
}

/// The pure parts of AI commands (unit-tested).
enum AICommands {
    /// Longest text a command sends (about 5k tokens).
    static let maxInput = 20_000

    enum Source: Equatable { case selection, copied, clipboard }

    struct Plan: Equatable {
        var text: String
        var source: Source
        /// Rewrite in place right away: only for a selection read through Accessibility, which can be checked
        /// again before replacing. Text found by copying or on the clipboard goes to the card instead.
        var autoReplace: Bool
    }

    /// What to work on: the selection (read directly, or by copying it), else the clipboard.
    static func plan(output: AICommand.Output, selection: String?, copied: String?, clipboard: String?) -> Plan? {
        func usable(_ s: String?) -> String? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return String(s.prefix(maxInput))
        }
        if let s = usable(selection) { return Plan(text: s, source: .selection, autoReplace: output == .replace) }
        if let s = usable(copied) { return Plan(text: s, source: .copied, autoReplace: false) }
        if let s = usable(clipboard) { return Plan(text: s, source: .clipboard, autoReplace: false) }
        return nil
    }

    static func system(for c: AICommand) -> String {
        switch c.output {
        case .replace:
            return """
            You rewrite text for the user. Instruction: \(c.instruction)
            Reply with ONLY the rewritten text — no preface, no explanation, no quotes around it, no code fences. \
            Keep the original's language (unless the instruction is a translation), line breaks and formatting.
            """
        case .show:
            return """
            You help the user with text they selected. Instruction: \(c.instruction)
            Answer directly, without restating the instruction. Short markdown is fine (bullets, bold). \
            Reply in the language of the text unless the instruction says otherwise.
            """
        }
    }

    /// The model's rewrite without wrappers it sometimes adds (code fences, quotes the input didn't have).
    static func clean(_ output: String, input: String) -> String {
        var s = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```"), s.hasSuffix("```"), !input.contains("```") {
            s = String(s.dropFirst(3).dropLast(3))
            if let nl = s.firstIndex(of: "\n"), !s[..<nl].contains(" ") { s = String(s[s.index(after: nl)...]) }   // ```lang
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let i = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("“", "”"), ("'", "'")] where s.count > 2 && s.hasPrefix(open) && s.hasSuffix(close) {
            if !(i.hasPrefix(open) && i.hasSuffix(close)) { s = String(s.dropFirst().dropLast()) }
        }
        // Keep the selection's surrounding spaces (selecting a word often takes its trailing space).
        let lead = input.prefix { $0 == " " }, trail = String(input.reversed().prefix { $0 == " " })
        return lead + s + trail
    }

    /// Why a key can't be used for a command (nil = fine).
    static func chordProblem(_ chord: KeyChord, for id: String, commands: [AICommand], home: KeyChord,
                             apps: Set<KeyChord> = []) -> String? {
        if let p = HotkeyValidator.chordProblem(chord) { return p }
        if chord == home { return "already opens the notch chat" }
        if apps.contains(chord) { return "already opens an app in the notch" }
        if let other = commands.first(where: { $0.id != id && $0.chord == chord }) { return "already used for \(other.name)" }
        return nil
    }

    /// Clipboard text that's fine to send: not marked secret by a password manager, and not a card number or code.
    static func safeClipboard(_ text: String?, types: [String]) -> String? {
        let secret: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"]
        guard let text, types.allSatisfy({ !secret.contains($0) }), !ComputerUse.looksSensitive(text) else { return nil }
        return text
    }

    /// The model stopped because it ran out of room, not because it was done.
    static func wasCutOff(_ finishReason: String) -> Bool { ["length", "max_tokens"].contains(finishReason.lowercased()) }

    static func command(for chord: KeyChord, in commands: [AICommand]) -> AICommand? {
        commands.first { $0.enabled && $0.chord == chord && !$0.instruction.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// Runs AI commands and holds what the card shows.
@MainActor
@Observable
final class AICommandRunner {
    enum Phase: Equatable { case idle, working, done, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var command: AICommand?
    private(set) var output = ""
    private(set) var source: AICommands.Source = .selection
    /// Shown under the answer (e.g. "worked on your clipboard").
    private(set) var note: String?
    private(set) var input = ""

    var onShowCard: (() -> Void)?
    var onHideCard: (() -> Void)?
    var onHint: ((String) -> Void)?
    var onAskInChat: ((String) -> Void)?

    private let gemini: GeminiClient
    private let settings: AppSettings
    private let usage: UsageStore
    private let inserter = TextInserter()
    private var task: Task<Void, Never>?
    private var sourceApp: NSRunningApplication?

    init(gemini: GeminiClient, settings: AppSettings, usage: UsageStore) {
        self.gemini = gemini
        self.settings = settings
        self.usage = usage
    }

    var isVisible = false

    func run(_ c: AICommand) {
        task?.cancel()
        task = Task { [weak self] in await self?.perform(c) }
    }

    /// Runs a command on given text and shows the answer in the card (never replaces anything).
    func run(_ c: AICommand, on text: String) {
        task?.cancel()
        sourceApp = nil
        task = Task { [weak self] in await self?.execute(c, plan: AICommands.Plan(text: text, source: .selection, autoReplace: false)) }
    }

    /// README screenshots: shows a finished answer without calling the AI.
    func showDemo(_ c: AICommand, input: String, output: String) {
        command = c; self.input = input; self.output = output; source = .selection; note = nil; phase = .done; isVisible = true
        onShowCard?()
    }

    /// Waits for the current command to finish (probes).
    func wait() async { await task?.value }

    func close() {
        task?.cancel()
        task = nil
        phase = .idle
        isVisible = false
        onHideCard?()
    }

    func copyOutput() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
        onHint?("copied")
        close()
    }

    /// Pastes the answer over what's selected in the app the command came from.
    func pasteOutput() {
        let text = output, app = sourceApp
        close()
        Task {
            if let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
                app.activate()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            await inserter.pasteText(text)
        }
    }

    func askInChat() {
        guard let c = command else { return }
        let text = "\(c.name):\n\n\(input.prefix(4000))\n\n→ \(output)\n\n"
        close()
        onAskInChat?(text)
    }

    private func perform(_ c: AICommand) async {
        sourceApp = NSWorkspace.shared.frontmostApplication
        let fromSidekick = sourceApp?.bundleIdentifier == Bundle.main.bundleIdentifier
        let selection = TextInserter.currentSelection()
        var copied: String?
        if selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true, !fromSidekick {
            copied = await inserter.copySelection()   // Chrome, Slack, VS Code… don't share their selection directly
        }
        guard !Task.isCancelled else { return }
        guard let plan = AICommands.plan(output: c.output, selection: selection, copied: copied,
                                         clipboard: AICommands.safeClipboard(NSPasteboard.general.string(forType: .string),
                                                                             types: (NSPasteboard.general.types ?? []).map(\.rawValue))) else {
            onHint?("select some text first, then press the keys again")
            return
        }
        await execute(c, plan: plan)
    }

    private func execute(_ c: AICommand, plan: AICommands.Plan) async {
        command = c
        input = plan.text
        source = plan.source
        output = ""
        note = plan.source == .clipboard ? "nothing was selected, so i used your clipboard" : nil
        phase = .working
        if !plan.autoReplace || c.output == .show {
            isVisible = true
            onShowCard?()
        } else {
            onHint?("\(c.name)…")
        }

        let req = GeminiRequest(model: settings.data.fastModel, system: AICommands.system(for: c),
                                turns: [GeminiTurn(role: .user, text: plan.text)], thinkingLevel: "low", maxOutputTokens: 4096)
        var full = ""
        var model: String?
        var u: TokenUsage?
        var cutOff = false
        do {
            for try await chunk in gemini.stream(req) {
                guard !Task.isCancelled else { return }
                full += chunk.text
                model = chunk.model ?? model
                if let cu = chunk.usage { u = cu }
                if let f = chunk.finishReason { cutOff = AICommands.wasCutOff(f) }
                if c.output == .show { output = full }
            }
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(Friendly.message(error))
            isVisible = true
            onShowCard?()
            return
        }
        if let u { _ = usage.record(model: model ?? req.model, usage: u) }
        guard !Task.isCancelled else { return }
        // Square brackets stay: they're the user's own (links, code, "[draft]").
        output = c.output == .replace ? AICommands.clean(full, input: plan.text) : full.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .failed("i got nothing back — try again?")
            isVisible = true
            onShowCard?()
            return
        }
        if cutOff {
            // Never put half a text in place of the whole one.
            note = "that was too long, so the answer stops early. try a shorter part"
            isVisible = true
            onShowCard?()
        } else if c.output == .replace, plan.autoReplace {
            if await inserter.replaceSelection(expected: plan.text, with: output, pid: sourceApp?.processIdentifier ?? 0) {
                phase = .idle
                onHint?("done — ⌘Z to undo")
                return
            }
            note = "your selection changed, so i didn't replace it"
            isVisible = true
            onShowCard?()
        }
        phase = .done
    }
}
