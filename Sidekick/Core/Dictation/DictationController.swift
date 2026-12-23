import AppKit

/// Hold Fn+Control to dictate into any app; double-tap for hands-free (tap again or 3 s of silence to stop).
/// Smart dictation matches the app's style (casual in chat, literal in code) and understands "scratch that" and
/// "make that shorter". Only voice edits and "polish with ai" call an ai model.
/// Circle something while holding the keys and Sidekick writes about it instead ("reply saying yes"), using the screen.
@MainActor
final class DictationController {
    enum Mode: Equatable { case idle, holding, handsFree, processing }

    private let state: AppState
    private let settings: AppSettings
    private let audio: AudioCapture
    private let stt: WhisperKitSTT
    private let gemini: GeminiClient
    private let usage: UsageStore
    let dictionary: PersonalDictionary
    private let inserter = TextInserter()
    private let watcher = CorrectionWatcher()
    private let hud: DictationHUD
    /// For circling while dictating (set by the app; nil in tests).
    weak var overlay: OverlayController?
    var capturer: ScreenCapturer?

    private(set) var mode: Mode = .idle
    /// Says why nothing is being typed (no microphone, speech model still loading).
    var onProblem: ((String) -> Void)?
    private var taps = TapCounter()
    private var startedAt: TimeInterval = 0
    private var lastVoiceAt: TimeInterval = 0
    private var heardVoice = false
    private var work: Task<Void, Never>?
    /// What we typed last, so "scratch that" / "make that shorter" can find it again.
    private var lastInsert: (result: TextInserter.Result, at: TimeInterval)?
    static let editWindow: TimeInterval = 120

    /// Lets the talk coordinator know the mic is busy.
    var isBusy: Bool { mode != .idle }

    /// UI tests: transcribe but never type into another app.
    var dryRun = false
    private(set) var lastDryRunText: String?

    static let silenceStop: TimeInterval = 3
    static let noSpeechStop: TimeInterval = 8
    static let voiceLevel: Float = 0.08

