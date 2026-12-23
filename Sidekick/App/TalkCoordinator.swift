import AppKit

/// Runs one voice question end-to-end (spec §4 data flow) and owns cancellation.
@MainActor
final class TalkCoordinator {
    private let state: AppState
    private let settings: AppSettings
    private let usage: UsageStore
    private let audio: AudioCapture
    /// Screen-aware writing: called with the text of a [TYPE] tag.
    var onType: ((String) -> Void)?
    /// Replaces the user's selection / focused field; returns false when there's no editable field.
    var onReplace: ((String, pid_t?) async -> Bool)?
    /// Dynamic Island controls (timers, stopwatch, media) from voice.
    var onIsland: ((OverlayTag) -> Void)?
    /// The speech model isn't loaded (e.g. a load failed): ask the app to load it.
    var onSTTNotReady: (() -> Void)?
    /// True while a task is waiting for the user's spoken answer/approval.
    var agentWaiting: (() -> Bool)?
    /// The text field the user was writing in when they pressed the talk hotkey.
    private var fieldAtPress: TextInserter.FieldSnapshot?
    private var pressFrontApp: pid_t?
    /// Whether the previous voice turn sent the screen (short follow-ups keep sending it).
    private var lastTurnUsedScreen = false
    /// Memory files for the prompt (profile, volatile, active skills).
    var memoryContext: (String) -> (profile: String, volatile: String, skills: String) = { _ in ("", "", "") }
    /// Names from memory and words from the personal dictionary, to help Whisper spell them.
    var listeningHints: () -> (memory: [String], dictionary: [String]) = { ([], []) }
    /// Called after each finished voice exchange (text only).
    var onTurnFinished: ((ConversationTurn, String, TokenUsage?, Double) -> Void)?
    /// [AGENT task="…"] → hand off (task, recent conversation as text).
    var onAgent: ((String, String) -> Void)?
    /// Lets a waiting agent consume a spoken reply ("yes", an answer…). Returns true if consumed.
    var agentInterceptor: ((String) -> Bool)?
    /// True while dictation owns the mic.
    var micBusyElsewhere: () -> Bool = { false }
    private let stt: WhisperKitSTT
    /// "groq" or "on-device": who turned the last voice clip into text.
    private(set) var lastSTTSource = ""
    private let capturer: ScreenCapturer
    private let gemini: GeminiClient
    let tts: SpeechOutput
    private let bubble: CursorBubble
    let overlay: OverlayController

    private var captureTask: Task<ScreenContext?, Never>?
    private var pipeline: Task<Void, Never>?
    private var history: [ConversationTurn] = []
    private var template = PromptBuilder.loadTemplate()
    private var hideWork: DispatchWorkItem?
    private var streaming = false
    private var pressActive = false
    private var smartUnavailable = false
    /// The smart model just failed on this question: don't hand it over again.
    private var smartFailedNow = false
    private var smartOff: Bool { smartUnavailable || smartFailedNow }
    /// When the fast model is rate-limited / slow, talk uses the cheap model until this time.
    private var fastBlockedReason = ""
    static let talkFirstTokenTimeout: TimeInterval = 6
    static let cheapFirstTokenTimeout: TimeInterval = 12
    /// Start the cheap model in parallel if the fast one hasn't produced text by then.
    static let hedgeAfter: TimeInterval = 1.5

    /// UI tests: stop after transcription (no Gemini call); the transcript lands in `state.reply`.
    var dryRun = false
    private(set) var lastInkStrokeCount = 0
    /// Test hook: every tag the model emits.
    var onTag: ((OverlayTag) -> Void)?
    /// Called after a spoken settings change is applied (reload models, move the buddy…).
    var onSettingApplied: ((SettingsMap.Change) -> Void)?
    /// A settings change waiting for the user's spoken "yes".
    private var pendingSetting: SettingsMap.Change?
    /// Quiet mode (call / screen share / Focus): no voice, no unprompted bubbles.
    var isQuiet: () -> Bool = { false }

    // Teaching + spatial context
    private var teaching = TeachingSession()
    private let clicks = ClickObserver()
    private let skills = AppSkillsLoader()
    private var inkStrokes: [[CGPoint]] = []
    /// Where the user's marks were (0–1000 screenshot box), told to the AI with the question.
    private var inkArea: String?
    /// This turn's "where is X" text and everything read off the screen, for snapping AI circles onto it.
    private var turnFind: (query: String, lines: [ScreenTextLine])?
    /// "mark …" / "circle …": the turn isn't done until something is drawn or we say it wasn't found.
    private var turnWantsMark = false
    private var turnDrawings = 0
    /// What was found of a list ("a and b") when some of it wasn't.
    private var turnFound = FindText.Located(boxes: [], missing: [])
    /// Probe only: stands in for the real screen.
    private var probeImage: CGImage?

    // Timing marks (systemUptime seconds)
    private var tArmed: TimeInterval = 0
    private var tReleased: TimeInterval = 0

