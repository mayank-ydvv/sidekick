import NotchApps
import AppKit
import ServiceManagement
import SwiftUI

/// Wires all services together. Created once at launch.
@MainActor
final class AppEnvironment {
    /// The running app's environment (Siri / Shortcuts intents reach the app through this).
    private(set) static weak var current: AppEnvironment?
    let state = AppState()
    let settings = AppSettings()
    let usage: UsageStore
    let stt = WhisperKitSTT()
    let capturer = ScreenCapturer()
    let gemini: GeminiClient
    let providers = ProviderRegistry()
    let hotkeys: EventTapManager
    let windows = WindowManager()
    let audio = AudioCapture()
    let db: AppDatabase
    let dictionary: PersonalDictionary
    let memory = MemoryStore()
    let memoryUpdater: MemoryUpdater
    let chat: ChatStore
    private(set) var notch: NotchController!
    let agent: AgentRunner
    let alwaysOn = AlwaysOnListener()
    let buddies: BuddyStore
    let scheduler: RoutineScheduler
    let wiki = NotesWiki()
    let skills = SkillLibrary()
    let mcp = MCPManager()
    let quiet = QuietModeDetector()
    /// Dynamic Island: music, timers, meetings, system alerts and the file shelf in the notch.
    let island = IslandHub()
    /// Automatic updates from GitHub releases.
    let updater = AppUpdater()
    /// Perch-style hub panel content (weather, clipboard, snippets, notes, camera).
    let hub = HubServices()
    /// Other apps' windows under the notch.
    let apps: AppsInNotch
    private var islandWatchers: SystemWatchers?
    private var meetingWatcher: MeetingWatcher?
    let suggester: ProactiveSuggester
    private var controlTaps = TapCounter()
    private(set) var agentCard: AgentCardController!
    /// One-key AI commands (fix grammar, summarize…) and the card that shows their answers.
    let commands: AICommandRunner
    private(set) var commandCard: CommandCardController!
    private let chatTTS = SystemTTS()
    /// The chat's microphone button is recording.
    private var chatHasMic = false
    private(set) var coordinator: TalkCoordinator!
    private(set) var dictation: DictationController!
    private(set) var meetingNotes: MeetingNotes!

