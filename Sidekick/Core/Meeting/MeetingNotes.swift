import AppKit
import Foundation
import Observation

/// "Take notes on this call": records your mic and the call's sound, transcribes every 30 s on this Mac, and when
/// you stop, writes notes (summary, decisions, action items) into the notch's notes tab. Only starts when you ask.
/// Audio is never saved — only the transcript and the notes.
@MainActor
@Observable
final class MeetingNotes {
    enum Phase: Equatable { case idle, recording(since: Date), writing }
    private(set) var phase: Phase = .idle
    private(set) var lines: [MeetingTranscript.Line] = []

    var isRecording: Bool { if case .recording = phase { return true }; return false }

    private let settings: AppSettings
    private let stt: WhisperKitSTT
    private let gemini: GeminiClient
    private let usage: UsageStore
    private let notes: QuickNotes
    private let island: IslandHub
    private let vocabulary: () -> String?
    private let mic = AudioCapture()
    private let system = SystemAudioCapture()
    private var loop: Task<Void, Never>?
    private var stopRequested = false
    /// Asked to start, and waiting for the call's sound (which can take a moment).
    private var starting = false
    /// When the audio that's being collected now began.
    private var chunkStart = Date()
    private var startedAt = Date()
    private var callApp: String?

    var chunkSeconds: TimeInterval = 30
    /// Lifecycle probe: count the audio instead of transcribing it (nothing is kept).
    var countOnly = false
    static let maxDuration: TimeInterval = 3 * 3600
    static let callEndGrace: TimeInterval = 20

    /// Called when notes are saved (the note's title) so the notch can offer to open them.
    var onSaved: ((String) -> Void)?

    init(settings: AppSettings, stt: WhisperKitSTT, gemini: GeminiClient, usage: UsageStore, notes: QuickNotes,
         island: IslandHub, vocabulary: @escaping () -> String?) {
        self.settings = settings
        self.stt = stt
        self.gemini = gemini
        self.usage = usage
        self.notes = notes
        self.island = island
        self.vocabulary = vocabulary
    }

    // MARK: Start / stop

    func start(callApp: String?) async {
        guard phase == .idle, !starting else { return }
        starting = true
        defer { starting = false }
        do { try mic.start() } catch {
            island.show(.init(kind: .hint(text: "can't take notes — no microphone"), duration: 5)); return
        }
        do { try await system.start() } catch {
            // Without the call's sound the notes would only have your side: say so, but keep going.
            Log.audio.error("meeting system audio failed: \(error.localizedDescription, privacy: .public)")
            island.show(.init(kind: .hint(text: "only hearing your mic — check screen recording permission"), duration: 6))
        }
        _ = mic.drain()
        _ = system.drain()
        startedAt = Date()
        chunkStart = startedAt
        self.callApp = callApp
        lines = []
        stopRequested = false
        phase = .recording(since: startedAt)
        island.setNotes(since: startedAt)
        if system.isRunning {
            island.show(.init(kind: .hint(text: "taking notes — let everyone know 👋"), duration: 5))
        }
        loop = Task { [weak self] in await self?.run() }
    }

    /// Stops and writes the notes.
    func stop() {
        guard isRecording else { return }
        stopRequested = true
    }

    /// Stops without writing anything (nothing is kept).
    func discard() {
        guard isRecording else { return }
        stopRequested = true
        lines = []
        loop?.cancel()
    }

