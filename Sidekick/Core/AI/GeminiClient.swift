import Foundation

/// One content turn for the Gemini REST API.
struct GeminiTurn: Sendable {
    enum Role: String, Sendable { case user, model }
    var role: Role
    var text: String
    var jpeg: Data? = nil
    /// Extra inline parts (attached images, PDFs).
    var inline: [InlinePart] = []
}

struct InlinePart: Sendable, Equatable {
    var mimeType: String
    var data: Data
}

struct GeminiRequest: Sendable {
    var model: String
    var system: String
    var turns: [GeminiTurn]
    /// "off" omits thinkingConfig; otherwise sent as thinkingLevel.
    var thinkingLevel: String
    var maxOutputTokens: Int = 1024
    /// Give up if no text arrives within this many seconds (talk latency guard).
    var firstTokenTimeout: TimeInterval? = nil
    /// Background job (memory notes, chat titles): stays on Gemini so it doesn't spend the free providers'
    /// per-minute / per-day limits that voice and chat need.
    var background = false
}

enum GeminiError: LocalizedError, Equatable {
    case missingKey
    case http(Int, String)
    case badResponse
    case modelNotFound(String)
    /// The key's plan has no quota for this model at all (e.g. Pro on the free tier).
    case quotaUnavailable(String)
    /// A temporary free-tier limit; the server says when to retry.
    case rateLimited(String, retryAfter: Int?)
    /// No first token within the latency budget.
    case slow(String)

    var errorDescription: String? {
        switch self {
        case .missingKey: "add your gemini api key in settings first"
        case .http(429, _): "gemini is rate-limiting us, give it a moment"
        case .http(401, _), .http(403, _): "gemini didn't accept the api key"
        case .http(let code, _) where code >= 500: "gemini is having a moment, try again"
        case .http(let code, let msg): "gemini error \(code): \(msg.prefix(120))"
        case .badResponse: "got a weird reply from gemini"
        case .modelNotFound(let m): "model \"\(m)\" wasn't found, check the model id in settings"
        case .quotaUnavailable(let m): "your gemini plan doesn't include \(m) — enable billing or pick another model in settings"
        case .slow(let m): "\(m) is too slow right now — try again"
        case .rateLimited(let m, let s): "hit the free-tier limit for \(m)" + (s.map { " — try again in \($0)s" } ?? " — try again in a minute")
        }
    }
}

