import AVFoundation
import SherpaOnnx

/// A loaded sherpa-onnx voice model. Only touched on `NeuralTTS.queue`.
final class NeuralVoiceModel: @unchecked Sendable {
    private let tts: OpaquePointer
    let sampleRate: Double
    let speakers: Int

    private init?(_ make: (inout SherpaOnnxOfflineTtsConfig, CStrings) -> Void) {
        let strings = CStrings()
        defer { strings.free() }
        var c = SherpaOnnxOfflineTtsConfig()
        c.model.num_threads = 4
        c.model.provider = strings["cpu"]
        c.max_num_sentences = 1
        make(&c, strings)
        guard let p = SherpaOnnxCreateOfflineTts(&c) else { return nil }
        tts = p
        sampleRate = Double(SherpaOnnxOfflineTtsSampleRate(p))
        speakers = Int(SherpaOnnxOfflineTtsNumSpeakers(p))
    }

    /// Kokoro (English): warm, natural voices such as "af_heart".
    static func kokoro(at dir: URL) -> NeuralVoiceModel? {
        NeuralVoiceModel { c, s in
            let f = { (n: String) in s[dir.appendingPathComponent(n).path] }
            c.model.kokoro.model = f("model.onnx")
            c.model.kokoro.voices = f("voices.bin")
            c.model.kokoro.tokens = f("tokens.txt")
            c.model.kokoro.data_dir = f("espeak-ng-data")
            c.model.kokoro.dict_dir = f("dict")
            c.model.kokoro.lexicon = s[dir.appendingPathComponent("lexicon-us-en.txt").path + "," + dir.appendingPathComponent("lexicon-zh.txt").path]
            c.model.kokoro.length_scale = 1.0
        }
    }

    /// Piper VITS (Hindi): "priyamvada", a soft Indian female voice.
    static func piper(at dir: URL, model: String) -> NeuralVoiceModel? {
        NeuralVoiceModel { c, s in
            let f = { (n: String) in s[dir.appendingPathComponent(n).path] }
            c.model.vits.model = f(model)
            c.model.vits.tokens = f("tokens.txt")
            c.model.vits.data_dir = f("espeak-ng-data")
            c.model.vits.noise_scale = 0.667
            c.model.vits.noise_scale_w = 0.8
            c.model.vits.length_scale = 1.0
        }
    }

    func generate(_ text: String, sid: Int, speed: Float) -> [Float] {
        var g = SherpaOnnxGenerationConfig()
        g.sid = Int32(max(0, min(sid, speakers - 1)))
        g.speed = speed
        g.silence_scale = 0.2
        guard let audio = text.withCString({ SherpaOnnxOfflineTtsGenerateWithConfig(tts, $0, &g, nil, nil) }) else { return [] }
        defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
        let a = audio.pointee
        guard a.n > 0, let p = a.samples else { return [] }
        return Array(UnsafeBufferPointer(start: p, count: Int(a.n)))
    }

    deinit { SherpaOnnxDestroyOfflineTts(tts) }

    /// Keeps C strings alive for the duration of model creation.
    final class CStrings {
        private var ptrs: [UnsafeMutablePointer<CChar>] = []
        subscript(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            ptrs.append(p)
            return UnsafePointer(p)
        }
        func free() { ptrs.forEach { Foundation.free($0) }; ptrs = [] }
    }
}