    private func run() async {
        var nextFlush = Date().addingTimeInterval(chunkSeconds)
        var callGoneSince: Date?
        while !stopRequested, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Date().timeIntervalSince(startedAt) >= Self.maxDuration { stopRequested = true }
            // Started on a call: when the call has ended (for a while — talking to sidekick briefly hides it), wrap up.
            if callApp != nil {
                if island.call == nil {
                    callGoneSince = callGoneSince ?? Date()
                    if Date().timeIntervalSince(callGoneSince!) >= Self.callEndGrace { stopRequested = true }
                } else { callGoneSince = nil }
            }
            if Date() >= nextFlush {
                nextFlush = Date().addingTimeInterval(chunkSeconds)
                await flush()
            }
        }
        let cancelled = Task.isCancelled
        if !cancelled { await flush() }
        _ = mic.stop()
        await system.stop()
        island.setNotes(since: nil)
        if cancelled || lines.isEmpty {
            phase = .idle
            if !cancelled { island.show(.init(kind: .hint(text: "didn't catch anything to take notes on"), duration: 5)) }
            return
        }
        phase = .writing
        island.show(.init(kind: .hint(text: "writing your meeting notes…"), duration: 30))
        let title = await write()
        island.dismissAlert()
        phase = .idle
        lines = []
        onSaved?(title)
    }

    // MARK: Transcribing

    private func flush() async {
        let began = chunkStart
        chunkStart = Date()
        await transcribeChunk(mine: mic.drain(), theirs: system.drain(), offset: began.timeIntervalSince(startedAt))
    }

    private func transcribeChunk(mine: [Float], theirs: [Float], offset: TimeInterval) async {
        let turns = MeetingTranscript.turns(mic: mine, system: theirs)
        if countOnly {
            print("MEETING chunk mic=\(mine.count) system=\(theirs.count) turns=\(turns.count) phase=\(phase)"); fflush(stdout)
            return
        }
        let lang = settings.data.language.isEmpty ? nil : settings.data.language
        for t in turns {
            let samples = Array(t.speaker == .me ? mine[t.range] : theirs[t.range])
            guard let text = await transcribe(samples, language: lang), !text.isEmpty else { continue }
            let at = max(0, offset + Double(t.range.lowerBound) / AudioCapture.sampleRate)
            lines.append(.init(at: at, speaker: t.speaker, text: text))
        }
    }

    private func transcribe(_ samples: [Float], language: String?) async -> String? {
        let prompt = vocabulary()
        let raw: String
        if let cloud = await GroqSTT.tryTranscribe(samples, enabled: settings.data.cloudListening, language: language, prompt: prompt) {
            raw = cloud
        } else {
            guard await stt.isReady, let local = try? await stt.transcribe(samples, language: language, prompt: prompt) else { return nil }
            raw = local
        }
        let text = TalkCoordinator.cleanTranscript(raw)
        return MeetingTranscript.isNoise(text) ? nil : text
    }

    /// `-meetingProbe`: runs recorded audio through the real transcription and note writing, then deletes the note.
    func probe(mic mine: [Float], system theirs: [Float]) async -> (title: String, body: String)? {
        startedAt = Date().addingTimeInterval(-Double(max(mine.count, theirs.count)) / AudioCapture.sampleRate)
        lines = []
        await transcribeChunk(mine: mine, theirs: theirs, offset: 0)
        print("MEETING transcript:\n" + MeetingTranscript.render(lines)); fflush(stdout)
        guard !lines.isEmpty else { return nil }
        let title = await write()
        guard let note = notes.notes.first(where: { $0.title == title }) else { return nil }
        notes.remove(note)
        lines = []
        return (title, note.body)
    }

    /// `-meetingProbe`: checks the call's sound can be captured (2 s, discarded).
    func probeSystemAudio() async -> Int {
        do { try await system.start() } catch { print("MEETING system audio error: \(error)"); return -1 }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let n = system.drain().count
        await system.stop()
        return n
    }

    // MARK: Writing the notes

    /// Summarizes the transcript and saves a note. Returns the note's title.
    private func write() async -> String {
        let transcript = MeetingTranscript.render(lines)
        let df = DateFormatter(); df.dateFormat = "d MMM, HH:mm"
        let when = df.string(from: startedAt)
        let minutes = max(1, Int(Date().timeIntervalSince(startedAt) / 60))
        var body: String
        var title = "meeting · \(when)"
        // Long meetings: notes per part first, then one set of notes from those (fits any model, even on-device).
        let parts = MeetingTranscript.pieces(transcript, maxChars: 6_000)
        var material = transcript
        if parts.count > 1 {
            var partNotes: [String] = []
            for p in parts {
                if let n = await ask(MeetingTranscript.partPrompt, p) { partNotes.append(n) }
            }
            material = partNotes.joined(separator: "\n\n")
        }
        if !material.isEmpty, let notesText = await ask(MeetingTranscript.notesPrompt, material) {
            let (t, rest) = MeetingTranscript.splitTitle(notesText)
            if let t { title = "\(t) · \(when)" }
            body = rest
        } else {
            body = "couldn't write a summary this time (no ai answered) — the transcript is below."
        }
        let header = [callApp.map { "\($0.lowercased()) call" }, "\(minutes) min"].compactMap { $0 }.joined(separator: " · ")
        body = header + "\n\n" + body + "\n\n## transcript\n" + transcript
        var note = notes.create()
        note.title = title
        note.body = body
        notes.update(note)
        return title
    }

    private func ask(_ system: String, _ text: String) async -> String? {
        let req = GeminiRequest(model: settings.data.fastModel, system: system,
                                turns: [GeminiTurn(role: .user, text: text)], thinkingLevel: "minimal", maxOutputTokens: 1500)
        do {
            var out = ""
            var model: String?
            var u: TokenUsage?
            for try await c in gemini.stream(req) { out += c.text; model = c.model ?? model; if let cu = c.usage { u = cu } }
            if let u { usage.record(model: model ?? req.model, usage: u) }
            let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        } catch {
            Log.ai.notice("meeting notes: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// The pure parts of meeting notes: who spoke when, the transcript text, and splitting it for the ai.
enum MeetingTranscript {
    enum Speaker: Equatable, Sendable { case me, others }

    struct Line: Equatable, Sendable {
        var at: TimeInterval
        var speaker: Speaker
        var text: String
    }

    struct Turn: Equatable {
        var speaker: Speaker
        var range: Range<Int>
    }

    static let frame = Int(AudioCapture.sampleRate / 2)   // 0.5 s
    static let voiceLevel: Float = 0.01

    /// Splits a chunk into speaker turns. While the call's sound is playing it counts as them (your mic would only
    /// hear the speakers echo); otherwise your mic counts as you. Short silences stay inside a turn.
    static func turns(mic: [Float], system: [Float]) -> [Turn] {
        let n = max(mic.count, system.count)
        guard n >= frame else { return [] }
        func level(_ a: [Float], _ i: Int) -> Float {
            let lo = i * frame, hi = min(lo + frame, a.count)
            return lo < hi ? VAD.rms(a[lo..<hi]) : 0
        }
        var labels: [Speaker?] = []
        for i in 0..<(n / frame) {
            if level(system, i) > voiceLevel { labels.append(.others) }
            else if level(mic, i) > voiceLevel { labels.append(.me) }
            else { labels.append(nil) }
        }
        var out: [Turn] = []
        var current: Speaker?
        var start = 0, lastVoice = 0
        func close(at end: Int) {
            guard let s = current, end - start >= 2 else { return }   // ≥ 1 s of audio
            let limit = s == .me ? mic.count : system.count
            guard start * frame < limit else { return }
            out.append(Turn(speaker: s, range: (start * frame)..<min((end + 1) * frame, limit)))
        }
        for (i, l) in labels.enumerated() {
            if let l {
                if l != current {
                    close(at: lastVoice)
                    current = l
                    start = i
                }
                lastVoice = i
            } else if current != nil, i - lastVoice > 6 {   // 3 s of silence ends a turn
                close(at: lastVoice)
                current = nil
            }
        }
        close(at: lastVoice)
        return out
    }

    /// Whisper's usual inventions on near-silence.
    static func isNoise(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return t.count < 2 || ["thank you", "thanks for watching", "you", "bye", "thank you for watching", "subtitles by the amara org community"].contains(t)
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// "[00:31] them: …" lines; consecutive lines from the same speaker are joined.
    static func render(_ lines: [Line]) -> String {
        var merged: [Line] = []
        for l in lines {
            if let last = merged.last, last.speaker == l.speaker, l.at - last.at < 60 {
                merged[merged.count - 1].text += " " + l.text
            } else {
                merged.append(l)
            }
        }
        return merged.map { "[\(clock($0.at))] \($0.speaker == .me ? "you" : "them"): \($0.text)" }.joined(separator: "\n")
    }

    /// Cuts the transcript at line breaks into pieces of at most `maxChars`.
    static func pieces(_ text: String, maxChars: Int) -> [String] {
        var out: [String] = []
        var cur = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = String(line.prefix(maxChars))
            if !cur.isEmpty, cur.count + l.count + 1 > maxChars { out.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : "\n") + l
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// "title: Q3 launch sync\n## summary…" → ("Q3 launch sync", "## summary…").
    static func splitTitle(_ notes: String) -> (String?, String) {
        let lines = notes.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.lowercased().hasPrefix("title:") else { return (nil, notes) }
        let t = first.dropFirst(6).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "*#\"")))
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty ? nil : String(t.prefix(60)).lowercased(), rest)
    }

    static let partPrompt = """
    You take notes on part of a meeting transcript. "you" is the user; "them" is everyone else on the call.
    Write short bullet notes: what was discussed, decisions, action items (who does what, by when), and open questions.
    Bullets only. Be factual and never invent names, numbers or dates. Write in the transcript's language.
    """

    static let notesPrompt = """
    You write meeting notes from a meeting transcript (or from notes on its parts). "you" is the user; "them" is everyone
    else on the call. Output markdown, lowercase headings, in this exact shape:
    title: <3–6 word title>
    ## summary
    <2–4 sentences>
    ## key points
    - …
    ## decisions
    - … (write "- none" if there were none)
    ## action items
    - [ ] <who> — <what> (<when, if said>)
    ## open questions
    - … (leave this section out if there are none)
    Be factual and concise; never invent names, numbers or dates. Write in the transcript's language.
    """
}
