import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's built-in on-device model (macOS 26+ with Apple Intelligence on): free, private, works offline.
/// Sidekick uses it when there's no key, or when every saved provider is down. It reads text only — no screenshots.
enum OnDeviceModel {
    /// Shown as the model name and used by the cost meter (always free).
    static let tag = "apple/on-device"

    /// `-onDeviceAI YES`: answer everything on-device (for testing without touching saved keys).
    static let forced = LaunchFlags.bool("onDeviceAI")

    enum Status: Equatable, Sendable {
        case ready
        case off          // Apple Intelligence is turned off
        case downloading  // the model is still being fetched
        case unsupported  // this Mac or macOS can't run it

        var line: String {
            switch self {
            case .ready: "ready — answers stay on this mac"
            case .off: "turn on apple intelligence in system settings to use it"
            case .downloading: "apple's model is still downloading — try again soon"
            case .unsupported: "needs macos 26 and an apple silicon mac"
            }
        }
    }

    static var status: Status {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(.appleIntelligenceNotEnabled): return .off
            case .unavailable(.modelNotReady): return .downloading
            default: return .unsupported
            }
        }
        #endif
        return .unsupported
    }

    static var isReady: Bool { status == .ready }

    enum Failure: LocalizedError, Equatable {
        case unavailable(Status)
        case refused
        case tooLong
        case language

        var errorDescription: String? {
            switch self {
            case .unavailable(let s): "no ai key saved, and apple's on-device ai isn't available (\(s.line))"
            case .refused: "apple's on-device ai won't answer that one — a free groq key in settings gives you a smarter brain"
            case .tooLong: "that's too long for apple's on-device ai — try something shorter, or add a free groq key"
            case .language: "apple's on-device ai doesn't speak this language yet — add a free groq key in settings"
            }
        }
    }

    // MARK: Fitting a request into the small context window (4,096 tokens)

    static let systemBudget = 6_000
    static let historyBudget = 2_000
    static let promptBudget = 2_500
    static let maxReplyTokens = 700

    /// The request as instructions + one prompt that fit the on-device context window. Images are dropped (it reads
    /// text only), and the model is told so, so it never pretends to see the screen or emits pointing tags.
    static func fit(_ r: GeminiRequest, systemBudget: Int = systemBudget, historyBudget: Int = historyBudget) -> (instructions: String, prompt: String) {
        let hadImage = r.turns.contains { $0.jpeg != nil || !$0.inline.isEmpty }
        var instructions = squeeze(r.system, to: systemBudget)
        if hadImage {
            instructions += "\n\nRight now you're running on the Mac's small on-device model and the screenshot or image "
                + "could NOT be sent to you. Never claim to see the screen or an image, and don't use [POINT], [CIRCLE], "
                + "[ARROW] or [HIGHLIGHT] tags. If the question needs the screen, answer what you can and mention that a "
                + "free Groq key in settings lets you see the screen."
        }
        guard let last = r.turns.last else { return (instructions, "") }
        var history: [String] = []
        var used = 0
        for t in r.turns.dropLast().reversed() {
            let line = (t.role == .user ? "User: " : "You: ") + t.text
            guard used + line.count <= historyBudget else { break }
            history.insert(line, at: 0)
            used += line.count
        }
        let latest = squeeze(last.text, to: promptBudget)
        let prompt = history.isEmpty ? latest
            : "Earlier in this conversation:\n" + history.joined(separator: "\n") + "\n\nNow the user says:\n" + latest
        return (instructions, prompt)
    }

    /// Keeps the start and the end of `s` (rules up top, current context at the bottom) when it's too long.
    static func squeeze(_ s: String, to budget: Int) -> String {
        guard s.count > budget else { return s }
        let tail = min(800, budget / 4)
        return String(s.prefix(budget - tail - 3)) + "\n…\n" + String(s.suffix(tail))
    }

    /// The new text in a streamed snapshot (snapshots hold the whole reply so far).
    static func delta(previous: String, current: String) -> String {
        current.hasPrefix(previous) ? String(current.dropFirst(previous.count)) : current
    }

    /// Loads the model into memory ahead of the first question (the first answer is ~2 s faster).
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), isReady {
            LanguageModelSession(instructions: "You are Sidekick.").prewarm()
        }
        #endif
    }

    // MARK: Streaming

    static func stream(_ r: GeminiRequest) -> AsyncThrowingStream<GeminiChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(r, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(_ r: GeminiRequest, into cont: AsyncThrowingStream<GeminiChunk, Error>.Continuation) async throws {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let s = status
            guard s == .ready else { throw Failure.unavailable(s) }
            var wrote = false
            for attempt in 0..<2 {
                // Second try (context overflow): much shorter instructions and no history.
                let (instructions, prompt) = attempt == 0 ? fit(r) : fit(r, systemBudget: 2_000, historyBudget: 0)
                let session = LanguageModelSession(instructions: instructions)
                let options = GenerationOptions(maximumResponseTokens: min(r.maxOutputTokens, maxReplyTokens))
                var previous = ""
                do {
                    let t0 = ProcessInfo.processInfo.systemUptime
                    for try await snapshot in session.streamResponse(to: prompt, options: options) {
                        try Task.checkCancellation()
                        let text = delta(previous: previous, current: snapshot.content)
                        previous = snapshot.content
                        guard !text.isEmpty else { continue }
                        if !wrote {
                            Log.perf.notice("on-device first text \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))ms")
                        }
                        wrote = true
                        cont.yield(GeminiChunk(text: text, usage: nil, finishReason: nil, model: tag))
                    }
                    cont.yield(GeminiChunk(text: "", usage: TokenUsage(inputTokens: 0, outputTokens: 0), finishReason: "stop", model: tag))
                    return
                } catch let e as LanguageModelSession.GenerationError {
                    if wrote { throw e }
                    switch e {
                    case .exceededContextWindowSize: if attempt == 0 { continue }; throw Failure.tooLong
                    case .guardrailViolation, .refusal: throw Failure.refused
                    case .unsupportedLanguageOrLocale: throw Failure.language
                    default: throw e
                    }
                }
            }
            throw Failure.tooLong
        }
        #endif
        throw Failure.unavailable(.unsupported)
    }
}