/// Soft, natural offline voices (Kokoro for English, Piper for Hindi), synthesized a sentence at a time
/// on a background queue and played gaplessly. `stop()` is instant. Falls back (via `SpeechOutput`) when
/// the models aren't installed or fail to load.
@MainActor
final class NeuralTTS {
    struct VoiceOption: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let label: String
        let sid: Int
    }

    /// Soft female Kokoro voices (speaker ids of kokoro-multi-lang-v1_0).
    static let voices: [VoiceOption] = [
        .init(name: "af_heart", label: "Heart — warm & soft", sid: 3),
        .init(name: "af_bella", label: "Bella — gentle, expressive", sid: 2),
        .init(name: "af_nicole", label: "Nicole — breathy, calm", sid: 6),
        .init(name: "af_sky", label: "Sky — light & airy", sid: 10),
        .init(name: "af_sarah", label: "Sarah — clear & friendly", sid: 9),
        .init(name: "af_aoede", label: "Aoede — smooth", sid: 1),
        .init(name: "bf_emma", label: "Emma — soft British", sid: 21),
        .init(name: "bf_lily", label: "Lily — light British", sid: 23),
    ]
    nonisolated static let defaultVoice = "af_heart"

    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekick/Voices", isDirectory: true)
    }
    nonisolated static var kokoroDir: URL { folder.appendingPathComponent("kokoro-multi-lang-v1_0", isDirectory: true) }
    nonisolated static var hindiDir: URL { folder.appendingPathComponent("vits-piper-hi_IN-priyamvada-medium", isDirectory: true) }
    nonisolated static let hindiModel = "hi_IN-priyamvada-medium.onnx"

    nonisolated static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: kokoroDir.appendingPathComponent("model.onnx").path)
    }
    nonisolated static var hindiInstalled: Bool {
        FileManager.default.fileExists(atPath: hindiDir.appendingPathComponent(hindiModel).path)
    }

    var onFirstAudio: (() -> Void)?
    var onFinished: (() -> Void)?
    var voice = defaultVoice
    /// 1 = normal speed.
    var speed: Float = 1.0
    var volume: Float = 1.0 { didSet { players.values.forEach { $0.volume = volume } } }
    /// The English model can't load (permanent) or audio output failed this reply; `SpeechOutput` then uses the Mac voice.
    var failed: Bool { modelFailed || audioFailed }
    private var modelFailed = false
    private var audioFailed = false

    private let queue = DispatchQueue(label: "sidekick.neural-tts", qos: .userInitiated)
    private let models = Models()
    private let engine = AVAudioEngine()
    private var players: [Double: AVAudioPlayerNode] = [:]
    private var generation = 0
    private var pending = 0
    private var started = false
    /// Hindi (Devanagari) replies use the Hindi voice; decided once per reply so it never switches mid-answer.
    private var replyHindi: Bool?
    private var idleStop: DispatchWorkItem?
    private var unloadWork: DispatchWorkItem?
    /// Buffers handed to a player and not played back yet, in order (resumed after an output change).
    private var inFlight: [Int: (buffer: AVAudioPCMBuffer, rate: Double)] = [:]
    private var nextBufferID = 0
    /// The voice model (~450 MB) is freed after this long without speech, and reloaded when the user starts talking.
    static var unloadAfter: TimeInterval {
        let v = LaunchFlags.double("voiceUnloadAfter")   // hidden, for testing
        return v > 0 ? v : 600
    }

    var isSpeaking: Bool { pending > 0 }

    init() {
        // Headphones/speakers changed: the engine stops and its graph is rebuilt; drop our players and
        // recreate them on the next sentence (otherwise the voice would go silent or fall back for good).
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.audioRouteChanged() }
        }
    }

    private func audioRouteChanged() {
        // Sentences scheduled but not heard yet. Taken out first, so the completion handlers that fire when the old
        // players stop are ignored.
        let unplayed = inFlight.sorted { $0.key < $1.key }.map(\.value)
        inFlight = [:]
        Log.app.info("audio output changed; rebuilding the voice player (\(unplayed.count) sentences to resume)")
        players.values.forEach { $0.stop(); engine.detach($0) }
        players = [:]
        if holdUntil != nil {
            // AirPods finished switching back while we were holding the first words: speak shortly.
            holdUntil = Date().addingTimeInterval(0.3)
            scheduleFlush()
        }
        guard !unplayed.isEmpty, pending > 0 else { return }
        // Headphones switching profile (AirPods after the mic closes) or a device change mid-reply: carry on with
        // what wasn't heard yet on the new output, instead of cutting the reply off.
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, gen == self.generation else { return }
            for item in unplayed { self.schedule(item, gen: gen) }
        }
    }

    // MARK: Bluetooth headsets

    /// When set, the first words of the next reply wait until then (see `holdFirstAudio`).
    private var holdUntil: Date?
    private var held: [(samples: [Float], rate: Double, gen: Int, loadFailed: Bool)] = []
    private var flushWork: DispatchWorkItem?

    /// The mic of a Bluetooth headset just closed. AirPods then switch from the call profile back to music quality
    /// about 2 s later, which restarts the audio output; words played across that switch crack or get cut. So the
    /// first words wait until the switch is over (or until we see it happen).
    func holdFirstAudio(for seconds: TimeInterval) {
        holdUntil = Date().addingTimeInterval(seconds)
        held = []
    }

    private func scheduleFlush() {
        flushWork?.cancel()
        guard let until = holdUntil else { return }
        let w = DispatchWorkItem { [weak self] in self?.flushHeld() }
        flushWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow), execute: w)
    }

    private func flushHeld() {
        holdUntil = nil
        flushWork = nil
        let items = held
        held = []
        for i in items { play(i.samples, rate: i.rate, gen: i.gen, loadFailed: i.loadFailed) }
    }

    /// Loads the English model and runs a tiny synthesis so the first real reply starts fast.
    func prewarm() {
        let models = models
        unloadWork?.cancel()
        queue.async {
            guard !models.englishLoaded, let m = models.english() else { return }
            _ = m.generate("Hi.", sid: 3, speed: 1)
            Log.app.info("neural voice ready (\(m.speakers) voices)")
        }
        if pending == 0 { scheduleUnload() }
    }

    func beginReply() {
        replyHindi = nil
        audioFailed = false   // an audio-device hiccup shouldn't switch to the Mac voice for good
    }

    func enqueue(_ sentence: String) {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if replyHindi == nil {
            replyHindi = Self.hindiInstalled && text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
        }
        let hindi = replyHindi ?? false
        let sid = Self.voices.first { $0.name == voice }?.sid ?? 3
        let speed = speed
        let gen = generation
        let models = models
        pending += 1
        idleStop?.cancel()
        unloadWork?.cancel()
        queue.async { [weak self] in
            let model = hindi ? (models.hindi() ?? models.english()) : models.english()
            let samples = model?.generate(text, sid: sid, speed: speed) ?? []
            let rate = model?.sampleRate ?? 24_000
            let loadFailed = model == nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.play(samples, rate: rate, gen: gen, loadFailed: loadFailed) }
            }
        }
    }

    func stop() {
        generation += 1
        pending = 0
        started = false
        replyHindi = nil
        inFlight = [:]
        // The headset hold is about the hardware, not this reply: it stays until it runs out (a reply that is
        // replaced right away, like the hand-off to the smart model, must still wait for the AirPods).
        held = []
        flushWork?.cancel(); flushWork = nil
        players.values.forEach { $0.stop() }
    }

    // MARK: Playback

    private func play(_ samples: [Float], rate: Double, gen: Int, loadFailed: Bool) {
        guard gen == generation else { return }
        if let until = holdUntil {
            if until > Date() {
                held.append((samples, rate, gen, loadFailed))
                if flushWork == nil { scheduleFlush() }
                return
            }
            holdUntil = nil
        }
        if loadFailed { modelFailed = true }
        guard !samples.isEmpty, let player = player(for: rate),
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return finishedOne(gen)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        guard startEngine() else { return finishedOne(gen) }
        // The first sentence of a reply: if the output only just woke up (speakers / Bluetooth headphones take a
        // moment), lead in with silence so the first words aren't swallowed.
        if !started {
            let lead = Self.leadIn(sinceEngineStart: Date().timeIntervalSince(engineStartedAt), bluetooth: Self.outputIsBluetooth())
            if lead > 0, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(lead * rate)) {
                silence.frameLength = silence.frameCapacity   // zero-filled
                player.scheduleBuffer(silence, completionHandler: nil)
            }
        }
        schedule((buffer, rate), gen: gen, on: player)
        if !started {
            started = true
            onFirstAudio?()
        }
    }

    /// Plays one sentence and counts it done once heard (ignored if it was taken back by an output change).
    private func schedule(_ item: (buffer: AVAudioPCMBuffer, rate: Double), gen: Int, on given: AVAudioPlayerNode? = nil) {
        guard let player = given ?? player(for: item.rate), startEngine() else { return finishedOne(gen) }
        let id = nextBufferID
        nextBufferID += 1
        inFlight[id] = item
        player.scheduleBuffer(item.buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.inFlight.removeValue(forKey: id) != nil else { return }
                    self.finishedOne(gen)
                }
            }
        }
        if !player.isPlaying { player.play() }
    }

    private var engineStartedAt = Date.distantPast

    /// Starts the audio output if needed (remembering when, for the lead-in). False if audio can't start.
    @discardableResult
    private func startEngine() -> Bool {
        idleStop?.cancel()
        guard !engine.isRunning else { return true }
        // A player node must be attached for the engine to start; make sure the Kokoro one exists.
        _ = player(for: 24_000)
        do {
            try engine.start()
            engineStartedAt = Date()
            return true
        } catch {
            Log.app.error("neural voice audio: \(error.localizedDescription, privacy: .public)")
            audioFailed = true
            return false
        }
    }

    /// Called when the user starts talking: wake the audio output now so it's ready when the reply arrives.
    func wakeAudio() { startEngine() }

    /// Silence before the first words, so output hardware that just woke up doesn't cut them off.
    nonisolated static func leadIn(sinceEngineStart t: TimeInterval, bluetooth: Bool) -> Double {
        let needed = bluetooth ? 0.6 : 0.3        // time hardware needs after the engine starts
        return max(0.08, needed - max(0, t))     // always a tiny cushion
    }

    /// The default output is Bluetooth (AirPods etc. take longest to wake).
    nonisolated static func outputIsBluetooth() -> Bool { isBluetooth(kAudioHardwarePropertyDefaultOutputDevice) }
    /// The default mic is Bluetooth (using it puts AirPods into the lower-quality call profile).
    nonisolated static func inputIsBluetooth() -> Bool { isBluetooth(kAudioHardwarePropertyDefaultInputDevice) }

    private nonisolated static func isBluetooth(_ selector: AudioObjectPropertySelector) -> Bool {
        var dev = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: selector,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return false }
        var transport = UInt32(0); size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private func finishedOne(_ gen: Int) {
        guard gen == generation, pending > 0 else { return }
        pending -= 1
        guard pending == 0 else { return }
        started = false
        onFinished?()
        // Release the audio device when quiet for a while.
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.pending == 0 else { return }
            self.engine.pause()
        }
        idleStop = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
        scheduleUnload()
    }

    private func scheduleUnload() {
        unloadWork?.cancel()
        let models = models, queue = queue
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.pending == 0 else { return }
            queue.async { models.unloadEnglish() }
            Log.app.info("natural voice unloaded after idle")
        }
        unloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.unloadAfter, execute: w)
    }

    private func player(for rate: Double) -> AVAudioPlayerNode? {
        if let p = players[rate] { return p }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return nil }
        let p = AVAudioPlayerNode()
        p.volume = volume
        engine.attach(p)
        engine.connect(p, to: engine.mainMixerNode, format: format)
        players[rate] = p
        return p
    }

    /// Lazily loaded models (queue-confined).
    private final class Models: @unchecked Sendable {
        private var en: NeuralVoiceModel?
        private var hi: NeuralVoiceModel?
        private var enTried = false, hiTried = false

        /// Frees the English model (it reloads on next use). Only after a successful load, so failures stay remembered.
        func unloadEnglish() {
            guard en != nil else { return }
            en = nil
            enTried = false
        }

        var englishLoaded: Bool { en != nil }

        func english() -> NeuralVoiceModel? {
            if !enTried {
                enTried = true
                en = NeuralVoiceModel.kokoro(at: NeuralTTS.kokoroDir)
                if en == nil { Log.app.error("couldn't load the Kokoro voice") }
            }
            return en
        }

        func hindi() -> NeuralVoiceModel? {
            if !hiTried {
                hiTried = true
                hi = NeuralVoiceModel.piper(at: NeuralTTS.hindiDir, model: NeuralTTS.hindiModel)
                if hi == nil { Log.app.error("couldn't load the Hindi voice") }
            }
            return hi
        }
    }
}