/// Minimal Gemini REST client with SSE streaming. No SDK.
actor GeminiClient {
    static let base = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!
    private let session: URLSession
    private let apiKey: @Sendable () -> String?
    /// Free providers tried before Gemini for plain text/image requests.
    nonisolated let providers: ProviderRegistry
    /// Lowest thinking level each model accepts (learned from 400s and kept across launches, so a rejected level
    /// costs one wasted request ever, not one per launch).
    private var thinkingOverride: [String: String] = UserDefaults.standard.dictionary(forKey: "thinking.learned") as? [String: String] ?? [:]

    static let thinkingLadder = ["minimal", "low", "medium", "high"]

    /// The next level to try after `level` was rejected (nil = send no thinking config).
    nonisolated static func nextThinking(after level: String) -> String? {
        guard let i = thinkingLadder.firstIndex(of: level), i + 1 < thinkingLadder.count else { return nil }
        return thinkingLadder[i + 1]
    }

    func effectiveThinking(model: String, requested: String) -> String {
        Self.atLeast(requested, thinkingOverride[model])
    }

    /// The requested level, raised to the model's minimum when it's lower ("off" stays off).
    nonisolated static func atLeast(_ requested: String, _ minimum: String?) -> String {
        guard let minimum, let r = thinkingLadder.firstIndex(of: requested) else { return requested }
        guard let m = thinkingLadder.firstIndex(of: minimum) else { return minimum }   // the model takes no thinking config
        return thinkingLadder[max(r, m)]
    }

    func learnThinking(model: String, level: String) {
        thinkingOverride[model] = level
        UserDefaults.standard.set(thinkingOverride, forKey: "thinking.learned")
    }

    /// Classifies an error body: is this "no quota at all on this plan" (don't retry, fall back)?
    /// "Please retry in 48.27s." → 49
    nonisolated static func retryAfter(_ msg: String) -> Int? {
        guard let r = msg.range(of: #"retry in ([0-9.]+)s"#, options: .regularExpression) else { return nil }
        let num = msg[r].replacingOccurrences(of: "retry in ", with: "").replacingOccurrences(of: "s", with: "")
        return Double(num).map { Int($0.rounded(.up)) }
    }

    nonisolated static func isPlanQuota(_ msg: String) -> Bool {
        // Only a hard zero means "not on this plan"; other free-tier 429s are temporary limits.
        msg.lowercased().contains("limit: 0")
    }

    init(apiKey: @escaping @Sendable () -> String?, providers: ProviderRegistry = ProviderRegistry()) {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg)
        self.apiKey = apiKey
        self.providers = providers
    }

    /// Opens a TLS connection early so the real request skips the handshake.
    func preconnect() async {
        guard let key = apiKey() else { return }
        var req = URLRequest(url: Self.base.appendingPathComponent("models"))
        req.httpMethod = "HEAD"
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        _ = try? await session.data(for: req)
    }

    /// Validates a key (and that the model exists) without generating tokens.
    func validate(key: String, model: String) async throws {
        var req = URLRequest(url: Self.base.appendingPathComponent("models/\(model)"))
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw GeminiError.modelNotFound(model) }
        guard code == 200 else { throw GeminiError.http(code, Self.message(from: data)) }
    }

    /// Non-streaming `generateContent` with a raw JSON body (agents / function calling).
    /// Raw in, raw out, so model parts (incl. thought signatures) round-trip unchanged.
    func generateRaw(model: String, body: Data, timeout: TimeInterval = 60) async throws -> Data {
        guard let key = apiKey(), !key.isEmpty else { throw GeminiError.missingKey }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: Self.base.appendingPathComponent("models/\(model):generateContent"))
            req.httpMethod = "POST"
            req.timeoutInterval = timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            req.httpBody = body
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { return data }
            if code == 404 { throw GeminiError.modelNotFound(model) }
            let msg = Self.message(from: data)
            if code == 429, Self.isPlanQuota(msg) { throw GeminiError.quotaUnavailable(model) }
            if code == 429, let wait = Self.retryAfter(msg), wait > 3 { throw GeminiError.rateLimited(model, retryAfter: wait) }
            if (code == 429 || code >= 500), attempt < 2 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(500_000_000 * (1 << attempt)))
                continue
            }
            throw GeminiError.http(code, Self.message(from: data))
        }
    }

    /// Runs a request to completion and returns the whole text (for background jobs).
    nonisolated func complete(_ request: GeminiRequest) async throws -> (text: String, usage: TokenUsage?) {
        var out = ""
        var usage: TokenUsage?
        for try await c in stream(request) {
            out += c.text
            if let u = c.usage { usage = u }
        }
        return (out, usage)
    }

    /// Streams an answer: each free provider that has a key (and isn't cooling down) gets a turn first, then Gemini.
    /// A provider that fails before writing anything is skipped for a while and the next one answers.
    /// Apple's on-device model is the last resort: with no Gemini key, or when Gemini can't be reached (offline).
    nonisolated func stream(_ request: GeminiRequest) -> AsyncThrowingStream<GeminiChunk, Error> {
        if OnDeviceModel.forced { return OnDeviceModel.stream(request) }
        let hasGemini = !(apiKey() ?? "").isEmpty
        let chain = request.background && hasGemini ? [] : providers.usable(for: request)
        guard !chain.isEmpty else {
            if !hasGemini { return OnDeviceModel.stream(request) }   // explains what's missing if it can't run
            return geminiThenOnDevice(request)
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var lastError: Error?
                for p in chain {
                    var wrote = false
                    do {
                        // An empty reply is usually a one-off model glitch: ask the same provider once more.
                        for attempt in 0..<2 {
                            for try await chunk in self.providerStream(request, p) {
                                if !chunk.text.isEmpty { wrote = true }
                                if wrote || chunk.usage == nil { continuation.yield(chunk) }
                            }
                            if wrote { break }
                            Log.ai.notice("\(p.kind.name, privacy: .public) sent an empty reply (attempt \(attempt + 1))")
                        }
                        if wrote { self.providers.succeeded(p.kind); continuation.finish(); return }
                        throw ProviderError.empty(p.kind)
                    } catch {
                        if Task.isCancelled || error is CancellationError { continuation.finish(throwing: CancellationError()); return }
                        if wrote { continuation.finish(throwing: error); return }
                        Log.ai.notice("\(p.kind.name, privacy: .public) failed, moving on: \(error.localizedDescription, privacy: .public)")
                        self.providers.failed(p.kind, error: error)
                        lastError = error
                    }
                }
                let fallback = hasGemini ? self.geminiThenOnDevice(request)
                    : OnDeviceModel.isReady ? OnDeviceModel.stream(request) : nil
                guard let fallback else { continuation.finish(throwing: lastError ?? GeminiError.missingKey); return }
                do {
                    for try await chunk in fallback { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Gemini, or the on-device model when Gemini can't be reached at all (no network) before writing anything.
    nonisolated func geminiThenOnDevice(_ request: GeminiRequest) -> AsyncThrowingStream<GeminiChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var wrote = false
                do {
                    for try await chunk in self.geminiStream(request) {
                        if !chunk.text.isEmpty { wrote = true }
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    guard !wrote, error is URLError, OnDeviceModel.isReady, !Task.isCancelled else {
                        continuation.finish(throwing: error); return
                    }
                    Log.ai.notice("gemini unreachable, answering on-device")
                    do {
                        for try await chunk in OnDeviceModel.stream(request) { continuation.yield(chunk) }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated func geminiStream(_ request: GeminiRequest) -> AsyncThrowingStream<GeminiChunk, Error> {
        AsyncThrowingStream { continuation in
            let gotText = OnceFlag()
            let task = Task {
                do {
                    try await self.run(request, into: continuation, onText: { _ = gotText.claim() })
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // Latency guard: no text in time → cancel and report "slow" so the caller can fall back.
            let watchdog: Task<Void, Never>? = request.firstTokenTimeout.map { limit in
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                    if !Task.isCancelled, gotText.claim() {
                        task.cancel()
                        continuation.finish(throwing: GeminiError.slow(request.model))
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel(); watchdog?.cancel() }
        }
    }

    /// Which model won a hedged stream (set when the first text arrives).
    final class HedgeWinner: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        var model: String? { lock.lock(); defer { lock.unlock() }; return value }
        /// First caller wins.
        func claim(_ m: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if value == nil { value = m; return true }
            return value == m
        }
    }

    /// Hedged request for low latency: starts `primary`; if it hasn't produced text after `after` seconds (or fails
    /// first), also starts `backup`. Whichever streams text first is used and the other is cancelled. If both fail
    /// before any text, the primary's error is thrown (so callers' fallback logic still sees why).
    nonisolated func hedgedStream(_ primary: GeminiRequest, backup: GeminiRequest, after: TimeInterval,
                                  winner: HedgeWinner) -> AsyncThrowingStream<GeminiChunk, Error> {
        AsyncThrowingStream { continuation in
            let state = HedgeState()
            @Sendable func runOne(_ req: GeminiRequest, isPrimary: Bool) -> Task<Void, Never> {
                Task {
                    do {
                        for try await chunk in self.stream(req) {
                            if Task.isCancelled { return }
                            if !chunk.text.isEmpty || winner.model == req.model {
                                guard winner.claim(req.model) else { return }   // the other one answered first
                                if state.markWon(isPrimary: isPrimary) { state.cancel(isPrimary: !isPrimary) }
                                continuation.yield(chunk)
                            }
                        }
                        if winner.model == req.model { continuation.finish(); return }
                        if isPrimary { state.startBackupNow?() }   // ended without text: let the backup answer
                        if state.failed(isPrimary: isPrimary, error: nil) { continuation.finish(throwing: state.firstError ?? GeminiError.badResponse) }
                    } catch {
                        if winner.model == req.model { continuation.finish(throwing: error); return }
                        if isPrimary { state.startBackupNow?() }
                        if state.failed(isPrimary: isPrimary, error: error) { continuation.finish(throwing: state.firstError ?? error) }
                    }
                }
            }
            let primaryTask = runOne(primary, isPrimary: true)
            state.set(primary: primaryTask)
            let startBackup: @Sendable () -> Void = {
                guard state.claimBackupStart(), winner.model == nil else { return }
                state.set(backup: runOne(backup, isPrimary: false))
            }
            state.startBackupNow = startBackup
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                if !Task.isCancelled { startBackup() }
            }
            continuation.onTermination = { _ in timer.cancel(); state.cancelAll() }
        }
    }

    private final class HedgeState: @unchecked Sendable {
        private let lock = NSLock()
        private var primary: Task<Void, Never>?, backup: Task<Void, Never>?
        private var backupStarted = false, won = false
        private var primaryDone = false, backupDone = false
        private(set) var firstError: Error?
        var startBackupNow: (@Sendable () -> Void)?

        func set(primary t: Task<Void, Never>) { lock.lock(); primary = t; lock.unlock() }
        func set(backup t: Task<Void, Never>) { lock.lock(); backup = t; lock.unlock() }
        func claimBackupStart() -> Bool { lock.lock(); defer { lock.unlock() }; if backupStarted { return false }; backupStarted = true; return true }
        func markWon(isPrimary: Bool) -> Bool { lock.lock(); defer { lock.unlock() }; if won { return false }; won = true; return true }
        func cancel(isPrimary: Bool) { lock.lock(); let t = isPrimary ? primary : backup; lock.unlock(); t?.cancel() }
        func cancelAll() { lock.lock(); let a = primary, b = backup; lock.unlock(); a?.cancel(); b?.cancel() }
        /// Records a failure; true when every started request has failed (time to report the error).
        func failed(isPrimary: Bool, error: Error?) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if isPrimary { primaryDone = true; if let error { firstError = error } } else { backupDone = true; if firstError == nil { firstError = error } }
            guard !won else { return false }
            // Primary failed and no backup could start, or both have failed.
            return primaryDone && (backupDone || !backupStarted)
        }
    }

    private func run(_ request: GeminiRequest, into cont: AsyncThrowingStream<GeminiChunk, Error>.Continuation,
                     onText: @Sendable () -> Void = {}) async throws {
        guard let key = apiKey(), !key.isEmpty else { throw GeminiError.missingKey }
        var req = request
        if req.thinkingLevel != "off" { req.thinkingLevel = effectiveThinking(model: req.model, requested: req.thinkingLevel) }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let includeThinking = req.thinkingLevel != "off"
            let urlReq = try Self.makeURLRequest(req, key: key, includeThinking: includeThinking)
            let t0 = ProcessInfo.processInfo.systemUptime
            let (bytes, resp) = try await session.bytes(for: urlReq)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ttfb = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
            Log.perf.notice("gemini headers \(ttfb)ms status=\(code) body=\(urlReq.httpBody?.count ?? 0)B model=\(req.model, privacy: .public) thinking=\(includeThinking ? req.thinkingLevel : "none", privacy: .public)")
            if code == 200 {
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if let chunk = SSEParser.parse(line: line) {
                        if !chunk.text.isEmpty { onText() }
                        cont.yield(chunk)
                    }
                }
                return
            }
            var body = Data()
            for try await b in bytes { body.append(b); if body.count > 8192 { break } }
            let msg = Self.message(from: body)
            if code == 400, includeThinking, msg.lowercased().contains("thinking level") {
                // Step to the next level this model accepts, and remember it.
                let next = Self.nextThinking(after: req.thinkingLevel) ?? "off"
                Log.perf.notice("thinking level \(req.thinkingLevel, privacy: .public) rejected by \(req.model, privacy: .public); trying \(next, privacy: .public)")
                req.thinkingLevel = next
                learnThinking(model: req.model, level: next)
                continue
            }
            if code == 404 { throw GeminiError.modelNotFound(req.model) }
            if code == 429, Self.isPlanQuota(msg) { throw GeminiError.quotaUnavailable(req.model) }
            // Free-tier limit with a long wait: tell the user instead of hammering the API.
            if code == 429, let wait = Self.retryAfter(msg), wait > 3 { throw GeminiError.rateLimited(req.model, retryAfter: wait) }
            if (code == 429 || code >= 500), attempt < 2 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(400_000_000 * (1 << attempt)))
                continue
            }
            throw GeminiError.http(code, msg)
        }
    }

    /// Longest rate-limit wait (seconds) worth sitting out instead of moving to the next provider.
    static let providerShortWait = 4.0

    /// One free provider's answer, with its own first-token watchdog.
    nonisolated func providerStream(_ request: GeminiRequest, _ p: ProviderRegistry.Entry) -> AsyncThrowingStream<GeminiChunk, Error> {
        AsyncThrowingStream { continuation in
            let gotText = OnceFlag()
            let task = Task {
                do {
                    try await self.runProvider(request, p, into: continuation, onText: { _ = gotText.claim() })
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // The short rate-limit wait shouldn't count as "slow".
            let limit = (request.firstTokenTimeout ?? 15) + Self.providerShortWait
            let watchdog = Task {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                if !Task.isCancelled, gotText.claim() {
                    task.cancel()
                    continuation.finish(throwing: ProviderError.slow(p.kind))
                }
            }
            continuation.onTermination = { _ in task.cancel(); watchdog.cancel() }
        }
    }

    private func runProvider(_ request: GeminiRequest, _ p: ProviderRegistry.Entry,
                             into cont: AsyncThrowingStream<GeminiChunk, Error>.Continuation,
                             onText: @Sendable () -> Void) async throws {
        var options = OpenAICompat.Options()
        let tag = p.kind.usagePrefix + p.model
        var waitedForLimit = false
        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: p.kind.base.appendingPathComponent("chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(p.key)", forHTTPHeaderField: "Authorization")
            if p.kind == .openrouter { req.setValue("Sidekick", forHTTPHeaderField: "X-Title") }
            req.httpBody = try JSONSerialization.data(withJSONObject: OpenAICompat.body(request, kind: p.kind, model: p.model, options: options))
            let t0 = ProcessInfo.processInfo.systemUptime
            providers.spend(p.kind, ProviderRegistry.estimatedTokens(request))
            let (bytes, resp) = try await session.bytes(for: req)
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            let left = http?.value(forHTTPHeaderField: "x-ratelimit-remaining-tokens") ?? "-"
            providers.noteBudget(p.kind, remaining: http?.value(forHTTPHeaderField: "x-ratelimit-remaining-tokens"),
                                 reset: http?.value(forHTTPHeaderField: "x-ratelimit-reset-tokens"))
            Log.perf.notice("\(p.kind.name, privacy: .public) headers \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))ms status=\(code) model=\(p.model, privacy: .public) tokensLeftThisMinute=\(left, privacy: .public) body=\(req.httpBody?.count ?? 0)B")
            if code == 200 {
                var strip = ThinkStripper()
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if DebugFlags.verbose { print("RAW \(p.kind.name): \(line.prefix(400))"); fflush(stdout) }
                    switch OpenAICompat.parse(line: line) {
                    case .chunk(let raw, let usage, let finish):
                        let text = strip.push(raw)
                        if !text.isEmpty { onText() }
                        if !text.isEmpty || usage != nil || finish != nil {
                            cont.yield(GeminiChunk(text: text, usage: usage, finishReason: finish, model: tag))
                        }
                    case .error(let msg):
                        throw ProviderError.http(p.kind, 502, msg)
                    case nil:
                        break
                    }
                }
                let rest = strip.finish()
                if !rest.isEmpty { onText(); cont.yield(GeminiChunk(text: rest, usage: nil, finishReason: nil, model: tag)) }
                return
            }
            var body = Data()
            for try await b in bytes { body.append(b); if body.count > 8192 { break } }
            let msg = Self.message(from: body)
            let lower = msg.lowercased()
            if code == 400, options.reasoningControls, p.kind == .groq, lower.contains("reasoning") {
                options.reasoningControls = false
                continue
            }
            if code == 400, !options.systemAsUser, lower.contains("system") || lower.contains("developer instruction") {
                options.systemAsUser = true
                continue
            }
            if code == 401 || code == 403 { throw ProviderError.badKey(p.kind) }
            if code == 429 {
                let secs = http?.value(forHTTPHeaderField: "retry-after").flatMap { Double($0) }
                // A per-minute limit that frees up in a moment: waiting beats falling back to a slower provider.
                if let s = secs, s <= Self.providerShortWait, !waitedForLimit {
                    waitedForLimit = true
                    Log.ai.notice("\(p.kind.name, privacy: .public) limit: waiting \(s, privacy: .public)s")
                    try await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000))
                    continue
                }
                throw ProviderError.rateLimited(p.kind, retryAfter: secs.map { Int($0.rounded(.up)) })
            }
            throw ProviderError.http(p.kind, code, msg)
        }
    }

    /// Checks a free provider's key without spending tokens.
    func validate(provider kind: ProviderKind, key: String) async throws {
        var req = URLRequest(url: kind.base.appendingPathComponent(kind.validatePath))
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw ProviderError.badKey(kind) }
        guard code == 200 else { throw ProviderError.http(kind, code, Self.message(from: data)) }
    }

    static func makeURLRequest(_ r: GeminiRequest, key: String, includeThinking: Bool) throws -> URLRequest {
        var comps = URLComponents(url: base.appendingPathComponent("models/\(r.model):streamGenerateContent"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body(r, includeThinking: includeThinking))
        return req
    }

    static func body(_ r: GeminiRequest, includeThinking: Bool) -> [String: Any] {
        let contents: [[String: Any]] = r.turns.map { t in
            var parts: [[String: Any]] = []
            if let jpeg = t.jpeg {
                parts.append(["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]])
            }
            for p in t.inline {
                parts.append(["inlineData": ["mimeType": p.mimeType, "data": p.data.base64EncodedString()]])
            }
            parts.append(["text": t.text])
            return ["role": t.role.rawValue, "parts": parts]
        }
        var gen: [String: Any] = ["maxOutputTokens": r.maxOutputTokens]
        if includeThinking { gen["thinkingConfig"] = ["thinkingLevel": r.thinkingLevel] }
        return [
            "systemInstruction": ["parts": [["text": r.system]]],
            "contents": contents,
            "generationConfig": gen,
        ]
    }

    static func message(from data: Data) -> String {
        struct E: Decodable { struct Inner: Decodable { var message: String? }; var error: Inner? }
        if let e = try? JSONDecoder().decode(E.self, from: data), let m = e.error?.message { return m }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }
}

extension GeminiError {
    /// A key check that failed for a reason other than the key itself (offline, rate limit, server trouble).
    /// Gemini answers a bad key with 400 ("API key not valid"), 401 or 403.
    static func couldNotCheck(_ error: Error) -> Bool {
        if error is URLError { return true }
        if case GeminiError.http(let code, _) = error { return ![400, 401, 403].contains(code) }
        return false
    }
}
