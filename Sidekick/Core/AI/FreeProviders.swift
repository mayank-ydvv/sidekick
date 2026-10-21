import Foundation

/// Free OpenAI-compatible providers tried before Gemini (Groq first for speed, then OpenRouter).
enum ProviderKind: String, CaseIterable, Sendable, Codable {
    case groq, openrouter

    var name: String { self == .groq ? "groq" : "openrouter" }
    var base: URL {
        self == .groq ? URL(string: "https://api.groq.com/openai/v1/")! : URL(string: "https://openrouter.ai/api/v1/")!
    }
    var keychainAccount: String { self == .groq ? "groq-api-key" : "openrouter-api-key" }
    var defaultModel: String { self == .groq ? "qwen/qwen3.8-27b" : "google/gemma-4-31b-it:free" }
    var signupURL: URL {
        self == .groq ? URL(string: "https://console.groq.com/keys")! : URL(string: "https://openrouter.ai/settings/keys")!
    }
    /// Cheap authenticated GET that fails with 401 on a bad key (no tokens spent).
    var validatePath: String { self == .groq ? "models" : "key" }
    /// Prefix on usage records so free answers cost $0 in the meter.
    var usagePrefix: String { rawValue + "/" }

    /// Which provider a pasted key belongs to, from its prefix (Groq "gsk_", OpenRouter "sk-or-").
    static func owner(ofKey key: String) -> ProviderKind? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.hasPrefix("gsk_") { return .groq }
        if k.hasPrefix("sk-or-") { return .openrouter }
        return nil
    }

    /// Gemini keys start with "AIza".
    static func looksLikeGeminiKey(_ key: String) -> Bool {
        key.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("AIza")
    }

    /// A whole Groq / OpenRouter key has been pasted (not still being typed): known prefix, full length, no spaces.
    /// Groq keys are 56 characters, OpenRouter keys 73; anything else waits for the save button.
    static func isComplete(_ key: String) -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.contains(where: \.isWhitespace), let owner = owner(ofKey: k) else { return false }
        return k.count >= (owner == .groq ? 56 : 70)
    }
}

enum ProviderModel {
    /// Model ids look like "qwen/qwen3.8-27b"; keys are long tokens with a known prefix.
    static func looksLikeKey(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProviderKind.owner(ofKey: t) != nil || ProviderKind.looksLikeGeminiKey(t) || t.hasPrefix("sk-")
    }
}

enum KeySaveError: LocalizedError {
    case keychain
    case geminiKey
    var errorDescription: String? {
        switch self {
        case .keychain: "couldn't save the key in the keychain — try again"
        case .geminiKey: "that's a gemini key — paste it in the api key box at the top"
        }
    }
}

enum ProviderError: LocalizedError, Equatable {
    case badKey(ProviderKind)
    case rateLimited(ProviderKind, retryAfter: Int?)
    case http(ProviderKind, Int, String)
    case slow(ProviderKind)
    case empty(ProviderKind)

    var kind: ProviderKind {
        switch self {
        case .badKey(let k), .rateLimited(let k, _), .http(let k, _, _), .slow(let k), .empty(let k): k
        }
    }

    var errorDescription: String? {
        switch self {
        case .badKey(let k): "\(k.name) didn't accept the api key — check it in settings → ai"
        case .rateLimited(let k, let s): "hit the \(k.name) free limit" + (s.map { " — try again in \($0)s" } ?? " — try again in a minute")
        case .http(let k, let code, _) where code >= 500: "\(k.name) is having a moment, try again"
        case .http(let k, let code, let msg): "\(k.name) error \(code): \(msg.prefix(120))"
        case .slow(let k): "\(k.name) is too slow right now — try again"
        case .empty(let k): "got an empty reply from \(k.name)"
        }
    }
}

/// Which providers have keys, and which are cooling down after a failure. Thread-safe; read on every request.
final class ProviderRegistry: @unchecked Sendable {
    struct Entry: Equatable, Sendable {
        var kind: ProviderKind
        var key: String
        var model: String
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var cooldown: [ProviderKind: Date] = [:]
    private var streak: [ProviderKind: Int] = [:]
    /// Tokens left in the provider's per-minute window (from its rate-limit headers) and when it refills.
    private var budget: [ProviderKind: (left: Int, refillsAt: Date)] = [:]

    /// Inline data a provider accepts per request (base64 grows it by a third; Groq caps data URLs at 4 MB).
    static let maxInlineBytes = 3_000_000

    func update(_ new: [Entry]) {
        lock.lock(); defer { lock.unlock() }
        if new != entries { cooldown = [:]; streak = [:]; budget = [:] }   // new key or model: give it a fresh chance
        entries = new
    }

    var hasAny: Bool { lock.lock(); defer { lock.unlock() }; return !entries.isEmpty }