/// Picks the natural voice when it's installed and enabled, otherwise the Mac's built-in voice.
@MainActor
final class SpeechOutput {
    let system = SystemTTS()
    let neural = NeuralTTS()
    var useNatural = true

    var onFirstAudio: (() -> Void)? {
        didSet { system.onFirstAudio = onFirstAudio; neural.onFirstAudio = onFirstAudio }
    }
    var onFinished: (() -> Void)? {
        didSet { system.onFinished = onFinished; neural.onFinished = onFinished }
    }

    private var natural: Bool { useNatural && NeuralTTS.isInstalled && !neural.failed }
    var isSpeaking: Bool { system.isSpeaking || neural.isSpeaking || !heldSentences.isEmpty }

    func apply(_ d: SettingsData) {
        useNatural = d.naturalVoice
        neural.voice = d.naturalVoiceName
        // AVSpeech's ~0.5 is normal speed.
        neural.speed = max(0.7, min(1.4, d.ttsRate / 0.5))
        neural.volume = d.ttsVolume
        system.voiceIdentifier = d.ttsVoiceID
        system.rate = d.ttsRate
        system.pitch = d.ttsPitch
        system.volume = d.ttsVolume
    }

    func prewarm() {
        system.prewarm()
        if useNatural, NeuralTTS.isInstalled { neural.prewarm() }
    }