    init() {
        // Keys saved by older versions move out of the macOS Keychain once (never while unit tests run).
        // (Not in a throwaway demo home: the README screenshots must never pick up real keys.)
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] == nil, env["CFFIXED_USER_HOME"] == nil { Keychain.migrateLegacy() }
        defer { Self.current = self }
        usage = UsageStore(prices: settings.data.prices, budget: settings.data.dailyBudgetUSD)
        gemini = GeminiClient(apiKey: { Keychain.get(Keychain.geminiAccount) }, providers: providers)
        do {
            db = try AppDatabase.openDefault()
        } catch {
            Log.app.error("database open failed, using memory: \(error.localizedDescription, privacy: .public)")
            db = try! AppDatabase.inMemory()
            databaseFailed = true
        }
        usage.db = db
        dictionary = PersonalDictionary(db: db)
        memoryUpdater = MemoryUpdater(memory: memory, gemini: gemini, settings: settings, usage: usage)
        chat = ChatStore(db: db, gemini: gemini, settings: settings, usage: usage, memory: memory,
                         memoryUpdater: memoryUpdater, capturer: capturer)
        agent = AgentRunner(gemini: gemini, settings: settings, usage: usage, memory: memory, db: db)
        buddies = BuddyStore(db: db)
        suggester = ProactiveSuggester(settings: settings)
        apps = AppsInNotch(settings: settings)
        scheduler = RoutineScheduler(store: buddies)
        hotkeys = EventTapManager(pushToTalk: settings.data.pushToTalk, dictate: settings.data.dictateKeys,
                                  alwaysOn: settings.data.alwaysOnKey)
        hotkeys.homeChord = settings.data.homeChord
        commands = AICommandRunner(gemini: gemini, settings: settings, usage: usage)
        hotkeys.commandChords = Self.chords(settings.data.aiCommands).union(settings.data.apps.chords)
        coordinator = TalkCoordinator(state: state, settings: settings, usage: usage, audio: audio,
                                      stt: stt, capturer: capturer, gemini: gemini)
        dictation = DictationController(state: state, settings: settings, audio: audio, stt: stt,
                                        gemini: gemini, usage: usage, dictionary: dictionary)
        dictation.overlay = coordinator.overlay
        dictation.capturer = capturer
        coordinator.onType = { [weak self] text in self?.dictation.type(text) }
        coordinator.onReplace = { [weak self] text, app in await self?.dictation.replace(text, expectedApp: app) ?? false }
        coordinator.onIsland = { [weak self] tag in self?.handleIsland(tag) }
        meetingNotes = MeetingNotes(settings: settings, stt: stt, gemini: gemini, usage: usage, notes: hub.notes,
                                    island: island, vocabulary: { [dictionary] in dictionary.promptWords })
        island.onNotes = { [weak self] on in
            guard let self else { return }
            if on { Task { await self.meetingNotes.start(callApp: self.island.call?.app) } } else { self.meetingNotes.stop() }
        }
        island.onUpdate = { [weak self] in self?.updater.checkNow() }
        updater.onUpdateReady = { [weak self] version in
            self?.island.show(.init(kind: .updateReady(version: version), duration: 20))
        }
        island.onOpenNotes = { [weak self] in
            guard let notch = self?.notch else { return }
            notch.select(.notes)
            notch.ui.pinned = true
            notch.open(.peek)
        }
        meetingNotes.onSaved = { [weak self] title in
            self?.island.show(.init(kind: .notesSaved(title: title), duration: 12))
        }
        coordinator.onSTTNotReady = { [weak self] in self?.ensureWhisper() }
        coordinator.agentWaiting = { [weak self] in
            guard let self else { return false }
            switch self.agent.status { case .asking, .needsApproval: return true; default: return false }
        }
        coordinator.memoryContext = { [memory, skills] text in (memory.promptProfile, memory.promptVolatile, skills.promptText(for: text)) }
        coordinator.listeningHints = { [memory, dictionary] in
            (Vocabulary.fromMemory(memory.profile), dictionary.entries.sorted { $0.hits > $1.hits }.prefix(30).map(\.right))
        }
        chat.activeSkills = { [skills] text in skills.promptText(for: text) }
        configure(agent)
        suggester.makeRunner = { [unowned self] in
            let r = AgentRunner(gemini: self.gemini, settings: self.settings, usage: self.usage, memory: self.memory, db: self.db)
            self.configure(r)
            return r
        }
        coordinator.isQuiet = { [quiet] in quiet.isQuiet }
        quiet.ownMicActive = { [weak self] in
            guard let self else { return false }
            return self.audio.isRunning || self.alwaysOn.active
        }
        coordinator.onSettingApplied = { [weak self] change in
            guard let self else { return }
            if change.key == "speech_model" { self.loadWhisper(self.settings.data.whisperModel) }
            if change.key == "buddy" { self.coordinator.overlay.settingsChanged() }
        }
        chat.onBuddyTask = { [weak self] bid, text in
            guard let self, let b = self.buddies.buddy(bid) else { return }
            self.runBuddy(b, task: text)
        }
        scheduler.execute = { [weak self] routine, buddy in
            guard let self else { return (false, false) }
            return await self.runRoutine(routine, buddy: buddy)
        }
        coordinator.onTurnFinished = { [weak self] turn, model, u, cost in
            guard let self else { return }
            self.memoryUpdater.record(turn)
            self.chat.recordVoiceTurn(user: turn.user, assistant: turn.assistant, model: model, usage: u, cost: cost)
        }
        hotkeys.onHome = { [weak self] in self?.notch.toggle() }
        commandCard = CommandCardController(runner: commands)
        hotkeys.onChord = { [weak self] chord in
            guard let self else { return }
            if self.apps.handle(chord) { return }
            if let c = AICommands.command(for: chord, in: self.settings.data.aiCommands) { self.commands.run(c) }
        }
        commands.onShowCard = { [weak self] in self?.commandCard.show() }
        commands.onHideCard = { [weak self] in self?.commandCard.hide() }
        commands.onHint = { [weak self] text in self?.island.show(.init(kind: .hint(text: text), duration: 3)) }
        commands.onAskInChat = { [weak self] text in
            guard let self, let notch = self.notch else { return }
            self.chat.newChat()
            self.chat.draft = text
            notch.select(.chat)
            notch.ui.pinned = true
            notch.open(.expanded, focus: true)
        }
        agentCard = AgentCardController(runner: agent) { [weak self] text in
            guard let self else { return }
            self.agent.start(task: text, context: "Previous task: \(self.agent.task)")
        }
        agent.onShow = { [weak self] in self?.agentCard.show() }
        agent.nowPlaying = { [weak self] in
            guard let t = self?.island.nowPlaying.track else { return nil }
            return (t.title, t.artist, t.playing)
        }
        observeAgentStatus()
        agent.onFinished = { [weak self] summary, files, buddy in
            guard let self else { return }
            self.coordinator.announce(summary)
            let fileList = files.map { "- `\($0.path)`" }.joined(separator: "\n")
            let text = summary + (fileList.isEmpty ? "" : "\n\n" + fileList)
            if let buddy {
                self.buddies.remember(buddy, summary)
                Task {
                    if let cid = await self.buddies.conversationId(for: buddy) {
                        self.chat.appendResult(conversationId: cid, user: nil, text: text, model: self.settings.data.smartModel)
                    }
                }
            } else {
                self.chat.recordVoiceTurn(user: "agent: \(self.agent.task)", assistant: text,
                                          model: self.settings.data.smartModel, usage: nil, cost: 0)
            }
        }
        coordinator.onAgent = { [weak self] task, context in
            guard let self else { return }
            if !self.agent.start(task: task, context: context) {
                self.coordinator.announce("i'm still finishing another task — ask me again in a moment.")
            }
        }
        hotkeys.onControl = { [weak self] e in
            guard let self, e == .tap else { return }
            if self.controlTaps.tap(at: ProcessInfo.processInfo.systemUptime) >= 3 {
                self.controlTaps.reset()
                self.alwaysOn.toggle()
            }
        }
        alwaysOn.isBusy = { [weak self] in
            guard let self else { return true }
            return self.state.isBusy || self.coordinator.isSpeaking || self.dictation.isBusy || self.audio.isRunning
        }
        alwaysOn.onUtterance = { [weak self] samples in self?.coordinator.handleUtterance(samples) }
        alwaysOn.onChange = { [weak self] on in
            guard let self else { return }
            self.state.alwaysOn = on
            if on, !UserDefaults.standard.bool(forKey: "alwaysOn.warned") {
                UserDefaults.standard.set(true, forKey: "alwaysOn.warned")
                self.coordinator.announce("always-on is on. headphones work best. triple-tap \(self.settings.data.alwaysOnKey.spoken) to stop.")
            } else {
                self.coordinator.announce(on ? "i'm listening." : "okay, stopped listening.")
            }
        }
        coordinator.agentInterceptor = { [weak self] text in self?.agent.handleVoice(text) ?? false }
        coordinator.micBusyElsewhere = { [weak self] in self?.dictation.isBusy ?? false }
        hotkeys.onPushToTalk = { [weak self] e in self?.coordinator.handle(e) }
        hotkeys.onDictate = { [weak self] e in
            guard let self else { return }
            // Don't fight over the mic with an active voice question.
            if self.dictation.mode == .idle, e == .armed, self.audio.isRunning { return }
            self.dictation.handle(e)
        }
        hotkeys.onEscape = { [weak self] in
            guard let self else { return false }
            if self.commands.isVisible { self.commands.close(); return true }
            if self.dictation.isBusy { self.dictation.cancel(); return true }
            if case .countdown = self.agent.status { self.agent.cancel(); return true }
            if self.agent.quietRuns, self.agent.status == .running, !self.state.isBusy { self.agent.cancel(); return true }
            if self.agent.isActive, ControlBanner.shared.isVisible { self.agent.cancel(); return true }
            return self.coordinator.escape()
        }
        refreshProviders()
    }

    /// Quiet runs: the task card only pops up when the agent needs an answer or approval, or fails.
    private func observeAgentStatus() {
        withObservationTracking { _ = agent.status } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                if self.agent.quietRuns, !self.agent.headless {
                    switch self.agent.status {
                    case .asking, .needsApproval, .failed: self.agentCard.show()
                    // Answered / approved (or finished): get out of the way; the result is spoken.
                    case .running, .done, .cancelled: self.agentCard.dismiss()
                    default: break
                    }
                }
                self.observeAgentStatus()
            } }
        }
    }

    /// The saved chats couldn't be opened; everything still works, but only until Sidekick quits.
    private var databaseFailed = false

    func launch() {
        if databaseFailed {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.island.show(.init(kind: .hint(text: "can't open your saved chats, so new ones won't be kept"), duration: 10))
            }
        }
        Task { [db] in await AgentRunner.closeStaleRuns(db) }
        installHotkeysIfNeeded()
        loadWhisper(settings.data.whisperModel)
        Task { await capturer.warm() }
        Task.detached(priority: .utility) { Vocabulary.prewarm() }
        // The text reader can be slow again after sleep; get it ready before the next question.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task.detached(priority: .utility) { Vocabulary.prewarm() }
        }
        Task { await gemini.preconnect() }
        coordinator.prewarm()
        coordinator.overlay.start()
        applyHotkeys()
        audio.useMacMic = { [settings] in MainActor.assumeIsolated { settings.data.useMacMic } }
        alwaysOn.useMacMic = { [settings] in MainActor.assumeIsolated { settings.data.useMacMic } }
        alwaysOn.onProblem = { [weak self] in
            self?.island.show(.init(kind: .hint(text: "can't hear the microphone, so always-on is off"), duration: 5))
        }
        dictation.onProblem = { [weak self] text in self?.island.show(.init(kind: .hint(text: text), duration: 4)) }
        audio.onDeviceChange = { [weak self] ok in
            guard let self, !ok else { return }
            if self.dictation.isBusy { self.dictation.microphoneLost(); return }   // types what was heard so far
            self.coordinator.cancelAll()
            self.coordinator.announce("the microphone changed — hold \(self.settings.data.pushToTalk.symbols) again to talk.")
        }
        startNotch()
        apps.launch()   // also puts back a window a crash left under the notch
        scheduler.start()
        mcp.connectAll()
        quiet.start()
        suggester.start()
        applyLaunchAtLogin()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [capturer] _ in
            Task { await capturer.invalidate() }
        }
        if !settings.data.onboardingDone || !state.canAnswer || !PermissionsManager.requiredGranted {
            showOnboarding()
        }
    }

    /// For the first three launches after setup, the notch says how to talk to sidekick. Stops once you've talked.
    private func showTalkHintIfNew() {
        let key = "hint.talkShown"
        let shown = UserDefaults.standard.integer(forKey: key)
        guard settings.data.onboardingDone, shown < 3 else { return }
        UserDefaults.standard.set(shown + 1, forKey: key)
        let keys = settings.data.pushToTalk.symbols
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.state.phase == .idle else { return }
            self.island.show(.init(kind: .hint(text: "hold \(keys) anywhere to talk to me"), duration: 6))
        }
    }

    func installHotkeysIfNeeded() {
        guard !hotkeys.isRunning else { return }
        state.hotkeyInstalled = hotkeys.start()
    }

    private var whisperRetries = 0
    private var whisperWakeObserver: Any?

    func loadWhisper(_ model: WhisperModel) {
        let state = state
        Task.detached(priority: .utility) { [stt, weak self] in
            await stt.load(model) { [weak self] s in
                Task { @MainActor in
                    state.whisper = s
                    if case .failed = s { self?.retryWhisper(model) }
                    if s == .ready { self?.whisperRetries = 0 }
                }
            }
        }
        // After sleep (or if a load failed while offline), make sure the model is there.
        if whisperWakeObserver == nil {
            whisperWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ensureWhisper() }
            }
        }
    }

    /// Retries a failed load with backoff (5 s, 15 s, 45 s… up to every 2 minutes).
    private func retryWhisper(_ model: WhisperModel) {
        whisperRetries += 1
        let delay = min(120, 5 * pow(3, Double(min(whisperRetries - 1, 4))))
        Log.stt.notice("whisper load failed; retrying in \(Int(delay), privacy: .public)s")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, model == self.settings.data.whisperModel else { return }
            self.ensureWhisper()
        }
    }

    /// Loads the speech model if it isn't ready (no-op when it is or a load is running).
    func ensureWhisper() {
        let model = settings.data.whisperModel
        Task { [stt, weak self] in
            if await stt.isReady { return }
            if await stt.isLoading { return }
            self?.loadWhisper(model)
        }
    }

    /// One question, one plain-text answer (Siri / Shortcuts): same ai, memory and language rules as chat.
    func quickAnswer(_ question: String) async throws -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return "ask me something!" }
        let template = Bundle.main.url(forResource: "chat", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "You are Sidekick, a friendly, helpful assistant."
        let ctx = PromptBuilder.Context(profile: memory.promptProfile, volatile: memory.promptVolatile)
        let system = PromptBuilder.system(template: template, context: ctx) + PromptBuilder.languageLine(for: q)
            + "\nThis answer is shown in Shortcuts or read aloud by Siri: plain text, no markdown, no tags, short unless they ask for detail."
        let req = GeminiRequest(model: settings.data.fastModel, system: system, turns: [GeminiTurn(role: .user, text: q)],
                                thinkingLevel: "low", maxOutputTokens: 2048)
        var out = ""
        var model: String?
        var u: TokenUsage?
        for try await c in gemini.stream(req) { out += c.text; model = c.model ?? model; if let cu = c.usage { u = cu } }
        if let u { usage.record(model: model ?? req.model, usage: u) }
        let answer = SentenceSplitter.stripTags(out).trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? "hmm, i didn't get an answer — try again?" : answer
    }

    func saveAPIKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        // A Groq / OpenRouter key pasted in the Gemini box must not replace the Gemini key.
        if let kind = ProviderKind.owner(ofKey: k) {
            Task { _ = try? await saveProviderKey(k, for: kind) }
            return
        }
        Keychain.set(k, for: Keychain.geminiAccount)
        refreshProviders()
        Task { await gemini.preconnect() }
    }

    func removeAPIKey() {
        Keychain.delete(Keychain.geminiAccount)
        refreshProviders()
    }

    /// Free providers with a saved key, in the order they're tried (Groq is fastest, OpenRouter next).
    func refreshProviders() {
        rescueKeysFromModelFields()
        let d = settings.data
        var list: [ProviderRegistry.Entry] = []
        if d.useFreeProviders {
            for kind in ProviderKind.allCases {
                guard let key = Keychain.get(kind.keychainAccount), !key.isEmpty else { continue }
                let model = (kind == .groq ? d.groqModel : d.openRouterModel).trimmingCharacters(in: .whitespaces)
                list.append(.init(kind: kind, key: key, model: model.isEmpty ? kind.defaultModel : model))
            }
        }
        providers.update(list)
        let freeKeys = ProviderKind.allCases.filter { Keychain.get($0.keychainAccount) != nil }
        state.freeProviderKeys = Set(freeKeys)
        state.hasGeminiKey = Keychain.get(Keychain.geminiAccount) != nil
        state.hasAPIKey = state.hasGeminiKey || (d.useFreeProviders && !freeKeys.isEmpty)
        state.onDevice = OnDeviceModel.status
        if !state.hasAPIKey, state.onDevice == .ready { OnDeviceModel.prewarm() }
    }

    enum KeySaveResult: Equatable { case saved(ProviderKind), savedUnchecked(ProviderKind) }

    /// A key pasted into a model box would be sent as the model name (and kept in plain settings): store it in the
    /// Keychain under its provider instead and put the default model back.
    private func rescueKeysFromModelFields() {
        for kind in ProviderKind.allCases {
            let text = (kind == .groq ? settings.data.groqModel : settings.data.openRouterModel).trimmingCharacters(in: .whitespacesAndNewlines)
            guard ProviderModel.looksLikeKey(text) else { continue }
            if let owner = ProviderKind.owner(ofKey: text), Keychain.get(owner.keychainAccount) != text {
                Keychain.set(text, for: owner.keychainAccount)
                Log.ai.notice("moved a \(owner.name, privacy: .public) key out of the \(kind.name, privacy: .public) model box")
            }
            if kind == .groq { settings.data.groqModel = kind.defaultModel } else { settings.data.openRouterModel = kind.defaultModel }
        }
    }

    /// Checks the key with the provider, then stores it in the Keychain. A key pasted in the wrong box goes to the
    /// provider it belongs to. If the provider can't be reached, the key is saved anyway (checked on first use).
    func saveProviderKey(_ key: String, for box: ProviderKind) async throws -> KeySaveResult {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if ProviderKind.looksLikeGeminiKey(k) { throw KeySaveError.geminiKey }
        let kind = ProviderKind.owner(ofKey: k) ?? box
        Log.ai.notice("saving \(kind.name, privacy: .public) key (\(k.count) chars, pasted in the \(box.name, privacy: .public) box)")
        var checked = true
        do {
            try await gemini.validate(provider: kind, key: k)
        } catch let e as ProviderError {
            Log.ai.notice("\(kind.name, privacy: .public) key check failed: \(e.localizedDescription, privacy: .public)")
            throw e
        } catch {
            // Offline / timeout: keep the key; a bad key is reported (and skipped) on first use.
            Log.ai.notice("\(kind.name, privacy: .public) key check couldn't run: \(error.localizedDescription, privacy: .public)")
            checked = false
        }
        guard Keychain.set(k, for: kind.keychainAccount), Keychain.get(kind.keychainAccount) == k else {
            Log.ai.error("\(kind.name, privacy: .public) key: saving failed")
            throw KeySaveError.keychain
        }
        refreshProviders()
        Log.ai.notice("\(kind.name, privacy: .public) key saved (checked: \(checked))")
        return checked ? .saved(kind) : .savedUnchecked(kind)
    }

    func removeProviderKey(_ kind: ProviderKind) {
        Keychain.delete(kind.keychainAccount)
        refreshProviders()
    }

    func showOnboarding() {
        windows.show(id: "onboarding", title: "welcome to sidekick", size: CGSize(width: 640, height: 620)) {
            OnboardingView(env: self)
        }
    }

    func finishOnboarding() {
        settings.data.onboardingDone = true
        windows.close(id: "onboarding")
        installHotkeysIfNeeded()
    }

    func showSettings(tab: String? = nil) {
        if let tab { state.settingsTab = tab }
        notch?.close()   // the settings window takes over; don't leave the panel sitting over it
        windows.show(id: "settings", title: "sidekick settings", size: CGSize(width: 780, height: 580)) {
            SettingsView(env: self)
        }
    }

    // MARK: Agents & buddies

    private func configure(_ runner: AgentRunner) {
        runner.extraTools = { [unowned self] in
            BuddyTools.make(store: self.buddies, scheduler: self.scheduler, wiki: self.wiki) + self.mcp.agentTools
        }
        runner.buddyMemory = { [unowned self] b in self.buddies.memory(of: b) }
    }

    /// Runs a buddy in the foreground (with the agent card).
    func runBuddy(_ b: BuddyRecord, task: String) {
        if !agent.start(task: task, buddy: b) {
            Task {
                if let cid = await buddies.conversationId(for: b) {
                    chat.appendResult(conversationId: cid, user: nil,
                                      text: "i'm still working on another task (\(agent.task)) — send this again when it's done.", model: nil)
                }
            }
        }
    }

    /// Scheduled routine: a separate headless runner, result lands in the buddy's chat as unread.
    private func runRoutine(_ r: RoutineRecord, buddy: BuddyRecord) async -> (Bool, Bool) {
        // Quiet mode (Focus / call / screen share): try again later, not a failure.
        if settings.data.quietMode, quiet.isQuiet { return (false, true) }
        let runner = AgentRunner(gemini: gemini, settings: settings, usage: usage, memory: memory, db: db)
        configure(runner)
        let result: (String, Bool) = await withCheckedContinuation { cont in
            runner.onFinished = { summary, files, _ in
                let ok: Bool
                if case .done = runner.status { ok = true } else { ok = false }
                let list = files.map { "- `\($0.path)`" }.joined(separator: "\n")
                cont.resume(returning: (summary + (list.isEmpty ? "" : "\n\n" + list), ok))
            }
            runner.start(task: r.prompt, buddy: buddy, headless: true)
        }
        runner.onFinished = nil   // it holds on to the runner
        buddies.remember(buddy, "routine: " + result.0)
        if let cid = await buddies.conversationId(for: buddy) {
            chat.appendResult(conversationId: cid, user: "⏰ " + r.prompt, text: result.0, model: settings.data.smartModel)
        }
        let offline = result.0.contains("offline") || result.0.contains("internet")
        return (result.1, offline)
    }

    // MARK: Notch

    private func startNotch() {
        notch = NotchController { [unowned self] controller in AnyView(ChatView(ctx: self.chatContext(controller))) }
        notch.isStreaming = { [weak self] in self?.chat.isStreaming ?? false }
        notch.hoverEnabled = { [weak self] in self?.settings.data.peekOnHover ?? true }
        notch.media = { [weak self] in
            guard let t = self?.island.nowPlaying.track, let app = t.bundleID else { return nil }
            return (app, t.playing)
        }
        notch.onOpen = { [weak self] in
            self?.suggester.markOpened()
            self?.apps.close()   // one thing at the notch at a time
        }
        apps.onOpen = { [weak self] in self?.notch.stepAside(true) }
        apps.onClose = { [weak self] in self?.notch.stepAside(false) }
        QuickCommand.apps = apps
        notch.ui.island = island
        notch.ui.hubServices = hub
        notch.settings = settings
        notch.openSettings = { [weak self] tab in self?.showSettings(tab: tab) }
        hub.clipboard.start()
        notch.start()
        notch.restorePopOutIfNeeded()
        observeUnread()
        observeActivity()
        startIsland()
    }

    // MARK: Dynamic Island

    private func startIsland() {
        island.start(settings: settings)
        showTalkHintIfNew()
        let watchers = SystemWatchers(hub: island, settings: settings)
        watchers.ownMicActive = { [weak self] in
            guard let self else { return false }
            return self.audio.isRunning || self.alwaysOn.active || self.dictation.isBusy
        }
        watchers.start()
        islandWatchers = watchers
        let meetings = MeetingWatcher(hub: island)
        meetings.start()
        meetingWatcher = meetings
        // Volume / brightness keys: handled here so the level shows in the notch (macOS handles them if we can't).
        hotkeys.onMediaKey = { [weak self, weak watchers] key, fine in
            if [.volumeUp, .volumeDown, .mute].contains(key) { watchers?.noteVolumeKey() }
            guard let self, let watchers, self.settings.data.islandKeys, self.settings.data.islandMedia else { return false }
            switch key {
            case .volumeUp: return watchers.handleVolumeKey(up: true, fine: fine)
            case .volumeDown: return watchers.handleVolumeKey(up: false, fine: fine)
            case .mute: return watchers.handleVolumeKey(up: nil, fine: fine)
            case .brightnessUp: return watchers.handleBrightnessKey(up: true, fine: fine)
            case .brightnessDown: return watchers.handleBrightnessKey(up: false, fine: fine)
            }
        }
        observeIsland()
    }

    /// Visual checks only (`-pointDemo`): show an island state.
    func debugIsland(_ cmd: String) {
        let parts = cmd.split(separator: ":").map(String.init)
        switch parts.first ?? "" {
        case "volume": island.show(.init(kind: .volume(level: Float(parts.last ?? "0.6") ?? 0.6, muted: false), duration: 4))
        case "brightness": island.show(.init(kind: .brightness(level: 0.7), duration: 4))
        case "charging": island.show(.init(kind: .charging(percent: 82, charging: true), duration: 4))
        case "low": island.show(.init(kind: .lowBattery(percent: 10), duration: 4))
        case "bluetooth": island.show(.init(kind: .bluetooth(name: "AirPods Pro", symbol: "airpodspro", battery: 85, connected: true), duration: 5))
        case "focus": island.show(.init(kind: .focus(name: "Work", on: true), duration: 4))
        case "camera": island.show(.init(kind: .privacy(camera: true, on: true), duration: 4))
        case "timerdone": island.show(.init(kind: .timerDone(label: "Pasta"), duration: 6))
        case "meetingnow": island.show(.init(kind: .meetingNow(title: "Design review", joinURL: URL(string: "https://meet.google.com/abc-defg-hij")), duration: 6))
        case "timer": island.timers.startTimer(seconds: Double(parts.last ?? "300") ?? 300, label: "Pasta")
        case "notimer": island.timers.cancelTimer()
        case "stopwatch": island.timers.stopwatchStart()
        case "nostopwatch": island.timers.stopwatchReset()
        case "call": island.setCall(("WhatsApp", Date().addingTimeInterval(-75)))
        case "nocall": island.setCall(nil)
        case "meeting": island.setMeeting(("Design review", Date().addingTimeInterval(240), URL(string: "https://zoom.us/j/1")))
        case "nomeeting": island.setMeeting(nil)
        case "recording": island.setRecording(true)
        case "norecording": island.setRecording(false)
        case "fakeplay":
            // Show the current track as if playing (visual check without making sound).
            if let t = island.nowPlaying.track {
                island.nowPlaying.apply(["title": t.title, "artist": t.artist, "duration": t.duration, "elapsed": t.position(),
                                         "playing": 1, "rate": 1.0, "timestamp": Date().timeIntervalSince1970, "bundle": t.bundleID ?? ""])
            }
        case "tab":
            // tab:notes etc. (visual checks)
            if let t = HubTab(rawValue: parts.last ?? "") { notch.select(t) }
        case "mirror": notch.ui.hubCamera.toggle()
        case "chat": notch.ui.pinned = true; notch.toggle()
        case "capture":
            Task {
                if let shot = try? await capturer.capture(readBrowserURL: false) {
                    try? shot.jpeg.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "sidekick-capture-check.jpg"))
                    print("CAPTURE saved \(NSTemporaryDirectory())sidekick-capture-check.jpg"); fflush(stdout)
                }
            }
        case "settings": showSettings(tab: parts.count > 1 ? parts.last : nil)
        case "peek": notch.ui.pinned = true; notch.open(.peek)
        case "close": notch.ui.pinned = false; notch.close()
        default: break
        }
    }

    private func handleIsland(_ tag: OverlayTag) {
        switch tag {
        case .timer(let secs, let label, let action):
            switch action?.lowercased() {
            case "cancel", "stop": island.timers.cancelTimer()
            case "pause": island.timers.pauseTimer()
            case "resume": island.timers.resumeTimer()
            case "add": island.timers.addMinute()
            default: if let secs { island.timers.startTimer(seconds: secs, label: label ?? "") }
            }
        case .stopwatch(let action):
            switch action.lowercased() {
            case "pause", "stop": island.timers.stopwatchPause()
            case "reset", "clear": island.timers.stopwatchReset()
            default: island.timers.stopwatchStart()
            }
        case .notes(let action):
            if ["stop", "end", "finish"].contains(action) { meetingNotes.stop() }
            else { Task { await meetingNotes.start(callApp: island.call?.app) } }
        case .media(let action):
            switch action.lowercased() {
            case "next", "skip": island.nowPlaying.send(.next)
            case "previous", "back": island.nowPlaying.send(.previous)
            case "pause": island.nowPlaying.send(.pause)
            case "play", "resume": island.nowPlaying.send(.play)
            default: island.nowPlaying.togglePlayPause()
            }
        default: break
        }
    }

    /// Resize the closed notch whenever what the island shows changes.
    private func observeIsland() {
        withObservationTracking {
            _ = island.closedLayout
            _ = island.alert
            _ = island.closedItem
            _ = island.hasCards
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.notch.refreshIsland()
                self?.observeIsland()
            } }
        }
        notch.refreshIsland()
    }

    /// Mirrors what Sidekick is doing into the notch's live activity.
    private func observeActivity() {
        withObservationTracking {
            _ = state.phase; _ = state.dictation; _ = state.level; _ = state.dictationLevel; _ = agent.status
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.updateActivity()
                self?.observeActivity()
            } }
        }
        updateActivity()
    }

    private func updateActivity() {
        guard let notch else { return }
        let a: NotchUIState.Activity
        switch (state.dictation, state.phase) {
        case (.holding, _), (.handsFree, _): a = .dictating
        case (.processing, _): a = .thinking
        case (_, .listening): a = .listening
        case (_, .transcribing), (_, .thinking): a = .thinking
        case (_, .speaking): a = .speaking
        case (_, .message(let m)): a = .message(m.count > 110 ? String(m.prefix(108)) + "…" : m)   // two lines under the notch
        default:
            switch agent.status {
            case .running, .countdown: a = .working
            default: a = .none
            }
        }
        notch.ui.activityLevel = state.dictation == .idle ? state.level : state.dictationLevel
        notch.setActivity(a)
    }

    private func observeUnread() {
        withObservationTracking { _ = chat.unreadCount } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.notch.ui.unread = self.chat.unreadCount
                self.observeUnread()
            } }
        }
        notch.ui.unread = chat.unreadCount
    }

    func chatContext(_ controller: NotchController) -> ChatContext {
        ChatContext(
            store: chat, ui: controller.ui, controller: controller, settings: settings, memory: memory,
            buddies: buddies, wiki: wiki, suggester: suggester,
            runTask: { [weak self] task in
                guard let self, !self.agent.start(task: task) else { return }
                self.island.show(.init(kind: .hint(text: "still busy with another task. try again when it's done"), duration: 5))
            },
            readAloud: { [weak self] text in
                guard let self else { return }
                self.chatTTS.stop()
                self.chatTTS.voiceIdentifier = self.settings.data.ttsVoiceID
                self.chatTTS.rate = self.settings.data.ttsRate
                var splitter = SentenceSplitter()
                for s in splitter.push(text) { self.chatTTS.enqueue(s) }
                if let rest = splitter.finish() { self.chatTTS.enqueue(rest) }
            },
            openSettings: { [weak self] in self?.showSettings() },
            micStart: { [weak self] in
                guard let self, !self.audio.isRunning else { return }
                do { try self.audio.start(); self.chatHasMic = true }
                catch { self.island.show(.init(kind: .hint(text: "can't use the microphone right now"), duration: 4)) }
            },
            micStop: { [weak self] in
                guard let self, self.chatHasMic else { return nil }   // never end a recording that isn't the chat's
                self.chatHasMic = false
                let samples = VAD.trimSilence(self.audio.stop())
                guard samples.count > 4000 else { return nil }
                let lang = self.settings.data.language.isEmpty ? nil : self.settings.data.language
                // Same listening as voice and dictation: Groq when it's on, the on-device model otherwise.
                if let cloud = await GroqSTT.tryTranscribe(samples, enabled: self.settings.data.cloudListening, language: lang,
                                                           prompt: self.dictionary.promptWords) {
                    return TalkCoordinator.cleanTranscript(cloud)
                }
                guard await self.stt.isReady else { return nil }
                let raw = try? await self.stt.transcribe(samples, language: lang, prompt: self.dictionary.promptWords)
                return raw.map(TalkCoordinator.cleanTranscript)
            },
            micLevel: { [weak self] in self?.state.level ?? 0 }
        )
    }

    /// Settings → privacy: wipes the database, memory, dictionary and the API key.
    func deleteAllData() {
        Task {
            try? await db.wipe()
            memory.deleteAll()
            dictionary.removeAll()
            removeAPIKey()
            for k in ProviderKind.allCases { removeProviderKey(k) }
            hub.snippets.removeAll()
            hub.notes.removeAll()
            settings.data.apps.favorites = []
            NotchApps.forgetHistory()
            hub.clipboard.clear()
            island.shelf.clear()   // the list only; the files themselves stay where they are
            UserDefaults.standard.removeObject(forKey: "hub.weather")   // cached weather includes your city
            chat.newChat()
            for s in mcp.servers { mcp.remove(s) }
            try? FileManager.default.removeItem(at: wiki.directory)
            // These hold files you made or asked for: to the Trash, so nothing is lost by accident.
            for folder in [skills.directory, BuddyStore.root] { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
            UserDefaults.standard.removeObject(forKey: "buddies.defaults")
            UserDefaults.standard.removeObject(forKey: "skills.installed")
        }
    }

    /// Applies hotkey settings live (no relaunch).
    func applyHotkeys() {
        let d = settings.data
        hotkeys.updateBinding(.talk, d.pushToTalk)
        hotkeys.updateBinding(.dictate, d.dictateKeys)
        hotkeys.updateBinding(.control, d.alwaysOnKey)
        hotkeys.homeChord = d.homeChord
        hotkeys.commandChords = Self.chords(d.aiCommands).union(d.apps.chords)
        apps.sync()
        coordinator.overlay.inkModifiers = d.pushToTalk
        UserDefaults.standard.set(d.pushToTalk.symbols, forKey: "talkSymbols")
    }

    /// Keys of the commands that can run (enabled, with an instruction).
    nonisolated static func chords(_ commands: [AICommand]) -> Set<KeyChord> {
        Set(commands.filter { $0.enabled && !$0.instruction.trimmingCharacters(in: .whitespaces).isEmpty }.compactMap(\.chord))
    }

    /// ⌃⌥ is VoiceOver's modifier; warn when both are in use.
    var hotkeyConflict: String? {
        guard NSWorkspace.shared.isVoiceOverEnabled, settings.data.pushToTalk == [.control, .option] else { return nil }
        return "⌃⌥ clashes with VoiceOver — change push to talk in settings → voice & shortcuts"
    }

    func applyLaunchAtLogin() {
        let svc = SMAppService.mainApp
        do {
            if settings.data.launchAtLogin, svc.status != .enabled { try svc.register() }
            if !settings.data.launchAtLogin, svc.status == .enabled { try svc.unregister() }
        } catch {
            Log.app.error("launch at login: \(error.localizedDescription, privacy: .public)")
        }
    }

    func startTutorial() {
        windows.close(id: "onboarding")
        settings.data.onboardingDone = true
        coordinator.tutorial()
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
