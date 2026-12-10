import AppIntents
import Foundation

/// Siri and Shortcuts: "ask sidekick", run a task, meeting notes, save a note. They run inside the app (launched in
/// the background if needed) and use the same ai, memory and tools as talking to it.

enum SidekickIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    case busy
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "sidekick is still starting — try again in a moment"
        case .busy: "sidekick is already working on a task — try again when it's done"
        case .failed(let m): "\(m)"
        }
    }
}

struct AskSidekickIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Sidekick"
    static let description = IntentDescription("Ask Sidekick anything and get the answer back as text.")
    static let openAppWhenRun = false

    @Parameter(title: "Question", requestValueDialog: "What do you want to ask?")
    var question: String

    static var parameterSummary: some ParameterSummary { Summary("Ask Sidekick \(\.$question)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let env = AppEnvironment.current else { throw SidekickIntentError.notReady }
        do {
            let answer = try await env.quickAnswer(question)
            return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
        } catch {
            throw SidekickIntentError.failed(Friendly.message(error))
        }
    }
}

struct RunSidekickTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a Sidekick Task"
    static let description = IntentDescription("Have Sidekick's agent do something on your Mac (open, find, create, look up…). Returns what it did.")
    static let openAppWhenRun = false

    @Parameter(title: "Task", requestValueDialog: "What should Sidekick do?")
    var task: String

    static var parameterSummary: some ParameterSummary { Summary("Have Sidekick \(\.$task)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let env = AppEnvironment.current else { throw SidekickIntentError.notReady }
        guard env.agent.start(task: task) else { throw SidekickIntentError.busy }
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            switch env.agent.status {
            case .done(let text): return .result(value: text, dialog: IntentDialog(stringLiteral: text))
            case .failed(let text): throw SidekickIntentError.failed(text)
            default: try await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        throw SidekickIntentError.failed("the task is taking a while — it keeps going in the notch")
    }
}

struct StartMeetingNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Meeting Notes"
    static let description = IntentDescription("Sidekick starts taking notes on your call (your mic and the call's sound).")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let env = AppEnvironment.current else { throw SidekickIntentError.notReady }
        await env.meetingNotes.start(callApp: env.island.call?.app)
        guard env.meetingNotes.isRecording else { throw SidekickIntentError.failed("couldn't start taking notes") }
        return .result(dialog: "taking notes — let everyone know")
    }
}

struct StopMeetingNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Meeting Notes"
    static let description = IntentDescription("Sidekick stops taking notes and writes them up in the notes tab.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let env = AppEnvironment.current else { throw SidekickIntentError.notReady }
        guard env.meetingNotes.isRecording else { return .result(dialog: "i wasn't taking notes") }
        env.meetingNotes.stop()
        return .result(dialog: "writing your notes — they'll be in the notes tab")
    }
}

struct SaveSidekickNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Save a Sidekick Note"
    static let description = IntentDescription("Saves a note to the notes tab in Sidekick's notch.")
    static let openAppWhenRun = false

    @Parameter(title: "Note", requestValueDialog: "What should the note say?")
    var text: String

    @Parameter(title: "Title")
    var title: String?

    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$text) to Sidekick notes") { \.$title } }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let env = AppEnvironment.current else { throw SidekickIntentError.notReady }
        var note = env.hub.notes.create()
        note.title = QuickNoteTitle.make(title: title, text: text)
        note.body = text
        env.hub.notes.update(note)
        return .result(dialog: "saved to your notes")
    }
}

enum QuickNoteTitle {
    /// The given title, or the first few words of the note.
    static func make(title: String?, text: String) -> String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let words = text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        return words.isEmpty ? "note" : String(words.prefix(48)).lowercased()
    }
}

struct SidekickShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskSidekickIntent(),
                    phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"],
                    shortTitle: "Ask Sidekick", systemImageName: "bubble.left.fill")
        AppShortcut(intent: RunSidekickTaskIntent(),
                    phrases: ["Give \(.applicationName) a task", "Have \(.applicationName) do something"],
                    shortTitle: "Run a Task", systemImageName: "sparkles")
        AppShortcut(intent: StartMeetingNotesIntent(),
                    phrases: ["Take notes with \(.applicationName)", "Start \(.applicationName) meeting notes"],
                    shortTitle: "Start Meeting Notes", systemImageName: "note.text")
        AppShortcut(intent: StopMeetingNotesIntent(),
                    phrases: ["Stop \(.applicationName) notes", "Stop taking notes with \(.applicationName)"],
                    shortTitle: "Stop Meeting Notes", systemImageName: "stop.circle")
        AppShortcut(intent: SaveSidekickNoteIntent(),
                    phrases: ["Save a note in \(.applicationName)", "Add a \(.applicationName) note"],
                    shortTitle: "Save a Note", systemImageName: "square.and.pencil")
    }
}