    /// Called when the user starts talking: reloads the voice in the background if it was freed while idle.
    /// On a Bluetooth headset the output isn't woken now: it would start in the call profile and be torn down
    /// when the mic closes.
    func warmNatural() {
        guard useNatural, NeuralTTS.isInstalled else { return }
        neural.prewarm()
        if !Self.bluetoothHeadset() { neural.wakeAudio() }
    }

    /// AirPods switch back from the call profile ~2 s after the mic closes (measured 1.8–2.1 s); speech waits
    /// that long so it isn't cut or crackly.
    static let headsetSwitchTime: TimeInterval = 2.4
    private var systemHoldUntil: Date?
    private var heldSentences: [String] = []
    private var systemFlush: DispatchWorkItem?

    nonisolated static func bluetoothHeadset() -> Bool { NeuralTTS.inputIsBluetooth() && NeuralTTS.outputIsBluetooth() }

    /// The push-to-talk mic just closed.
    func micStopped() {
        guard Self.bluetoothHeadset() else { return }
        neural.holdFirstAudio(for: Self.headsetSwitchTime)
        systemHoldUntil = Date().addingTimeInterval(Self.headsetSwitchTime)
        heldSentences = []
    }

    func beginReply() {
        system.beginReply()
        neural.beginReply()
    }

    func enqueue(_ sentence: String) {
        if natural { return neural.enqueue(sentence) }
        if let until = systemHoldUntil, until > Date() {
            heldSentences.append(sentence)
            if systemFlush == nil {
                let w = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.systemHoldUntil = nil
                    self.systemFlush = nil
                    let s = self.heldSentences
                    self.heldSentences = []
                    s.forEach { self.system.enqueue($0) }
                }
                systemFlush = w
                DispatchQueue.main.asyncAfter(deadline: .now() + until.timeIntervalSinceNow, execute: w)
            }
            return
        }
        systemHoldUntil = nil
        system.enqueue(sentence)
    }

    func stop() {
        // systemHoldUntil stays: see NeuralTTS.stop().
        systemFlush?.cancel(); systemFlush = nil
        heldSentences = []
        system.stop()
        neural.stop()
    }
}