    /// Providers to try for this request, in order. PDFs and oversized images only go to Gemini. A provider whose
    /// per-minute token budget can't cover this request is skipped until it refills (no refused round trip).
    func usable(for request: GeminiRequest, now: Date = Date()) -> [Entry] {
        guard Self.fits(request) else { return [] }
        let need = Self.estimatedTokens(request)
        lock.lock(); defer { lock.unlock() }
        return entries.filter { e in
            guard (cooldown[e.kind] ?? .distantPast) <= now else { return false }
            if let b = budget[e.kind], b.refillsAt > now, b.left < need { return false }
            return true
        }
    }

    /// Conservative token cost of a request against a per-minute budget: the prompt (~3.5 characters a token),
    /// 2,048 per image, and a typical reply (measured: Groq charged 1,586 for a 1,410-token prompt + short reply).
    nonisolated static func estimatedTokens(_ r: GeminiRequest) -> Int {
        let chars = r.system.count + r.turns.reduce(0) { $0 + $1.text.count }
        let images = r.turns.reduce(0) { $0 + ($1.jpeg == nil ? 0 : 1) + $1.inline.count }
        return Int(Double(chars) / 3.5) + images * 2048 + min(r.maxOutputTokens, 300)
    }

    /// Counts a request against the budget as soon as it's sent (the next response headers correct it).
    func spend(_ kind: ProviderKind, _ tokens: Int, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard let b = budget[kind], b.refillsAt > now else { return }
        budget[kind] = (b.left - tokens, b.refillsAt)
    }

    /// Records the provider's `x-ratelimit-remaining-tokens` / `x-ratelimit-reset-tokens` headers.
    func noteBudget(_ kind: ProviderKind, remaining: String?, reset: String?, now: Date = Date()) {
        guard let r = remaining.flatMap({ Int($0) }), let secs = reset.flatMap(Self.seconds) else { return }
        lock.lock(); defer { lock.unlock() }
        budget[kind] = (r, now.addingTimeInterval(secs))
    }

    /// "7.66s", "1m2.5s", "450ms" → seconds.
    nonisolated static func seconds(_ s: String) -> TimeInterval? {
        var total = 0.0, num = "", found = false
        var chars = Array(s.trimmingCharacters(in: .whitespaces))[...]
        while let c = chars.first {
            chars = chars.dropFirst()
            if c.isNumber || c == "." { num.append(c); continue }
            guard let v = Double(num) else { return nil }
            if c == "m", chars.first == "s" { chars = chars.dropFirst(); total += v / 1000 }
            else if c == "m" { total += v * 60 }
            else if c == "h" { total += v * 3600 }
            else if c == "s" { total += v }
            else { return nil }
            num = ""; found = true
        }
        if !num.isEmpty { guard let v = Double(num) else { return nil }; total += v; found = true }
        return found ? total : nil
    }

    nonisolated static func fits(_ r: GeminiRequest) -> Bool {
        var bytes = 0
        for t in r.turns {
            bytes += t.jpeg?.count ?? 0
            for p in t.inline {
                guard p.mimeType.hasPrefix("image/") else { return false }
                bytes += p.data.count
            }
        }
        return bytes <= maxInlineBytes
    }

    func succeeded(_ kind: ProviderKind) {
        lock.lock(); defer { lock.unlock() }
        cooldown[kind] = nil
        streak[kind] = nil
    }

    func failed(_ kind: ProviderKind, error: Error, now: Date = Date()) {
        guard let wait = Self.cooldown(for: error, streak: (streak[kind] ?? 0) + 1) else { return }
        lock.lock(); defer { lock.unlock() }
        streak[kind, default: 0] += 1
        cooldown[kind] = now.addingTimeInterval(wait)
    }

    func until(_ kind: ProviderKind) -> Date { lock.lock(); defer { lock.unlock() }; return cooldown[kind] ?? .distantPast }

    /// How long to skip a provider after `error` (nil = don't skip; e.g. one request it couldn't handle).
    nonisolated static func cooldown(for error: Error, streak n: Int) -> TimeInterval? {
        let doubling = pow(2, Double(max(0, n - 1)))
        switch error as? ProviderError {
        case .badKey: return 3600
        case .rateLimited(_, let s): return min(3600, (s.map { max(Double($0), 2) } ?? 60) * doubling)
        case .http(_, 404, _): return 3600
        case .http(_, let code, _) where code >= 500: return min(900, 30 * doubling)
        case .http: return nil
        case .slow: return min(900, 30 * doubling)
        case .empty: return nil   // a glitch on one request, not an outage
        case nil: return error is CancellationError ? nil : min(900, 30 * doubling)   // network trouble
        }
    }
}

/// Request building and stream parsing for OpenAI-style `chat/completions`.
enum OpenAICompat {
    struct Options: Equatable {
        /// Groq reasoning controls (dropped and retried when a model rejects them).
        var reasoningControls = true
        /// Some models (e.g. Gemma) reject a system role: fold it into the first user message.
        var systemAsUser = false
    }

