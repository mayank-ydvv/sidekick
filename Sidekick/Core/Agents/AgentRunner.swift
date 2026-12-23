import AppKit
import SwiftUI
import Observation

/// Runs one agent task: 5 s cancel window → Gemini function-calling loop (smart model, max 25 steps).
@MainActor
@Observable
final class AgentRunner {
    enum Status: Equatable {
        case idle
        case countdown(Int)
        case running
        case needsApproval(String)
        case asking(String)
        case done(String)
        case failed(String)
        case cancelled
    }

    struct Step: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var state: State
        enum State: Equatable { case running, done, failed, declined }
    }

    static let maxSteps = 25
    static let countdownSeconds = 5

    static let stepTimeout: TimeInterval = 90
    static let toolTimeout: TimeInterval = 60
    /// Working time a run may take (time spent waiting for the user doesn't count).
    static let runBudget: TimeInterval = 300

    private(set) var status: Status = .idle
    private(set) var task = ""
    private(set) var steps: [Step] = []
    private(set) var files: [URL] = []
    var stepsExpanded = true

    /// Called when the run ends (summary to speak / show, files, the buddy it ran as).
    var onFinished: ((String, [URL], BuddyRecord?) -> Void)?
    /// Extra tools (buddies, notes, MCP servers), evaluated at the start of each run.
    var extraTools: () -> [AgentTool] = { [] }
    /// Routines run without a card: anything that needs approval is declined automatically.
    private(set) var headless = false
    /// Only read tools (proactive suggestions must never change anything).
    private(set) var readOnly = false
    nonisolated static let readOnlyTools: Set<String> = [
        "web_search", "fetch_url", "files_list", "files_read", "notes_search", "calendar_list_events",
        "reminders_list", "buddy_list", "wiki_search", "ui_read", "browser_tabs", "browser_read",
    ]
    private(set) var buddy: BuddyRecord?
    var buddyMemory: (BuddyRecord) -> String = { _ in "" }
    var onShow: (() -> Void)?
    /// What's playing right now (title, artist, playing), so a "play …" task ends the moment it plays.
    var nowPlaying: () -> (title: String, artist: String, playing: Bool)? = { nil }
    /// Runs in the background with no task card (it only appears when the run needs the user),
    /// so the safety countdown is skipped — Esc still cancels.
    var quietRuns = true

    private let gemini: GeminiClient
    private let settings: AppSettings
    private let usage: UsageStore
    private let memory: MemoryStore
    private let db: AppDatabase
    private var work: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    private var answer: CheckedContinuation<String?, Never>?
    private var runRecord: AgentRunRecord?
    /// Computer use is allowed per task, asked once on the first ui_* action.
    private var computerUseAllowed = false
    private var tools: [AgentTool] = []
    private var progress = AgentProgress()
    private var waitedForUser: TimeInterval = 0

    init(gemini: GeminiClient, settings: AppSettings, usage: UsageStore, memory: MemoryStore, db: AppDatabase) {
        self.gemini = gemini
        self.settings = settings
        self.usage = usage
        self.memory = memory
        self.db = db
    }

    var isActive: Bool {
        switch status {
        case .countdown, .running, .needsApproval, .asking: true
        default: false
        }
    }

    var outputFolder: URL {
        if let buddy { return URL(fileURLWithPath: buddy.folderPath, isDirectory: true) }
        return BuddyStore.folder(for: "General Helper")
    }

    // MARK: Control

    @discardableResult
    func start(task: String, context: String = "", buddy: BuddyRecord? = nil, headless: Bool = false, readOnly: Bool = false) -> Bool {
        guard !isActive else { return false }
        self.readOnly = readOnly
        self.task = task
        self.buddy = buddy
        self.headless = headless
        steps = []
        files = []
        computerUseAllowed = false
        status = .countdown(Self.countdownSeconds)
        if !headless, !quietRuns { onShow?() }
        work = Task { [weak self] in
            guard let self else { return }
            for s in stride(from: headless || quietRuns ? 0 : Self.countdownSeconds, to: 0, by: -1) {
                self.status = .countdown(s)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            await self.loop(context: context)
        }
        return true
    }

    func cancel() {
        work?.cancel()
        work = nil
        decision?.resume(returning: false); decision = nil
        answer?.resume(returning: nil); answer = nil
        if isActive { status = .cancelled }
        persist(status: "cancelled")
    }

    func approve(_ yes: Bool) {
        decision?.resume(returning: yes)
        decision = nil
    }

    func reply(_ text: String) {
        answer?.resume(returning: text)
        answer = nil
    }

    /// A spoken reply while the agent waits. Returns true if consumed.
    func handleVoice(_ transcript: String) -> Bool {
        switch status {
        case .needsApproval:
            guard let yes = YesNo.answer(transcript) else { return false }
            approve(yes); return true
        case .asking:
            reply(transcript); return true
        case .countdown, .running:
            // "stop" / "cancel" ends the task, even after it has started.
            guard Self.isStopWord(transcript) else { return false }
            cancel(); return true
        default:
            return false
        }
    }

    /// A short "stop" / "cancel" / "ruko" (not a longer request that happens to contain "stop").
    nonisolated static func isStopWord(_ transcript: String) -> Bool {
        let words = transcript.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !words.isEmpty, words.count <= 4 else { return false }
        let stops: Set<String> = ["stop", "cancel", "ruk", "ruko", "rukk", "bas", "enough", "abort", "halt"]
        return words.contains(where: stops.contains)
    }

    // MARK: Loop

    private func loop(context: String) async {
        status = .running
        tools = ToolRegistry.all() + extraTools()
        if readOnly {
            let probe = ToolContext(outputFolder: outputFolder, allowedFolders: [], gemini: gemini, searchModel: "")
            tools = tools.filter { t in
                Self.readOnlyTools.contains(t.name) || (t.name.hasPrefix("mcp_") && !t.requiresConfirmation([:], probe))
            }
        }
        try? FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        let task = task
        runRecord = try? await db.writer.write { db -> AgentRunRecord in
            var r = AgentRunRecord(task: task, status: "running")
            try r.insert(db)
            return r
        }
        // Cancelled while the record was being made: nothing else would mark it as over.
        if Task.isCancelled { persist(status: "cancelled"); return }

        progress = AgentProgress()
        waitedForUser = 0
        let started = ProcessInfo.processInfo.systemUptime
        let wantsPlayback = Self.wantsPlayback(task)
        let playingBefore = nowPlaying()
        Log.ai.notice("agent started\(wantsPlayback ? " (playback task)" : "")")

        let ctx = ToolContext(outputFolder: outputFolder,
                              allowedFolders: settings.data.agentFolders.map { URL(fileURLWithPath: $0) },
                              gemini: gemini, searchModel: settings.data.fastModel, fallbackModel: settings.data.cheapModel,
                              preferredBrowser: LocalTools.browserMentioned(in: task), task: task)
        let df = DateFormatter(); df.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        let system = Self.loadPrompt()
            .replacingOccurrences(of: "{DATE}", with: df.string(from: Date()))
            .replacingOccurrences(of: "{FOLDER}", with: outputFolder.path)
            .replacingOccurrences(of: "{PROFILE}", with: memory.promptProfile.isEmpty ? "(none)" : memory.promptProfile)
            + (buddy.map { "\nYou are the buddy \"\($0.name)\". Role: \($0.rolePrompt)\nYour notes so far:\n\(String(buddyMemory($0).suffix(1500)))" } ?? "")
            + (headless ? "\nThis is a scheduled routine: the user isn't watching. Don't ask questions; make reasonable assumptions." : "")
        var contents: [[String: Any]] = [[
            "role": "user",
            "parts": [["text": "Task: \(task)" + (context.isEmpty ? "" : "\n\nRecent conversation:\n\(context)")]],
        ]]
        var declarations = ToolRegistry.declarations(tools)
        if var fns = declarations[0]["functionDeclarations"] as? [[String: Any]] {
            fns.append(["name": "ask_user", "description": "Ask the user one short question when essential info is missing.",
                        "parameters": ["type": "object", "properties": ["question": ["type": "string"]], "required": ["question"]]])
            declarations[0]["functionDeclarations"] = fns
        }
        // Skip models that recently failed (used-up quota, not on the plan) instead of re-trying them every task.
        var model = settings.data.smartModel
        for candidate in [settings.data.smartModel, settings.data.fastModel] {
            guard ModelHealth.isBlocked(candidate) else { break }
            model = candidate == settings.data.smartModel ? settings.data.fastModel : settings.data.cheapModel
        }
        var thinking = await gemini.effectiveThinking(model: model, requested: model == settings.data.smartModel ? settings.data.smartThinkingLevel
                                                      : model == settings.data.cheapModel ? "minimal" : "low")

        for round in 0..<Self.maxSteps {
            if Task.isCancelled { return }
            // Never run forever: stop when the working time is used up.
            let worked = ProcessInfo.processInfo.systemUptime - started - waitedForUser
            if worked > Self.runBudget {
                return finish(.failed("it was taking too long, so i stopped"))
            }
            var body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": contents,
                "tools": declarations,
            ]
            if thinking != "off" { body["generationConfig"] = ["thinkingConfig": ["thinkingLevel": thinking]] }
            let data: Data
            let t0 = ProcessInfo.processInfo.systemUptime
            do {
                let bodyData = try JSONSerialization.data(withJSONObject: body)
                let stepModel = model
                data = try await withTimeout(Self.stepTimeout) { [gemini] in
                    try await gemini.generateRaw(model: stepModel, body: bodyData, timeout: Self.stepTimeout)
                }
            } catch where Task.isCancelled {
                return
            } catch GeminiError.http(400, let msg) where thinking != "off" && msg.lowercased().contains("thinking level") {
                thinking = GeminiClient.nextThinking(after: thinking) ?? "off"
                await gemini.learnThinking(model: model, level: thinking)
                continue
            } catch GeminiError.rateLimited(_, let wait?) where model == settings.data.cheapModel && wait <= 65 {
                // Lowest model is briefly rate-limited: wait it out instead of failing the task.
                let i = addStep("free-tier limit — waiting \(wait)s")
                try? await Task.sleep(nanoseconds: UInt64(max(1, wait)) * 1_000_000_000)
                if Task.isCancelled { return }
                setStep(i, .done)
                continue
            } catch let e as GeminiError where model != settings.data.cheapModel && TalkCoordinator.shouldFallBack(e) {
                // Smart model not on this plan / fast model rate-limited: step down a model and keep going.
                let next = model == settings.data.smartModel ? settings.data.fastModel : settings.data.cheapModel
                ModelHealth.block(model, for: e)
                setStep(addStep("\(model) unavailable (\(e.localizedDescription.prefix(40))) — using \(next)"), .done)
                model = next
                thinking = await gemini.effectiveThinking(model: model, requested: model == settings.data.cheapModel ? "minimal" : "low")
                continue
            } catch {
                if Task.isCancelled { return }
                return finish(.failed(error.localizedDescription))
            }
            if Task.isCancelled { return }   // cancelled while the model was answering
            let parsed = Self.parse(data)
            Log.ai.notice("agent round \(round + 1): model \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))ms, \(parsed.calls.count) tool call(s)")
            if let u = parsed.usage { usage.record(model: model, usage: u) }
            guard let content = parsed.content else { return finish(.failed("got an empty reply from the model")) }
            contents.append(content)   // echo the model turn verbatim (keeps thought signatures)

            if parsed.calls.isEmpty {
                let summary = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return finish(.done(summary.isEmpty ? "done." : summary))
            }

            var responses: [[String: Any]] = []
            var images: [[String: Any]] = []
            for call in parsed.calls {
                if Task.isCancelled { return }
                let result = await execute(call, ctx: ctx)
                responses.append(["functionResponse": ["name": call.name, "response": ["result": result.text]]])
                if let img = result.image {
                    images.append(["inlineData": ["mimeType": "image/jpeg", "data": img.base64EncodedString()]])
                }
            }
            if Task.isCancelled { return }
            // Only the newest screenshot is kept in context (older ones are dropped to save tokens).
            if !images.isEmpty { Self.dropOldImages(&contents) }
            contents.append(["role": "user", "parts": responses + images.suffix(1)])
            saveProgress()

            // "Play …": the job is done the moment something starts playing. Stop here, before the
            // model "checks" again and presses play/pause a second time (which pauses it).
            if wantsPlayback, parsed.calls.contains(where: { !AgentProgress.isLook($0.name) }),
               let now = await waitForPlayback(since: playingBefore) {
                let who = now.artist.isEmpty ? "" : " by \(now.artist)"
                return finish(.done("done — \(now.title.isEmpty ? "it's" : "\"\(now.title)\"\(who) is") playing."))
            }
            if let reason = progress.stall() {
                Log.ai.error("agent stopped: \(reason, privacy: .public)")
                return finish(.failed("i got stuck (\(reason)), so i stopped"))
            }
        }
        finish(.failed("stopped after \(Self.maxSteps) steps"))
    }

    private func execute(_ call: FunctionCall, ctx: ToolContext) async -> ToolResult {
        progress.record(call.name, call.args)
        if call.name == "ask_user", headless {
            _ = addStep("skipped a question (routine)")
            return ToolResult(text: "the user isn't available; make a reasonable assumption")
        }
        if call.name == "ask_user" {
            let q = call.args["question"] as? String ?? "can you tell me more?"
            let i = addStep("asked: \(q)")
            status = .asking(q)
            let w0 = ProcessInfo.processInfo.systemUptime
            let a: String? = await withCheckedContinuation { answer = $0 }
            if Task.isCancelled { return .error("cancelled") }   // the next task may already be running
            waitedForUser += ProcessInfo.processInfo.systemUptime - w0
            status = .running
            setStep(i, a == nil ? .declined : .done)
            return ToolResult(text: a ?? "the user didn't answer; make a reasonable assumption")
        }
        guard let tool = ToolRegistry.named(call.name, in: tools) else {
            return .error("unknown tool \(call.name)")
        }
        let summary = tool.summary(call.args)
        let i = addStep(summary)
        if headless, ComputerUse.isComputerUse(call.name) || tool.requiresConfirmation(call.args, ctx) {
            setStep(i, .declined)
            return .error("this needs the user's approval, which isn't possible in a scheduled routine; skip it and mention it in your summary")
        }
        let auto = settings.data.autoApprove
        if auto, ComputerUse.isComputerUse(call.name) { computerUseAllowed = true }
        if ComputerUse.isComputerUse(call.name), !computerUseAllowed {
            status = .needsApproval("allow sidekick to use your mac for this task?")
            let w0 = ProcessInfo.processInfo.systemUptime
            let ok: Bool = await withCheckedContinuation { decision = $0 }
            if Task.isCancelled { return .error("cancelled") }
            waitedForUser += ProcessInfo.processInfo.systemUptime - w0
            status = .running
            guard ok else { setStep(i, .declined); return .error("the user didn't allow computer use; explain what they can do instead") }
            computerUseAllowed = true
        }
        if tool.requiresConfirmation(call.args, ctx), !(auto && !Self.isRisky(call)) {
            status = .needsApproval(summary)
            let w0 = ProcessInfo.processInfo.systemUptime
            let ok: Bool = await withCheckedContinuation { decision = $0 }
            if Task.isCancelled { return .error("cancelled") }
            waitedForUser += ProcessInfo.processInfo.systemUptime - w0
            status = .running
            guard ok else { setStep(i, .declined); return .error("the user declined this action") }
        }
        do {
            let args = call.args
            let t0 = ProcessInfo.processInfo.systemUptime
            let r = try await withTimeout(Self.toolTimeout) { try await tool.run(args, ctx) }
            Log.ai.notice("agent tool \(call.name, privacy: .public) \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))ms\(r.isError ? " (error)" : "")")
            if Task.isCancelled { return r }
            setStep(i, r.isError ? .failed : .done)
            files += r.files.filter { !files.contains($0) }
            return r
        } catch {
            setStep(i, .failed)
            Log.ai.error("agent tool \(call.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return .error(error.localizedDescription)
        }
    }

    /// Waits briefly for the player to report the new track (it updates a moment after the click).
    private func waitForPlayback(since before: (title: String, artist: String, playing: Bool)?) async -> (title: String, artist: String, playing: Bool)? {
        for _ in 0..<8 {
            if let now = nowPlaying(), Self.playbackStarted(before: before.map { ($0.title, $0.playing) }, now: (now.title, now.playing)) {
                return now
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return nil }
        }
        return nil
    }

    /// The task asks to play something (a song, a video, a playlist).
    nonisolated static func wantsPlayback(_ task: String) -> Bool {
        let words = Set(task.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        if !words.isDisjoint(with: ["pause", "stop", "mute"]) { return false }
        return !words.isDisjoint(with: ["play", "playing", "bajao", "chalao", "lagao"])
    }

    /// Something new is playing: playback went from stopped/paused to playing, or the track changed.
    nonisolated static func playbackStarted(before: (title: String, playing: Bool)?, now: (title: String, playing: Bool)?) -> Bool {
        guard let now, now.playing else { return false }
        guard let before else { return true }
        return !before.playing || before.title != now.title
    }

    /// Even with auto-approve, shell commands that can destroy data or change the system still ask first.
    nonisolated static func isRisky(_ call: FunctionCall) -> Bool {
        // Sending, buying, posting or deleting on a web page always asks, even with auto-approve on.
        if call.name == "browser_click" { return BrowserTools.isOutwardFacing(call.args["text"] as? String ?? "") }
        return isRisky(tool: call.name, command: call.args["command"] as? String)
    }

    nonisolated static func isRisky(tool: String, command: String?) -> Bool {
        guard tool == "run_shell", let cmd = command?.lowercased() else { return false }
        let words = cmd.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
        let risky: Set<String> = ["rm", "rmdir", "sudo", "mkfs", "dd", "shutdown", "reboot", "halt", "kill", "killall", "pkill",
                                  "chmod", "chown", "launchctl", "csrutil", "spctl", "defaults", "security", "srm", "truncate", "mv",
                                  "osascript", "crontab", "tee", "unlink", "eval", "diskutil", "tmutil", "nvram", "pmset", "dscl",
                                  "scutil", "networksetup", "systemsetup", "passwd", "xattr", "-delete", "-exec", "-execdir", "publish"]
        if words.contains(where: risky.contains) { return true }
        if words.contains("git"), !Set(words).isDisjoint(with: ["push", "reset", "clean", "rebase", "restore", "checkout", "filter-branch"]) { return true }
        // Anything handed to a shell or another language to run ("curl … | zsh", "python3 -c …").
        let interpreter = #"(sh|bash|zsh|dash|ksh|fish|python[0-9.]*|perl|ruby|node|php)"#
        if cmd.range(of: #"\|\s*(/\S*/)?(env\s+)?"# + interpreter + #"\b"#, options: .regularExpression) != nil { return true }
        if cmd.range(of: #"\b"# + interpreter + #"\s+(-\S+\s+)*-\w*[ce]\b"#, options: .regularExpression) != nil { return true }
        return cmd.contains(">") || cmd.contains("trash")
    }

    /// A cancelled run may still be finishing its last call: it must not touch the steps of the next one.
    private func addStep(_ t: String) -> Int {
        if Task.isCancelled { return -1 }
        withAnimation(Motion.snappy) { steps.append(Step(title: t, state: .running)) }
        return steps.count - 1
    }

    private func setStep(_ i: Int, _ s: Step.State) {
        guard !Task.isCancelled, steps.indices.contains(i) else { return }
        withAnimation(Motion.bouncy) { steps[i].state = s }
    }

    private func finish(_ s: Status) {
        if Task.isCancelled { return }
        status = s
        work = nil
        Log.ai.notice("agent finished: \(String(describing: s), privacy: .public) after \(self.steps.count) step(s)")
        switch s {
        case .done(let summary):
            persist(status: "done")
            onFinished?(summary, files, buddy)
        case .failed(let m):
            persist(status: "failed")
            onFinished?("i couldn't finish that: \(m)", files, buddy)
        default:
            break
        }
    }

    /// Saves the steps so far (so a run that's interrupted still shows what it did).
    private func saveProgress() {
        guard var rec = runRecord else { return }
        rec.steps = (try? String(data: JSONSerialization.data(withJSONObject: steps.map { ["title": $0.title, "state": "\($0.state)"] }), encoding: .utf8)) ?? "[]"
        runRecord = rec
        // Only the steps: this may be written after the run has ended, and must not call it "running" again.
        Task { [db, rec] in
            _ = try? await db.writer.write { db in try db.execute(sql: "UPDATE agent_run SET steps = ? WHERE id = ?", arguments: [rec.steps, rec.id]) }
        }
    }

    /// Runs left "running" by a quit or crash: mark them interrupted.
    static func closeStaleRuns(_ db: AppDatabase) async {
        _ = try? await db.writer.write { db in
            try db.execute(sql: "UPDATE agent_run SET status = 'interrupted', endedAt = ? WHERE status = 'running'", arguments: [Date()])
        }
    }

    private func persist(status: String) {
        guard var rec = runRecord else { return }
        rec.status = status
        rec.endedAt = Date()
        rec.steps = (try? String(data: JSONSerialization.data(withJSONObject: steps.map { ["title": $0.title, "state": "\($0.state)"] }), encoding: .utf8)) ?? "[]"
        rec.filesJSON = (try? String(data: JSONSerialization.data(withJSONObject: files.map(\.path)), encoding: .utf8)) ?? "[]"
        runRecord = nil
        Task { [db, rec] in _ = try? await db.writer.write { db in try rec.update(db) } }
    }

    /// Removes inlineData parts from earlier user turns.
    nonisolated static func dropOldImages(_ contents: inout [[String: Any]]) {
        for i in contents.indices where contents[i]["role"] as? String == "user" {
            if let parts = contents[i]["parts"] as? [[String: Any]] {
                contents[i]["parts"] = parts.filter { $0["inlineData"] == nil }
            }
        }
    }

    // MARK: Parsing

    struct FunctionCall { var name: String; var args: [String: Any] }

    struct Parsed {
        var content: [String: Any]?
        var calls: [FunctionCall] = []
        var text = ""
        var usage: TokenUsage?
    }

    nonisolated static func parse(_ data: Data) -> Parsed {
        var p = Parsed()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return p }
        if let u = json["usageMetadata"] as? [String: Any] {
            p.usage = TokenUsage(inputTokens: u["promptTokenCount"] as? Int ?? 0,
                                 outputTokens: (u["candidatesTokenCount"] as? Int ?? 0) + (u["thoughtsTokenCount"] as? Int ?? 0))
        }
        guard let cand = (json["candidates"] as? [[String: Any]])?.first,
              var content = cand["content"] as? [String: Any] else { return p }
        if content["role"] == nil { content["role"] = "model" }
        p.content = content
        for part in content["parts"] as? [[String: Any]] ?? [] {
            if let fc = part["functionCall"] as? [String: Any], let name = fc["name"] as? String {
                p.calls.append(FunctionCall(name: name, args: fc["args"] as? [String: Any] ?? [:]))
            } else if let t = part["text"] as? String, part["thought"] as? Bool != true {
                p.text += t
            }
        }
        return p
    }

    private static func loadPrompt() -> String {
        Bundle.main.url(forResource: "agent", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "You are an agent. Use tools to finish the task, then summarize in one sentence."
    }
}

/// Notices when a run goes in circles (looking again and again, or redoing an action that already ran),
/// so it stops instead of spending all its steps.
struct AgentProgress {
    private(set) var calls: [String] = []

    /// Tools that only look; they don't change anything.
    nonisolated static func isLook(_ name: String) -> Bool { AgentRunner.readOnlyTools.contains(name) }

    mutating func record(_ name: String, _ args: [String: Any]) {
        let argText = args.keys.sorted().map { "\($0)=\(args[$0] ?? "")" }.joined(separator: ",")
        calls.append("\(name)(\(argText))")
    }

    private static func name(_ sig: String) -> String { String(sig.prefix(while: { $0 != "(" })) }

    private static func isNavigationKey(_ sig: String) -> Bool {
        guard name(sig) == "ui_key" else { return false }
        let keys = ["up", "down", "left", "right", "tab", "pagedown", "page_down", "pageup", "page_up"]
        return keys.contains { sig == "ui_key(combo=\($0))" }
    }

    /// Why the run should stop, or nil while it's still making progress.
    func stall() -> String? {
        guard let last = calls.last else { return nil }
        // The same look three times in a row with nothing done in between (different searches are fine).
        if Self.isLook(Self.name(last)) {
            return calls.reversed().prefix(while: { $0 == last }).count >= 3 ? "kept looking without doing anything" : nil
        }
        // The same action done 3 times, checking the screen in between (it isn't working, or it already did).
        // Moving through a list (arrow keys, tab, page down) legitimately repeats.
        if Self.isNavigationKey(last) { return nil }
        var repeats = 0, lookedSince = true
        for c in calls {
            if c == last {
                if lookedSince { repeats += 1 }
                lookedSince = false
            } else if Self.isLook(Self.name(c)) {
                lookedSince = true
            }
        }
        return repeats >= 3 ? "kept repeating the same step" : nil
    }
}

/// Runs an async operation with a deadline. Comes back at the deadline (or when cancelled) even if the operation
/// takes no notice of being cancelled; it's then left to finish by itself.
func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    let race = DeadlineRace<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { race.start($0, seconds: seconds, op) }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// The first of "done", "too late" and "cancelled" wins; the rest is stopped.
private final class DeadlineRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var over = false
    private var tasks: [Task<Void, Never>] = []

    func start(_ c: CheckedContinuation<T, Error>, seconds: TimeInterval, _ op: @escaping @Sendable () async throws -> T) {
        lock.lock()
        if let early { lock.unlock(); c.resume(with: early); return }   // cancelled before it began
        continuation = c
        lock.unlock()
        let work = Task { [self] in
            do { finish(.success(try await op())) } catch { finish(.failure(error)) }
        }
        let timer = Task { [self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            finish(.failure(TimeoutError()))
        }
        lock.lock()
        let finished = over
        if !finished { tasks = [work, timer] }
        lock.unlock()
        if finished { work.cancel(); timer.cancel() }
    }

    func finish(_ r: Result<T, Error>) {
        lock.lock()
        guard !over else { lock.unlock(); return }
        over = true
        let c = continuation, running = tasks
        continuation = nil
        tasks = []
        if c == nil { early = r }
        lock.unlock()
        running.forEach { $0.cancel() }
        c?.resume(with: r)
    }
}

struct TimeoutError: LocalizedError {
    var errorDescription: String? { "that took too long" }
}