    init(state: AppState, settings: AppSettings, usage: UsageStore, audio: AudioCapture, stt: WhisperKitSTT, capturer: ScreenCapturer, gemini: GeminiClient) {
        self.audio = audio
        self.state = state
        self.settings = settings
        self.usage = usage
        self.stt = stt
        self.capturer = capturer
        self.gemini = gemini
        self.tts = SpeechOutput()
        self.bubble = CursorBubble(state: state)
        bubble.enabled = { [weak settings] in settings?.data.showCursorBubble ?? false }
        self.overlay = OverlayController(state: state, settings: settings)
        overlay.onBuddyMoved = { [weak self] p, d in
            guard let self, self.state.bubbleVisible else { return }
            self.bubble.place(anchor: p, duration: d)
        }

        audio.onLevel = { [weak state] lvl in state?.level = lvl }
        tts.onFirstAudio = { [weak self] in self?.markFirstAudio() }
        tts.onFinished = { [weak self] in self?.speechFinished() }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func prewarm() {
        applyVoiceSettings()
        tts.prewarm()
    }

    // MARK: Hotkey

    func handle(_ e: HotkeyEvent) {
        if e == .armed {
            guard !micBusyElsewhere() else { return }
            pressActive = true
        } else {
            guard pressActive else { return }
            if e != .began { pressActive = false }
        }
        switch e {
        case .armed: armed()
        case .began: began()
        case .ended: ended()
        case .cancelled, .tap: cancelledPress()
        }
    }

    /// Esc: returns true if we consumed it.
    func escape() -> Bool {
        guard state.isBusy || tts.isSpeaking || audio.isRunning || teaching.isActive else { return false }
        endLesson()
        cancelAll()
        hideBubble(after: 0)
        return true
    }

    private func armed() {
        tArmed = now
        // What the user is writing right now (before our UI can move focus): lets "correct what I wrote" work.
        fieldAtPress = TextInserter.focusedField()
        pressFrontApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Barge-in: stop anything in flight before listening again.
        if pipeline != nil || tts.isSpeaking { cancelAll() }
        pressActive = true
        overlay.clearAnnotations()
        turnFind = nil
        audio.onLevel = { [weak state] lvl in state?.level = lvl }
        do {
            try audio.start()
        } catch {
            Log.audio.error("audio start failed: \(error.localizedDescription, privacy: .public)")
            // Never fail silently: say so (the next press rebuilds the audio engine again).
            pressActive = false   // or "listening…" and "didn't catch that" would take the message's place
            show(message: "i can't hear the microphone right now — check sound settings, then try again")
            return
        }
        // Warm the TLS connection while the user is still talking.
        let gemini = gemini
        Task.detached(priority: .userInitiated) { await gemini.preconnect() }
        let readURL = settings.data.readBrowserURL
        let capturer = capturer
        captureTask = Task.detached(priority: .userInitiated) {
            do {
                // Read names off the screen while the user is still speaking (helps Whisper spell them).
                var shot = try await capturer.capture(readBrowserURL: readURL)
                // One OCR pass: names for Whisper, and positions for "where is X written".
                shot.text = ScreenText.read(shot.image)
                shot.vocabulary = Vocabulary.names(in: shot.text.map(\.text))
                return shot
            }
            catch {
                Log.screen.error("capture failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    private func began() {
        hideWork?.cancel()
        state.modelNote = nil
        clicks.stop()   // pause a lesson's click-wait while the user talks
        state.timings = [:]
        state.transcript = ""
        state.reply = ""
        state.phase = .listening
        UserDefaults.standard.set(3, forKey: "hint.talkShown")   // you've talked: no more "hold … to talk" hints
        tts.warmNatural()
        overlay.beginInkCapture()
        bubble.show(near: overlay.buddyPoint)
        let ms = Int((now - tArmed - 0.15) * 1000)  // UI latency beyond the hold threshold
        state.timings["hotkey→listening"] = max(0, ms)
    }

    private func cancelledPress() {
        audio.stop()
        captureTask?.cancel()
        captureTask = nil
        _ = overlay.endInkCapture()
    }

    private func ended() {
        tReleased = now
        let samples = audio.stop()
        tts.micStopped()
        inkStrokes = overlay.endInkCapture()
        lastInkStrokeCount = inkStrokes.count
        let capture = captureTask
        captureTask = nil
        if audio.lastMissedStart {
            capture?.cancel()
            return show(message: "your microphone switched and i missed the start — say it again?")
        }
        pipeline = Task { [weak self] in
            await self?.run(samples: samples, capture: capture)
        }
    }

    var isSpeaking: Bool { tts.isSpeaking }

    /// Feature test: a typed question through the exact voice pipeline (screenshot + prompt + stream + tags).
    func askText(_ text: String) async {
        fieldAtPress = TextInserter.focusedField()
        pressFrontApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        tReleased = now
        state.timings = [:]
        state.transcript = text
        state.reply = ""
        bubble.show(near: overlay.buddyPoint)
        let shot = LaunchFlags.bool("probeNoShot") ? nil : try? await capturer.capture(readBrowserURL: settings.data.readBrowserURL)
        await ask(userText: text, shot: shot, inked: false)
    }

    var lessonActive: Bool { teaching.isActive }
    var lessonWaitingForClick: Bool { teaching.phase == .waitingForClick }
    var lessonTarget: TeachTarget? { teaching.target }

    /// Always-on mode: one utterance cut by silence. Looks at the screen now, then runs the normal pipeline.
    func handleUtterance(_ samples: [Float]) {
        guard pipeline == nil, !pressActive else { return }
        tts.warmNatural()
        tReleased = now
        state.timings = [:]
        state.transcript = ""
        state.reply = ""
        hideWork?.cancel()
        bubble.show(near: overlay.buddyPoint)
        let readURL = settings.data.readBrowserURL
        let capturer = capturer
        let capture = Task.detached(priority: .userInitiated) { try? await capturer.capture(readBrowserURL: readURL) }
        pipeline = Task { [weak self] in await self?.run(samples: samples, capture: capture) }
    }

    func cancelAll() {
        if pressActive {
            // The key is still down: letting go of it mustn't be answered with "didn't catch that".
            pressActive = false
            _ = overlay.endInkCapture()
        }
        pipeline?.cancel()
        pipeline = nil
        streaming = false
        captureTask?.cancel()
        captureTask = nil
        audio.stop()
        tts.stop()
        state.phase = .idle
        state.level = 0
    }

    // MARK: Voice pipeline

    /// Whisper drops very short clips (a one-word "yes" is under a second): pad them with silence to 1.5 s, and if a
    /// short clip still comes back empty, retry it as English (language detection is unreliable on tiny clips).
    private func transcribeUtterance(_ trimmed: [Float], prompt: String? = nil) async throws -> String {
        let lang = settings.data.language.isEmpty ? nil : settings.data.language
        let rate = Int(AudioCapture.sampleRate)
        let short = trimmed.count < rate * 3 / 2
        let audio = short ? Self.padShort(trimmed, to: 1.5) : trimmed
        // Vocabulary hints help names in real sentences; short clips only get the app's own name (a long list can
        // turn a one-word "yes" into a name from it).
        let hint = short ? Vocabulary.ownName : (prompt ?? Vocabulary.ownName)
        if let cloud = await GroqSTT.tryTranscribe(trimmed, enabled: settings.data.cloudListening, language: lang, prompt: hint),
           !Self.echoesPrompt(cloud, hint), !Self.cleanTranscript(cloud).isEmpty {
            lastSTTSource = "groq"
            return cloud
        }
        lastSTTSource = "on-device"
        guard await stt.isReady else { throw WhisperKitSTT.STTError.notReady }
        var raw = try await stt.transcribe(audio, language: lang, prompt: hint)
        // Whisper occasionally just repeats the hint list instead of transcribing: retry without it.
        if Self.echoesPrompt(raw, hint) { raw = try await stt.transcribe(audio, language: lang, prompt: nil) }
        if short, lang == nil, Self.cleanTranscript(raw).count < 2 {
            return try await stt.transcribe(audio, language: "en", prompt: nil)
        }
        return raw
    }

    /// The Whisper hint list for this turn: names on screen (read while the user spoke) + memory + dictionary.
    /// Waits at most 0.3 s for the screenshot so short questions don't get slower.
    private func listeningPrompt(_ capture: Task<ScreenContext?, Never>?) async -> String? {
        var screen: [String] = [], phrases: [String] = []
        if let capture {
            let shot = await withTaskGroup(of: ScreenContext??.self) { g in
                g.addTask { await capture.value }
                g.addTask { try? await Task.sleep(nanoseconds: 300_000_000); return .some(nil) }
                let first = await g.next() ?? nil
                g.cancelAll()
                return first ?? nil
            }
            screen = shot?.vocabulary ?? []
            phrases = Vocabulary.phrases(in: shot?.text.map(\.text) ?? [])
            Log.stt.notice("hints from the screen: \(shot == nil ? "not ready" : "\(screen.count) names, \(phrases.count) phrases", privacy: .public)")
        }
        let hints = listeningHints()
        let p = Vocabulary.prompt(screen: screen, phrases: phrases, memory: hints.memory, dictionary: hints.dictionary)
        if let p { state.timings["listening hints"] = p.split(separator: ",").count }
        return p
    }

    nonisolated static func echoesPrompt(_ transcript: String, _ prompt: String) -> Bool {
        let t = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !t.isEmpty else { return false }
        let hints = prompt.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) }
            .filter { !$0.isEmpty }
        let matched = hints.filter { t.contains($0) }
        // A repeated list has almost nothing else in it. A sentence that names several things from the list
        // ("mark where release notes and order total are written") has words of its own.
        var rest = t
        for h in matched.sorted(by: { $0.count > $1.count }) { rest = rest.replacingOccurrences(of: h, with: " ") }
        let own = rest.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
        return matched.count >= 3 && own * 5 <= t.split(separator: " ").count
    }

    nonisolated static func padShort(_ s: [Float], to seconds: Double) -> [Float] {
        let target = Int(AudioCapture.sampleRate * seconds)
        guard s.count < target else { return s }
        let lead = min(Int(AudioCapture.sampleRate * 0.3), target - s.count)
        return [Float](repeating: 0, count: lead) + s + [Float](repeating: 0, count: target - s.count - lead)
    }

    /// Probe only: the exact front half of a voice turn, returning what would happen to the audio.
    func transcribeForProbe(_ samples: [Float]) async -> String {
        let trimmed = VAD.trimSilence(samples)
        let secs = String(format: "%.2fs", Double(trimmed.count) / AudioCapture.sampleRate)
        guard trimmed.count >= Int(AudioCapture.sampleRate * 0.25) else { return "trimmed to \(secs) → DIDN'T CATCH (too short)" }
        let hint = LaunchFlags.string("sttHint")
        let raw = (try? await transcribeUtterance(trimmed, prompt: hint)) ?? "(error)"
        let text = Self.cleanTranscript(raw)
        return "trimmed to \(secs) · whisper=\"\(raw)\" · cleaned=\"\(text)\"" + (text.count >= 2 ? "" : " → DIDN'T CATCH")
    }

    /// Probe only: a whole voice turn about a made-up screen, without speaking or saving it.
    func turnForProbe(_ samples: [Float], shot: ScreenContext) async {
        probeImage = shot.image
        silenced = true
        onTurnFinished = nil
        overlay.clearAnnotations()
        state.reply = ""
        await run(samples: samples, capture: Task { shot })
    }

    private func run(samples: [Float], capture: Task<ScreenContext?, Never>?) async {
        smartFailedNow = false
        state.level = 0
        state.phase = .transcribing
        let trimmed = VAD.trimSilence(samples)
        guard trimmed.count >= Int(AudioCapture.sampleRate * 0.25) else {
            if dryRun { state.reply = "dry run: (silence)" }
            return resumeLessonOr { didntCatch() }
        }
        // Groq listening doesn't need the on-device model; it's only the fallback then.
        let cloudReady = settings.data.cloudListening && GroqSTT.health.available
            && Keychain.get(ProviderKind.groq.keychainAccount) != nil
        let localReady = await stt.isReady
        guard cloudReady || localReady else {
            onSTTNotReady?()   // (re)load the speech model if it isn't loading already
            if case .downloading(let p) = state.whisper {
                return show(message: "downloading my speech model (\(Int(p * 100))%) — one moment")
            }
            return show(message: "getting my ears ready — the first start after an update takes about a minute")
        }

        let sttStart = now
        let text: String
        do {
            text = Self.cleanTranscript(try await transcribeUtterance(trimmed, prompt: await listeningPrompt(capture)))
        } catch {
            return show(message: Friendly.message(error))
        }
        if Task.isCancelled { return }
        state.timings["whisper"] = Int((now - sttStart) * 1000)
        state.timings["listened with " + lastSTTSource] = 1
        state.timings["audio length"] = trimmed.count * 1000 / Int(AudioCapture.sampleRate)
        // Lone "and" / "so" / "um" (or Whisper's "Thank you." from silence) isn't a question — but "yes"/"no"
        // still count when something is waiting for an answer.
        let waitingForAnswer = pendingSetting != nil || agentWaiting?() == true || teaching.isActive
        guard text.count >= 2, waitingForAnswer || !Self.isFillerOnly(text) else { return resumeLessonOr { didntCatch() } }
        state.transcript = text
        if dryRun {
            state.reply = "dry run: " + text
            finishTurn()
            return
        }

        // A pending settings change: "yes" applies it, "no" drops it.
        if let change = pendingSetting {
            pendingSetting = nil
            if SettingsMap.isYes(text) {
                SettingsMap.apply(change, to: &settings.data)
                onSettingApplied?(change)
                state.reply = "done — \(change.description)."
                speak("done.")
                finishTurn()
                return
            } else if SettingsMap.isNo(text) {
                state.reply = "okay, leaving it as is."
                speak("okay.")
                finishTurn()
                return
            }
        }

        // An agent waiting for approval or an answer gets the reply directly.
        if let intercept = agentInterceptor, intercept(text) {
            state.reply = "got it."
            finishTurn()
            return
        }

        // Lesson control words ("skip", "go back", "stop") never need the model to interpret them.
        if teaching.isActive, let cmd = TeachingSession.command(from: text) {
            switch cmd {
            case .stop:
                endLesson()
                overlay.clearAnnotations()
                state.reply = "okay, we'll stop here."
                speak("okay, we'll stop here.")
                finishTurn()
                return
            case .skip:
                return await continueLesson(note: "Skip this step and go to the next one.")
            case .back:
                return await continueLesson(note: "Go back to the previous step.")
            }
        }

        // "open apple music", "quit spotify": done right away on the Mac, no AI round trip.
        if !waitingForAnswer, let quick = QuickCommand.resolve(text) {
            let said = quick.perform()
            state.reply = said
            state.timings["quick command"] = 1
            speak(said)
            finishTurn()
            return
        }

        // "where is checkout written?": find it with OCR and circle it right away (no AI round trip).
        turnFind = nil
        turnDrawings = 0
        turnWantsMark = false
        turnFound = .init(boxes: [], missing: [])
        if !waitingForAnswer, let query = FindText.query(text), let shot = await capture?.value, !Task.isCancelled {
            turnWantsMark = FindText.isMarkRequest(text)
            var lines = shot.text
            var found = FindText.locate(query, in: lines)
            if !found.missing.isEmpty {
                // Small text (a thumbnail, a sidebar) can be unreadable in the shrunk screenshot: read it at full size.
                let t0 = now
                let image: CGImage? = if let probeImage { probeImage } else { try? await capturer.captureForReading() }
                if let full = image, !Task.isCancelled {
                    lines = await Task.detached(priority: .userInitiated) { ScreenText.read(full) }.value
                    found = FindText.locate(query, in: lines)
                }
                state.timings["full-size read"] = Int((now - t0) * 1000)
            }
            // If the AI ends up answering, its circles snap onto this text.
            turnFind = (query, lines)
            turnFound = found
            let hits = found.boxes
            Log.app.notice("find on screen: \(lines.count) lines read, \(hits.count) match(es), \(found.missing.count) part(s) missing, mark=\(self.turnWantsMark)")
            if found.missing.isEmpty, let first = hits.first {
                overlay.clearAnnotations()
                overlay.circle(FindText.screenRect(first, mapper: shot.mapper), label: nil)
                for extra in hits.dropFirst() { overlay.circle(FindText.screenRect(extra, mapper: shot.mapper), label: nil, traced: false) }
                let reply = hits.count == 1 ? "here it is" : "found it in \(hits.count) places"
                state.reply = reply
                state.timings["found on screen"] = 1
                inkStrokes = []
                speak(reply)
                finishTurn()
                return
            }
            if turnWantsMark, found.isMostOf(query) {
                overlay.clearAnnotations()
                for (i, box) in hits.enumerated() { overlay.circle(FindText.screenRect(box, mapper: shot.mapper), label: nil, traced: i == 0) }
                state.reply = found.partialReply
                state.timings["found on screen"] = 1
                inkStrokes = []
                speak(found.partialReply)
                finishTurn()
                return
            }
            // Only a word was misheard: mark the match right away instead of waiting for the AI.
            if turnWantsMark, hits.isEmpty, let near = FindText.closest(query, in: lines), near.share > 0.6 {
                overlay.clearAnnotations()
                overlay.circle(FindText.screenRect(near.box, mapper: shot.mapper), label: nil)
                let reply = "the closest I can find is \"\(near.text)\". is that the one?"
                state.reply = reply
                state.timings["found on screen"] = 1
                inkStrokes = []
                speak(reply)
                finishTurn()
                return
            }
        }

        state.phase = .thinking
        let waitShot = now
        var shot = await capture?.value
        if Task.isCancelled { return }
        state.timings["wait for screenshot"] = Int((now - waitShot) * 1000)
        let strokes = inkStrokes
        inkStrokes = []
        inkArea = nil
        if !strokes.isEmpty, let s = shot {
            inkArea = MarkerLoop.describe(strokes, mapper: s.mapper)
            shot = await Task.detached(priority: .userInitiated) { ScreenCapturer.burnInk(strokes, into: s) }.value
        }
        await ask(userText: text, shot: shot, inked: !strokes.isEmpty)
    }

    /// Sends one turn to Gemini and plays it out: speech, drawings, lesson steps.
    private func ask(userText: String, shot: ScreenContext?, inked: Bool, tier forced: ModelTier? = nil, useCheap: Bool = false, forceFast: Bool = false, retried: Bool = false) async {
        usage.configure(prices: settings.data.prices, budget: settings.data.dailyBudgetUSD)
        if usage.meter.status() == .exceeded, settings.data.hardStopAtBudget {
            return show(message: "daily budget reached — raise it in settings to keep going")
        }
        state.phase = .thinking
        state.timings["release→request sent"] = Int((now - tReleased) * 1000)

        let mem = memoryContext(userText)
        var ctx = PromptBuilder.Context(profile: mem.profile, volatile: mem.volatile, activeSkills: mem.skills,
                                        appName: shot?.appName, windowTitle: shot?.windowTitle, url: shot?.url)
        ctx.appSkill = skills.skill(bundleID: shot?.bundleID, url: shot?.url) ?? ""
        ctx.activeSkills = [mem.skills, SettingsMap.promptBlock].filter { !$0.isEmpty }.joined(separator: "\n")
        var prompt = userText
        if inked {
            let area = inkArea.map { " around \($0) on the 0–1000 screenshot scale" } ?? ""
            prompt += "\n(The user circled or marked something on the screen; it's drawn in red on the screenshot\(area). Their question is about what's inside the mark: look closely at it and answer about that.)"
        }
        if turnWantsMark, let find = turnFind {
            // Give the AI the words on screen, so it can work out which ones were meant when some were misheard.
            prompt += "\n(They want this marked on the screen now. Draw one [CIRCLE y=.. x=.. label=\"exact text\"] for each place — saying you'll do it draws nothing. Speech recognition may have garbled the name, so pick the text below that sounds closest. If nothing fits, say you can't find it.\nText on screen, as y,x text:\n\(FindText.list(find.lines, near: find.query)))"
        }
        if teaching.isActive, let step = teaching.stepLabel { prompt += "\n(We're in a step-by-step lesson, currently on \(step).)" }
        if let f = fieldAtPress {
            prompt += f.selected.isEmpty
                ? "\n(Text in the field the user is writing in: «\(f.text)»)"
                : "\n(The user selected this text in the field they're writing in: «\(f.selected)»)"
            if f.cut { prompt += "\n(That's only the first part, the text is longer. Don't use [REPLACE] on it: if they want it changed, ask them to select a shorter part.)" }
        }
        if smartOff { prompt += "\n(Nobody can take over this question: answer it yourself as well as you can, without [ESCALATE].)" }

        // The screenshot only goes along when the question could be about the screen (it adds 1–2.5 s).
        let attachShot = turnWantsMark || ScreenIntent.voiceNeedsScreen(userText, inked: inked, teaching: teaching.isActive,
                                                       previousUsedScreen: lastTurnUsedScreen)
        lastTurnUsedScreen = attachShot
        if !attachShot { state.timings["screenshot skipped"] = 1 }
        var tier = forced ?? ModelRouter.route(userText, mode: settings.data.modelTier)
        if tier == .smart, smartOff { tier = .fast }
        let smart = tier == .smart
        let cheap = !forceFast && (useCheap || (!smart && ModelHealth.isBlocked(settings.data.fastModel)))
        let model = smart ? settings.data.smartModel : (cheap ? settings.data.cheapModel : settings.data.fastModel)
        var request = GeminiRequest(
            model: model,
            system: PromptBuilder.system(template: template, context: ctx) + PromptBuilder.languageLine(for: userText),
            turns: PromptBuilder.turns(history: history, userText: prompt, screenshot: attachShot ? shot?.jpeg : nil),
            thinkingLevel: smart ? settings.data.smartThinkingLevel : settings.data.thinkingLevel,
            // A corrected version of what they wrote has to fit in whole (it's thrown away when it's cut off).
            maxOutputTokens: smart || (fieldAtPress.map { max($0.text.count, $0.selected.count) } ?? 0) > 1000 ? 4096 : 1024
        )
        // Fast model: tight latency watchdog (then the cheap model). Cheap model: a looser one, then one fresh retry —
        // its latency varies a lot and a stuck request is usually fast the second time.
        if !smart { request.firstTokenTimeout = cheap ? Self.cheapFirstTokenTimeout : Self.talkFirstTokenTimeout }
        if cheap { request.thinkingLevel = "minimal" }   // "off" lets the model pick its own (slower) thinking
        state.modelNote = Self.modelNote(smart: smart, cheap: cheap, smartWanted: forced == .smart || ModelRouter.route(userText, mode: settings.data.modelTier) == .smart,
                                         smartUnavailable: smartUnavailable, reason: fastBlockedReason, until: ModelHealth.until(settings.data.fastModel))
        state.timings[smart ? "model: smart" : cheap ? "model: cheap" : "model: fast"] = 1

        applyVoiceSettings()
        tts.beginReply()
        teaching.replyStarted()
        var splitter = SentenceSplitter()
        var tags = TagParser()
        var full = ""
        var lastUsage: TokenUsage?
        var firstToken = true
        var firstSpeak = true
        var escalate = false
        var annotationTasks: [Task<Void, Never>] = []
        var tookAction = false
        var heldSpeech: [String] = []
        streaming = true
        defer { streaming = false }
        // Fast model: race the cheap model if it hasn't started answering within 1.5 s (Gemini is often overloaded);
        // whichever writes first is used.
        let winner = GeminiClient.HedgeWinner()
        // Free providers answer first when set up; racing Gemini against them would only burn quota.
        let viaFree = !gemini.providers.usable(for: request).isEmpty
        // Racing only helps between two Gemini models (two on-device answers at once would just slow both down).
        let hedge = !viaFree && state.hasGeminiKey && !OnDeviceModel.forced && !smart && !cheap && settings.data.cheapModel != model
        var servedBy: String?
        var backup = request
        backup.model = settings.data.cheapModel
        backup.thinkingLevel = "minimal"
        backup.firstTokenTimeout = Self.cheapFirstTokenTimeout
        let source = hedge ? gemini.hedgedStream(request, backup: backup, after: Self.hedgeAfter, winner: winner)
                           : gemini.stream(request)
        do {
            stream: for try await chunk in source {
                if Task.isCancelled { return }
                if firstToken, !chunk.text.isEmpty {
                    firstToken = false
                    state.timings["release→first token"] = Int((now - tReleased) * 1000)
                }
                if let u = chunk.usage { lastUsage = u }
                if let m = chunk.model { servedBy = m }
                for event in tags.push(chunk.text) {
                    switch event {
                    case .text(let t):
                        full += t
                        state.reply = full.trimmingCharacters(in: .whitespacesAndNewlines)
                        for s in splitter.push(t) {
                            if firstSpeak {
                                firstSpeak = false
                                state.timings["release→first chunk to tts"] = Int((now - tReleased) * 1000)
                            }
                            // "Sure thing" waits until something is really marked.
                            if turnWantsMark { heldSpeech.append(s) } else { speak(s) }
                        }
                    case .tag(.escalate) where !smart && !smartOff:
                        escalate = true
                        break stream
                    case .tag(let tag):
                        if DebugFlags.verbose { print("TAG \(tag)"); fflush(stdout) }
                        switch tag {
                        case .agent, .type, .replace, .setting, .timer, .stopwatch, .media: tookAction = true
                        default: break
                        }
                        if let t = handle(tag, screen: shot) { annotationTasks.append(t) }
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch let e as GeminiError where !smart && !cheap && full.isEmpty && Self.shouldFallBack(e) {
            // Fast model limited / overloaded / slow: answer with the cheap model, and keep using it for a while.
            ModelHealth.block(settings.data.fastModel, for: e)
            fastBlockedReason = Self.reason(e)
            state.timings["model: fast"] = nil
            Log.ai.notice("fast model fallback: \(e.localizedDescription, privacy: .public)")
            return await ask(userText: userText, shot: shot, inked: inked, tier: .fast, useCheap: true)
        } catch GeminiError.slow where cheap && full.isEmpty && !retried {
            Log.ai.notice("cheap model stalled; retrying once")
            state.timings["model: cheap"] = nil
            return await ask(userText: userText, shot: shot, inked: inked, tier: .fast, useCheap: true, retried: true)
        } catch let e as GeminiError where cheap && !useCheap && full.isEmpty && Self.shouldFallBack(e) {
            // The cheap model failed while we were avoiding the fast one: give the fast model one more try.
            Log.ai.notice("cheap model failed (\(e.localizedDescription, privacy: .public)); trying the fast model")
            state.timings["model: cheap"] = nil
            return await ask(userText: userText, shot: shot, inked: inked, tier: .fast, forceFast: true)
        } catch GeminiError.quotaUnavailable where smart && full.isEmpty {
            // The key's plan has no smart-model quota: answer with the fast model instead.
            smartUnavailable = true
            state.timings["model: smart"] = nil
            Log.ai.notice("smart model unavailable on this plan; falling back to fast")
            return await ask(userText: userText, shot: shot, inked: inked, tier: .fast)
        } catch let e as GeminiError where smart && full.isEmpty && Self.shouldFallBack(e) {
            // Busy or over its limit right now: an answer from the fast model beats an error.
            smartFailedNow = true
            state.timings["model: smart"] = nil
            Log.ai.notice("smart model failed (\(e.localizedDescription, privacy: .public)); answering with the fast one")
            return await ask(userText: userText, shot: shot, inked: inked, tier: .fast)
        } catch {
            if Task.isCancelled { return }
            if let u = lastUsage { usage.record(model: model, usage: u) }
            return show(message: Friendly.message(error))
        }
        if Task.isCancelled { return }
        let answeredBy = servedBy ?? winner.model ?? model
        if let servedBy { state.modelNote = Self.freeNote(servedBy) }
        if !smart, !cheap, answeredBy == model { ModelHealth.succeeded(model) }
        if hedge, answeredBy != model {
            // The fast model lost the race (slow/overloaded): skip it for a while so the next questions don't each
            // wait 1.5 s for it. It's re-tried after the backoff (10 min, doubling on repeated losses).
            ModelHealth.block(model, for: .slow(model))
            fastBlockedReason = Self.reason(.slow(model))
            state.timings["model: fast"] = nil
            state.timings["model: cheap (raced)"] = 1
            state.modelNote = "lite model answered first · fast model was slow"
        }
        var cost = 0.0
        if let u = lastUsage { cost = usage.record(model: answeredBy, usage: u) }

        if escalate {
            // Flash asked for help: hand the same turn to the smart model.
            Log.ai.notice("escalating to smart model")
            tts.stop()
            state.reply = "let me think about that properly…"
            speak("let me think about that.")
            return await ask(userText: userText, shot: shot, inked: inked, tier: .smart)
        }

        if let rest = splitter.finish() { heldSpeech.append(rest) }
        let markFailed = turnWantsMark && turnFind != nil && turnDrawings == 0 && !tookAction
        if !markFailed { heldSpeech.forEach { speak($0) } }
        if usage.meter.status() == .warning { Log.ai.info("daily budget at 80%") }

        // Safety nets for a forgotten [AGENT] tag: the reply promised to do something, or the user said yes to an
        // offer like "want me to open Spotify?".
        if !tookAction, ActionIntent.needsAgent(user: userText, reply: full) {
            Log.ai.notice("reply promised an action without [AGENT]; starting the task")
            _ = handle(.agent(task: userText), screen: shot)
        } else if !tookAction, let offer = history.last?.assistant,
                  ActionIntent.acceptedOffer(user: userText, previousReply: offer) {
            Log.ai.notice("user accepted an offer without [AGENT]; starting the task")
            let ask = history.last?.user ?? ""
            _ = handle(.agent(task: "Do what Sidekick offered: \"\(offer)\" (the user had asked: \"\(ask)\", and said \"\(userText)\")"), screen: shot)
        }

        if !tags.dropped.isEmpty { Log.ai.error("dropped tag(s) the app couldn't read: \(tags.dropped.joined(separator: ", "), privacy: .public)") }
        // Asked to mark something but nothing was drawn: mark the closest text, or say it wasn't found. Never just "sure".
        if markFailed, let find = turnFind {
            if !turnFound.boxes.isEmpty, let mapper = shot?.mapper {
                for (i, box) in turnFound.boxes.enumerated() { overlay.circle(FindText.screenRect(box, mapper: mapper), label: nil, traced: i == 0) }
                full = turnFound.partialReply
            } else if let near = FindText.closest(find.query, in: find.lines), let mapper = shot?.mapper {
                overlay.circle(FindText.screenRect(near.box, mapper: mapper), label: nil)
                full = "the closest I can find is \"\(near.text)\". is that the one?"
            } else {
                full = "I heard \"\(find.query)\", but I can't find that on your screen. say it once more?"
            }
            Log.app.notice("the ai drew nothing for a mark request; used the fallback")
            state.reply = full
            speak(full)
        }

        let turn = ConversationTurn(user: userText, assistant: full)
        history.append(turn)
        if !full.isEmpty { onTurnFinished?(turn, answeredBy, lastUsage, cost) }
        if history.count > PromptBuilder.maxHistory { history.removeFirst(history.count - PromptBuilder.maxHistory) }

        // Let snapping finish so the lesson knows exactly where to expect the click.
        for t in annotationTasks { await t.value }
        if Task.isCancelled { return }
        if teaching.replyFinished() {
            clicks.start { [weak self] p in self?.userClicked(p) }
        }
        if pendingSetting == nil { state.stepLabel = teaching.stepLabel }

        if state.reply.isEmpty, annotationTasks.isEmpty { return show(message: "hmm, i got nothing back. try again?") }
        finishTurn()
        // `shot` (and its JPEG) goes out of scope here — never persisted.
    }

    /// "groq/qwen/qwen3.8-27b" → "groq · qwen3.8-27b (free)".
    nonisolated static func freeNote(_ served: String) -> String {
        let parts = served.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return served }
        let name = parts[1].split(separator: "/").last.map(String.init) ?? parts[1]
        return "\(parts[0]) · \(name.replacingOccurrences(of: ":free", with: "")) (free)"
    }

    nonisolated static func reason(_ e: GeminiError) -> String {
        switch e {
        case .rateLimited: "fast model hit its free-tier limit"
        case .quotaUnavailable: "fast model isn't on your plan"
        case .slow: "fast model was slow"
        default: "fast model is busy"
        }
    }

    /// Short line under the bubble explaining a non-default model (nil when everything is normal).
    nonisolated static func modelNote(smart: Bool, cheap: Bool, smartWanted: Bool, smartUnavailable: Bool,
                                      reason: String, until: Date, now: Date = Date()) -> String? {
        if cheap {
            let secs = Int(until.timeIntervalSince(now).rounded(.up))
            return "lite model · \(reason.isEmpty ? "fast model busy" : reason)" + (secs > 0 && secs < 600 ? " · back in ~\(secs)s" : "")
        }
        if smartWanted, !smart, smartUnavailable { return "fast model · smart model isn't on your plan" }
        if smart { return "smart model" }
        return nil
    }

    nonisolated static func shouldFallBack(_ e: GeminiError) -> Bool {
        switch e {
        case .rateLimited, .quotaUnavailable, .slow: true
        case .http(let code, _): code == 429 || code >= 500
        default: false
        }
    }

    /// How long to prefer the cheap model after a fast-model failure.
    nonisolated static func blockDuration(_ e: GeminiError) -> TimeInterval {
        switch e {
        case .rateLimited(_, let s): TimeInterval(max(30, s ?? 60))
        case .quotaUnavailable: 3600
        case .slow: 600
        default: 120
        }
    }

    private var waitingToSay: [String] = []
    private var announcer: Task<Void, Never>?
    /// You're talking, or waiting for or hearing an answer.
    private var inConversation: Bool { pressActive || pipeline != nil || tts.isSpeaking || micBusyElsewhere() }

    /// Speaks + shows a short line (agent finished, etc.), once you're done talking and it isn't answering something.
    /// Suppressed entirely in quiet mode (unprompted).
    func announce(_ text: String) {
        if !inConversation, waitingToSay.isEmpty { return announceNow(text) }
        waitingToSay.append(text)
        guard announcer == nil else { return }
        announcer = Task { [weak self] in
            var waited = 0.0
            while let self, !self.waitingToSay.isEmpty {
                try? await Task.sleep(nanoseconds: 300_000_000)
                waited += 0.3
                if self.inConversation, waited < 90 { continue }
                waited = 0
                self.announceNow(self.waitingToSay.removeFirst())
            }
            self?.announcer = nil
        }
    }

    private func announceNow(_ text: String) {
        if settings.data.quietMode, isQuiet() { return }
        state.transcript = ""
        state.reply = text
        if !state.bubbleVisible { bubble.show(near: overlay.buddyPoint) }
        if settings.data.textOnly {
            state.phase = .idle
        } else {
            applyVoiceSettings()
            var splitter = SentenceSplitter()
            for s in splitter.push(text) { speak(s) }
            if let rest = splitter.finish() { speak(rest) }
        }
        hideBubble(after: 6)
    }

    // MARK: Tutorial

    /// Onboarding mini-task: the buddy circles the Apple menu and waits for the click.
    func tutorial() {
        endLesson()
        teaching = TeachingSession()
        teaching.onStep(n: 1, of: 2)
        let screen = NSScreen.screens[0]
        let target = CGPoint(x: screen.frame.minX + 20, y: screen.frame.maxY - NSStatusBar.system.thickness / 2)
        teaching.onTarget(TeachTarget(point: target, frame: CGRect(x: target.x - 14, y: target.y - 12, width: 28, height: 24), label: "the apple menu"))
        teaching.onWaitClick()
        _ = teaching.replyFinished()
        state.stepLabel = teaching.stepLabel
        overlay.demo()
        announce("let's try it. click the apple menu i'm circling.")
        tutorialActive = true
        clicks.start { [weak self] p in self?.userClicked(p) }
    }
    private var tutorialActive = false

    private func finishTurn() {
        if settings.data.textOnly || !tts.isSpeaking {
            state.phase = .idle
            hideBubble(after: 6)
        }
        pipeline = nil
    }

    /// Returns the annotation task (so the caller can await snapping) for drawing tags.
    private func handle(_ tag: OverlayTag, screen: ScreenContext?) -> Task<Void, Never>? {
        onTag?(tag)
        switch tag {
        case .point, .circle, .arrow, .highlight:
            guard let mapper = screen?.mapper else { return nil }
            turnDrawings += 1
            // "where is X": put the circle exactly on the words OCR found nearest the AI's spot.
            if let find = turnFind, !teaching.isActive {
                var spot: (y: Double, x: Double, label: String?)?
                if case .point(let y, let x, let label) = tag { spot = (y, x, label) }
                if case .circle(let y, let x, _, let label) = tag { spot = (y, x, label) }
                if let s = spot {
                    let box = FindText.snap(query: find.query, nearY: s.y, x: s.x, in: find.lines)
                        ?? s.label.flatMap { FindText.snap(query: $0, nearY: s.y, x: s.x, in: find.lines, maxDistance: 150) }
                    if let box {
                        Log.app.notice("ai circle snapped onto the text on screen")
                        overlay.circle(FindText.screenRect(box, mapper: mapper), label: nil)
                        return nil
                    }
                }
            }
            if state.timings["release→first annotation"] == nil {
                state.timings["release→first annotation"] = Int((now - tReleased) * 1000)
            }
            let overlay = overlay
            return Task { [weak self] in
                // In a lesson you move the mouse to click the target, so circles fade on their own there.
                let sticky = await MainActor.run { self?.teaching.isActive != true }
                if let target = await overlay.annotate(tag, mapper: mapper, stickyCircles: sticky) {
                    self?.teaching.onTarget(target)
                }
            }
        case .step(let n, let of):
            teaching.onStep(n: n, of: of)
            state.stepLabel = teaching.stepLabel
        case .waitClick:
            teaching.onWaitClick()
        case .escalate:
            break   // already on the smart model
        case .type(let text):
            onType?(text)
        case .timer, .stopwatch, .media, .notes:
            onIsland?(tag)
        case .replace(let text):
            if fieldAtPress?.cut == true {
                // Only the start of the text was sent along: putting this in its place would lose the rest.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                show(message: "that text is too long to replace safely. the new version is on your clipboard")
                return nil
            }
            let onReplace = onReplace
            let pressApp = fieldAtPress?.pid ?? pressFrontApp
            Task { [weak self] in
                guard let self else { return }
                let ok = await onReplace?(text, pressApp) == true
                Log.app.notice("replace ok=\(ok, privacy: .public) chars=\(text.count, privacy: .public)")
                if DebugFlags.verbose { print("REPLACE handled ok=\(ok) text=\(text.prefix(60))"); fflush(stdout) }
                if ok { return }
                if let pressApp, pressApp != 0, NSWorkspace.shared.frontmostApplication?.processIdentifier != pressApp {
                    // They switched apps: keep the corrected text safe on the clipboard instead of pasting it elsewhere.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self.show(message: "you switched apps — the corrected text is on your clipboard")
                } else {
                    self.onType?(text)   // no editable field: type it where the cursor is
                }
            }
        case .setting(let key, let value):
            if let change = SettingsMap.prepare(key: key, value: value, current: settings.data) {
                pendingSetting = change
                state.stepLabel = "say yes to \(change.description)"
            }
        case .agent(let task):
            let recent = history.suffix(4).map { "User: \($0.user)\nSidekick: \($0.assistant)" }.joined(separator: "\n")
            onAgent?(task, recent)
        }
        return nil
    }

    // MARK: Teaching

    private func userClicked(_ p: CGPoint) {
        let target = teaching.target
        switch teaching.click(at: p) {
        case .hit:
            clicks.stop()
            overlay.success(at: target?.point ?? p)
            if !settings.data.textOnly { tts.enqueue("nice!") }
            state.transcript = "✓ " + (teaching.stepLabel ?? "done")
            if tutorialActive {
                tutorialActive = false
                endLesson()
                announce("nice! now hold \(settings.data.pushToTalk.spoken), and ask me what's on your screen.")
                return
            }
            pipeline = Task { [weak self] in
                // Give the app a moment to react to the click before we look again.
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled else { return }
                await self?.continueLesson(note: "I clicked it. What's the next step?")
            }
        case .miss(let hints):
            guard let target else { return }
            if hints <= 3 { overlay.repoint(target) }
            if hints == 1, !settings.data.textOnly { tts.enqueue("not quite, it's over here.") }
        case .ignored:
            break
        }
    }

    /// Takes a fresh look at the screen and asks for the next lesson step.
    private func continueLesson(note: String) async {
        tReleased = now
        state.phase = .thinking
        state.reply = ""
        hideWork?.cancel()
        if !state.bubbleVisible { bubble.show(near: overlay.buddyPoint) }
        overlay.clearAnnotations()
        turnFind = nil
        turnWantsMark = false   // left over from before the lesson, it would hold back what's said
        turnDrawings = 0
        smartFailedNow = false
        let shot = try? await capturer.capture(readBrowserURL: settings.data.readBrowserURL)
        if Task.isCancelled { return }
        await ask(userText: note, shot: shot, inked: false)
    }

    private func endLesson() {
        teaching.end()
        clicks.stop()
        state.stepLabel = nil
    }

    /// Mid-lesson, an empty utterance shouldn't drop the click-wait.
    private func resumeLessonOr(_ fallback: () -> Void) {
        if teaching.phase == .waitingForClick {
            clicks.start { [weak self] p in self?.userClicked(p) }
            state.phase = .idle
            pipeline = nil
            hideBubble(after: 1)
        } else {
            fallback()
        }
    }

    /// Mutes speech for automated tests without touching the user's saved "text only" setting.
    var silenced = false

    /// Voice turns are always answered out loud (the user just spoke to us); typed chat never speaks.
    /// Quiet mode only holds back unprompted lines (see `announce`).
    private func speak(_ sentence: String) {
        guard !silenced, !settings.data.textOnly else { return }
        if state.phase != .speaking { state.phase = .speaking }
        tts.enqueue(MathText.clean(sentence).replacingOccurrences(of: "**", with: ""))
    }

    /// Settings → voice: say a short sample in the chosen voice.
    func previewVoice() {
        tts.stop()
        applyVoiceSettings()
        tts.beginReply()
        tts.enqueue("Hey! This is how I'll sound when we talk.")
        tts.enqueue("Pretty nice, right?")
    }

    private func applyVoiceSettings() {
        tts.apply(settings.data)
    }

    private func markFirstAudio() {
        guard tReleased > 0 else { return }
        let ms = Int((now - tReleased) * 1000)
        state.timings["release→first word"] = ms
        let summary = state.timings.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        Log.perf.notice("timings \(summary, privacy: .public)")
    }

    private func speechFinished() {
        guard !streaming, state.phase == .speaking else { return }
        state.phase = .idle
        hideBubble(after: 4)
    }

    /// Visual checks only (`-pointDemo`): show a notch message.
    func debugMessage(_ text: String) { show(message: text) }

    private func didntCatch() { show(message: "didn't catch that") }

    private func show(message: String) {
        pipeline = nil
        state.phase = .message(message)
        if !state.bubbleVisible { bubble.show(near: overlay.buddyPoint) }
        hideBubble(after: 3)
    }

    private func hideBubble(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.isBusy, !self.tts.isSpeaking else { return }
            self.bubble.hide()
            if case .message = self.state.phase { self.state.phase = .idle }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Whisper sometimes emits markers like "[BLANK_AUDIO]" or "(music)".
    /// Lone filler words and Whisper's classic silence hallucinations — not a question, so "didn't catch that".
    nonisolated static func isFillerOnly(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let fillers: Set<String> = ["and", "so", "um", "uh", "umm", "uhh", "hmm", "hm", "mm", "ah", "oh", "the", "a", "but", "like",
                                    "you", "thank you", "thanks for watching", "thank you for watching", "bye", "okay so", "and so",
                                    "subtitles by the amara.org community", "please subscribe"]
        return t.isEmpty || fillers.contains(t)
    }

    nonisolated static func cleanTranscript(_ s: String) -> String {
        var out = SentenceSplitter.stripTags(s)
        // Symbols Whisper invents from breaths/noise ("ॐ ॐ Hi…", "♪").
        out = out.replacingOccurrences(of: #"[ॐ♪♫♬✓●■◆★…]"#, with: " ", options: .regularExpression)
        // A few stray Devanagari characters inside an otherwise English sentence are noise, not Hindi.
        let letters = out.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let deva = letters.filter { (0x0900...0x097F).contains($0.value) }.count
        if deva > 0, deva <= 3, letters.count - deva >= 6 {
            out = String(String.UnicodeScalarView(out.unicodeScalars.filter { !(0x0900...0x097F).contains($0.value) }))
        }
        out = out.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        // Whisper often mishears the app's own name ("side cake", "side kick").
        out = out.replacingOccurrences(of: #"(?i)\bside[\s-]?(cake|kick|kik|keck|kic)s?\b"#, with: "Sidekick", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?i)\bhigh Sidekick\b"#, with: "Hi Sidekick", options: .regularExpression)
        // "Hi Sidekick WhatsApp" is a greeting, not the app (only when that's the whole sentence).
        out = out.replacingOccurrences(of: #"(?i)^\s*(hi|hey|hello)(,? Sidekick)?,?\s+whats\s?app[.!?]?\s*$"#,
                                       with: "$1$2, what's up?", options: .regularExpression)
        while let open = out.firstIndex(of: "("), let close = out[open...].firstIndex(of: ")") {
            out.removeSubrange(open...close)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .isEmpty ? "" : out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