    /// Groq's free tier allows 8K tokens a minute and counts the requested reply length up front, so asking for
    /// chat's 8K reply would be refused outright ("request too large").
    static let groqMaxOutput = 2048

    static func body(_ r: GeminiRequest, kind: ProviderKind, model: String, options: Options) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !options.systemAsUser, !r.system.isEmpty { messages.append(["role": "system", "content": r.system]) }
        for (i, t) in r.turns.enumerated() {
            var text = t.text
            if options.systemAsUser, i == 0, !r.system.isEmpty { text = r.system + "\n\n" + text }
            var images: [Data] = []
            if let j = t.jpeg { images.append(j) }
            let inline = t.inline.filter { $0.mimeType.hasPrefix("image/") }
            if t.role == .user, !images.isEmpty || !inline.isEmpty {
                var parts: [[String: Any]] = images.map { imagePart("image/jpeg", $0) }
                parts += inline.map { imagePart($0.mimeType, $0.data) }
                parts.append(["type": "text", "text": text])
                messages.append(["role": "user", "content": parts])
            } else {
                messages.append(["role": t.role == .user ? "user" : "assistant", "content": text])
            }
        }
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true,
            "max_tokens": kind == .groq ? min(r.maxOutputTokens, groqMaxOutput) : r.maxOutputTokens,
            "stream_options": ["include_usage": true],
        ]
        if kind == .groq, options.reasoningControls {
            // Thinking costs ~1 s per answer; only the smart tier keeps it.
            body["reasoning_effort"] = ["medium", "high"].contains(r.thinkingLevel) ? "default" : "none"
            body["reasoning_format"] = "hidden"
        }
        if kind == .openrouter {
            // If the chosen free model is busy, OpenRouter moves on to the next one in this list.
            let backups = ["google/gemma-4-26b-a4b-it:free", "nvidia/nemotron-3.5-super-vl:free"]
            body["models"] = [model] + backups.filter { $0 != model }
        }
        return body
    }

    private static func imagePart(_ mime: String, _ data: Data) -> [String: Any] {
        ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(data.base64EncodedString())"]]
    }

    struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { var content: String? }
            var delta: Delta?
            var finish_reason: String?
        }
        struct Usage: Decodable { var prompt_tokens: Int?; var completion_tokens: Int? }
        struct Groq: Decodable { var usage: Usage? }
        struct Err: Decodable { var message: String?; var code: Int? }
        var choices: [Choice]?
        var usage: Usage?
        var x_groq: Groq?
        var error: Err?
    }

    enum Line: Equatable {
        case chunk(text: String, usage: TokenUsage?, finish: String?)
        case error(String)
    }

    /// nil for comments (": OPENROUTER PROCESSING"), keep-alives, [DONE] and malformed JSON.
    static func parse(line: String) -> Line? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]", let data = payload.data(using: .utf8),
              let c = try? JSONDecoder().decode(StreamChunk.self, from: data) else { return nil }
        if let e = c.error { return .error(e.message ?? "stream error") }
        let choice = c.choices?.first
        let u = c.usage ?? c.x_groq?.usage
        let usage = u.map { TokenUsage(inputTokens: $0.prompt_tokens ?? 0, outputTokens: $0.completion_tokens ?? 0) }
        return .chunk(text: choice?.delta?.content ?? "", usage: usage, finish: choice?.finish_reason)
    }
}

/// Drops `<think>…</think>` blocks from streamed text, even when the tags are split across chunks.
struct ThinkStripper {
    private var buffer = ""
    private var inside = false

    mutating func push(_ text: String) -> String {
        buffer += text
        var out = ""
        while true {
            let tag = inside ? "</think>" : "<think>"
            if let r = buffer.range(of: tag) {
                if !inside { out += buffer[..<r.lowerBound] }
                buffer = String(buffer[r.upperBound...])
                inside.toggle()
                continue
            }
            // Keep a possible partial tag at the end for the next chunk.
            let keep = Self.partialSuffix(buffer, of: tag)
            let cut = buffer.index(buffer.endIndex, offsetBy: -keep)
            if !inside { out += buffer[..<cut] }
            buffer = String(buffer[cut...])
            return out
        }
    }

    mutating func finish() -> String {
        defer { buffer = "" }
        return inside ? "" : buffer
    }

    private static func partialSuffix(_ s: String, of tag: String) -> Int {
        for n in stride(from: min(tag.count - 1, s.count), to: 0, by: -1) where tag.hasPrefix(String(s.suffix(n))) {
            return n
        }
        return 0
    }
}