    init(state: AppState, settings: AppSettings, audio: AudioCapture, stt: WhisperKitSTT, gemini: GeminiClient, usage: UsageStore, dictionary: PersonalDictionary) {
        self.state = state
        self.settings = settings
        self.audio = audio
        self.stt = stt
        self.gemini = gemini
        self.usage = usage
        self.dictionary = dictionary
        self.hud = DictationHUD(state: state)
        watcher.onLearn = { [weak dictionary] w, r in dictionary?.learn(wrong: w, right: r) }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func handle(_ e: HotkeyEvent) {
        switch (e, mode) {
        case (.armed, .idle):
            startRecording()
        case (.armed, .handsFree):
            break   // a tap while hands-free stops it (on .tap below)
        case (.began, .idle) where !audio.isRunning:
            break   // the microphone didn't start (already said so): don't pretend to listen
        case (.began, .idle), (.began, .holding):
            if mode != .holding { overlay?.beginInkCapture(modifiers: settings.data.dictateKeys) }
            mode = .holding
            showHUD(handsFree: false)
        case (.ended, .holding):
            finish(strokes: overlay?.endInkCapture() ?? [])
        case (.tap, .handsFree):
            finish()
        case (.tap, .idle):
            // Quick tap: maybe the first half of a double-tap.
            if taps.tap(at: now) >= 2 {
                taps.reset()
                startRecording()
                guard audio.isRunning else { return }
                mode = .handsFree
                showHUD(handsFree: true)
            } else {
                stopAudio()
            }
        case (.cancelled, .idle):
            stopAudio()
        default:
            break
        }
    }

    private func startRecording() {
        guard !audio.isRunning else { return }
        do { try audio.start() } catch {
            Log.audio.error("dictation audio failed: \(error.localizedDescription, privacy: .public)")
            onProblem?("i can't hear the microphone — check sound settings")
            return
        }
        startedAt = now
        heardVoice = false
        audio.onLevel = { [weak self] lvl in self?.levelChanged(lvl) }
    }

    private func levelChanged(_ lvl: Float) {
        state.dictationLevel = lvl
        guard mode == .handsFree else { return }
        let t = now
        if lvl >= Self.voiceLevel { heardVoice = true; lastVoiceAt = t }
        if (heardVoice && t - lastVoiceAt >= Self.silenceStop) || (!heardVoice && t - startedAt >= Self.noSpeechStop) {
            finish()
        }
    }

    /// Stops the mic and gives the level callback back to the talk pipeline.
    private func stopAudio() {
        audio.stop()
        audio.onLevel = { [weak state] lvl in state?.level = lvl }
    }

    private func showHUD(handsFree: Bool) {
        state.dictation = handsFree ? .handsFree : .holding
        hud.show()
    }

    /// The microphone went away while dictating: type what was said until then. (Waiting for more would block talking too.)
    func microphoneLost() {
        switch mode {
        case .holding: finish(strokes: overlay?.endInkCapture() ?? [])
        case .handsFree: finish()
        case .idle, .processing: break
        }
    }

    private func finish(strokes: [[CGPoint]] = []) {
        let samples = audio.stop()
        audio.onLevel = { [weak state] lvl in state?.level = lvl }
        mode = .processing
        state.dictation = .processing
        work = Task { [weak self] in
            await self?.process(samples, strokes: strokes)
            guard !Task.isCancelled else { return }   // cancelled: a new dictation may be on already
            self?.mode = .idle
            self?.state.dictation = .idle
            self?.hud.hide()
        }
    }

    func cancel() {
        work?.cancel()
        if mode == .holding { _ = overlay?.endInkCapture() }
        if audio.isRunning { stopAudio() }
        mode = .idle
        state.dictation = .idle
        hud.hide()
    }

    private func process(_ samples: [Float], strokes: [[CGPoint]] = []) async {
        let trimmed = VAD.trimSilence(samples)
        guard trimmed.count >= Int(AudioCapture.sampleRate * 0.25) else { return }
        let lang = settings.data.language.isEmpty ? nil : settings.data.language
        let raw: String
        if let cloud = await GroqSTT.tryTranscribe(trimmed, enabled: settings.data.cloudListening, language: lang,
                                                   prompt: dictionary.promptWords) {
            raw = cloud
        } else {
            guard await stt.isReady else {
                if !Task.isCancelled { onProblem?("getting my ears ready — try that again in a moment") }
                return
            }
            guard let local = try? await stt.transcribe(trimmed, language: lang, prompt: dictionary.promptWords) else {
                if !Task.isCancelled { onProblem?("i couldn't understand that one — try again?") }
                return
            }
            raw = local
        }
        var text = TalkCoordinator.cleanTranscript(raw)
        guard text.count >= 2, !Task.isCancelled else { return }
        text = dictionary.apply(TextCleaner.clean(text))
        if !strokes.isEmpty, !dryRun {
            await writeAboutCircled(instruction: text, strokes: strokes)
            return
        }
        let smart = settings.data.smartDictation
        if smart, let command = DictationCommand.parse(text), !dryRun, await perform(command) { return }
        if smart { text = DictationCommand.dropScratched(text) }
        guard !text.isEmpty else { return }
        let style = smart ? DictationStyle.of(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) : .document
        if settings.data.polishDictation, !dryRun { text = await polish(text, style: style) }
        text = style.apply(text)
        if dryRun { lastDryRunText = text; return }
        guard !Task.isCancelled, let result = await inserter.insert(text) else { return }
        lastInsert = (result, now)
        watcher.watch(result)
    }

    /// The last thing we typed, if it's recent and still exactly where we put it — selected, ready to change.
    private func selectLastInsert() -> String? {
        guard let last = lastInsert, now - last.at <= Self.editWindow else { return nil }
        return inserter.selectInserted(last.result)
    }

    /// Runs a voice edit. Returns false when there's nothing to edit, so the words get typed as normal dictation.
    private func perform(_ command: DictationCommand) async -> Bool {
        switch command {
        case .scratch(let phrase):
            guard selectLastInsert() != nil else {
                // "never mind" with nothing to undo is just words; "scratch that" never gets typed.
                if DictationCommand.softScratch.contains(phrase) { return false }
                NSSound.beep(); return true
            }
            await inserter.deleteSelection()
            lastInsert = nil
            return true
        case .rewrite(let instruction):
            // Your selection first; otherwise what you just dictated (selected now).
            let selected: String
            if let sel = TextInserter.currentSelection(), !sel.trimmingCharacters(in: .whitespaces).isEmpty { selected = sel }
            else if let ours = selectLastInsert() { selected = ours }
            else { return false }
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let target = selected.trimmingCharacters(in: .whitespaces)
            guard var edited = await rewrite(target, instruction: instruction) else { NSSound.beep(); return true }
            // The ai took a few seconds: only replace if exactly that text is still selected (never a whole field).
            guard TextInserter.currentSelection() == selected else { NSSound.beep(); return true }
            if selected.hasPrefix(" "), !edited.hasPrefix(" ") { edited = " " + edited }
            if await inserter.replace(with: edited, expectedApp: pid) { lastInsert = nil }
            return true
        }
    }

    /// Circled while dictating: the ai looks at what's circled and writes what was asked ("reply saying yes",
    /// "summarize this"), typed where the user is writing. Beeps (and types nothing) if it fails.
    private func writeAboutCircled(instruction: String, strokes: [[CGPoint]]) async {
        let style = DictationStyle.of(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        guard let capturer, let raw = try? await capturer.capture(readBrowserURL: false), !Task.isCancelled else { NSSound.beep(); return }
        let shot = await Task.detached(priority: .userInitiated) { ScreenCapturer.burnInk(strokes, into: raw) }.value
        let area = MarkerLoop.describe(strokes, mapper: shot.mapper)
        var req = Self.writeRequest(instruction: instruction, area: area, style: style, jpeg: shot.jpeg, model: settings.data.fastModel)
        req.firstTokenTimeout = TalkCoordinator.talkFirstTokenTimeout
        Log.audio.notice("dictation: writing about a circled area")
        guard let out = await collect(req, timeout: 20), !out.isEmpty, !Task.isCancelled else { NSSound.beep(); return }
        guard let result = await inserter.insert(style.apply(out)) else { return }
        lastInsert = (result, now)
    }

    /// The request for writing about a circled area (kept separate so it can be checked).
    nonisolated static func writeRequest(instruction: String, area: String?, style: DictationStyle, jpeg: Data, model: String) -> GeminiRequest {
        let place = area.map { " around \($0) on the 0–1000 screenshot scale" } ?? ""
        return GeminiRequest(
            model: model,
            system: "You write text for the user, to be typed into the text field they're in. The screenshot shows their screen; they circled something on it (drawn in red\(place)). Use what's inside the circle as the subject: reply to it, summarize it, explain it, translate it, answer it, or whatever their spoken instruction asks. Write it as the user, ready to send or keep. Reply in the language of their instruction. \(style.polishHint) Output ONLY the text to type: no quotes, no preamble, no notes.",
            turns: [GeminiTurn(role: .user, text: "Instruction: \(instruction)", jpeg: jpeg)],
            thinkingLevel: "minimal",
            maxOutputTokens: 1024
        )
    }

    /// "make that shorter" applied to `text` by the ai (free providers, Gemini, or on-device). nil on failure.
    private func rewrite(_ text: String, instruction: String) async -> String? {
        let req = GeminiRequest(
            model: settings.data.cheapModel,
            system: "You edit text for the user. Apply their instruction to the text and output ONLY the edited text — no quotes, no notes. Keep their meaning and voice unless the instruction says otherwise.",
            turns: [GeminiTurn(role: .user, text: "Instruction: \(instruction)\n\nText:\n\(text)")],
            thinkingLevel: "minimal",
            maxOutputTokens: 1024
        )
        let out = await collect(req, timeout: 10)
        return out?.isEmpty == false ? out : nil
    }

    /// Streams a request to the end with a timeout. nil on error or timeout.
    private func collect(_ req: GeminiRequest, timeout: Double) async -> String? {
        let gemini = gemini
        let task = Task { () -> (String, TokenUsage?, String?) in
            var out = ""
            var u: TokenUsage?
            var model: String?
            for try await c in gemini.stream(req) { out += c.text; if let cu = c.usage { u = cu }; if let m = c.model { model = m } }
            return (out, u, model)
        }
        let timer = Task { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)); task.cancel() }
        defer { timer.cancel() }
        guard let (out, u, model) = try? await task.value else { return nil }
        if let u { usage.record(model: model ?? req.model, usage: u) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Optional ai cleanup with a short timeout; falls back to the local text.
    private func polish(_ text: String, style: DictationStyle) async -> String {
        let req = GeminiRequest(
            model: settings.data.cheapModel,
            system: "You clean up dictated text. Fix punctuation, capitalization and obvious grammar slips, and drop false starts. Keep the wording, tone and language (including Hinglish). \(style.polishHint) Output only the cleaned text, nothing else.",
            turns: [GeminiTurn(role: .user, text: text)],
            thinkingLevel: "minimal",
            maxOutputTokens: 1024
        )
        let cleaned = await collect(req, timeout: 3) ?? ""
        return cleaned.isEmpty ? text : cleaned
    }

    /// Screen-aware writing: the talk model emitted [TYPE text="..."].
    func type(_ text: String) {
        Task { [inserter] in _ = await inserter.insert(text) }
    }

    /// Replaces the user's selection / focused field (e.g. with a spelling- and grammar-corrected version).
    func replace(_ text: String, expectedApp: pid_t?) async -> Bool {
        await inserter.replace(with: text, expectedApp: expectedApp)
    }
}

/// Small pill at the bottom-center of the screen with live waveform bars.
@MainActor
final class DictationHUD {
    private let panel: NSPanel
    private var shown = false
    static let size = CGSize(width: 180, height: 44)

    init(state: AppState) {
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = DebugFlags.capturable ? .readOnly : .none
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: DictationHUDView(state: state))
    }

    func show() {
        let screen = NSScreen.real(at: NSScreen.pointer) ?? NSScreen.focused
        let vf = screen.visibleFrame
        shown = true
        panel.setFrameOrigin(CGPoint(x: vf.midX - Self.size.width / 2, y: vf.minY + 28))
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func hide() {
        shown = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.CA.fadeFast
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Not if it was shown again while fading out.
            MainActor.assumeIsolated { if let self, !self.shown { self.panel.orderOut(nil) } }
        })
    }
}

import SwiftUI

private struct DictationHUDView: View {
    let state: AppState
    private let weights: [CGFloat] = [0.5, 0.8, 1.0, 0.75, 0.55, 0.9, 0.6]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: state.dictation == .processing ? "text.cursor" : "mic.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            HStack(spacing: 3) {
                ForEach(weights.indices, id: \.self) { i in
                    Capsule()
                        .fill(.white.opacity(0.9))
                        .frame(width: 3, height: barHeight(i))
                }
            }
            .animation(.easeOut(duration: 0.08), value: state.dictationLevel)
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.8))
        }
        .padding(.horizontal, 14)
        .frame(width: DictationHUD.size.width, height: DictationHUD.size.height)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state.dictation {
        case .handsFree: "hands-free"
        case .processing: "typing…"
        default: "dictating"
        }
    }

    private func barHeight(_ i: Int) -> CGFloat {
        guard state.dictation != .processing else { return 4 }
        return 4 + CGFloat(state.dictationLevel) * 18 * weights[i]
    }
}
