import XCTest
@testable import Sidekick

final class FreeProviderTests: XCTestCase {
    private func request(jpeg: Data? = nil, inline: [InlinePart] = [], thinking: String = "low") -> GeminiRequest {
        GeminiRequest(model: "gemini-3.8-flash", system: "be brief",
                      turns: [GeminiTurn(role: .user, text: "hi"), GeminiTurn(role: .model, text: "hey"),
                              GeminiTurn(role: .user, text: "what's this?", jpeg: jpeg, inline: inline)],
                      thinkingLevel: thinking)
    }

    func testBodyCarriesSystemHistoryAndScreenshot() throws {
        let body = OpenAICompat.body(request(jpeg: Data([1, 2, 3])), kind: .groq, model: "qwen/qwen3.8-27b", options: .init())
        let msgs = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(msgs.map { $0["role"] as? String }, ["system", "user", "assistant", "user"])
        let parts = try XCTUnwrap(msgs[3]["content"] as? [[String: Any]])
        let url = (parts[0]["image_url"] as? [String: String])?["url"]
        XCTAssertEqual(url, "data:image/jpeg;base64,AQID")
        XCTAssertEqual(parts.last?["text"] as? String, "what's this?")
        XCTAssertEqual(body["reasoning_effort"] as? String, "none")
        XCTAssertEqual(body["stream"] as? Bool, true)
    }

    func testGroqReplyLengthFitsFreeTier() {
        var r = request()
        r.maxOutputTokens = 8192
        XCTAssertEqual(OpenAICompat.body(r, kind: .groq, model: "m", options: .init())["max_tokens"] as? Int, 2048)
        XCTAssertEqual(OpenAICompat.body(r, kind: .openrouter, model: "m", options: .init())["max_tokens"] as? Int, 8192)
    }

    func testModelBoxRejectsKeys() {
        XCTAssertTrue(ProviderModel.looksLikeKey("gsk_abc123"))
        XCTAssertTrue(ProviderModel.looksLikeKey(" sk-or-v1-abc"))
        XCTAssertTrue(ProviderModel.looksLikeKey("AIzaSyabc"))
        XCTAssertFalse(ProviderModel.looksLikeKey("qwen/qwen3.8-27b"))
        XCTAssertFalse(ProviderModel.looksLikeKey("google/gemma-4-31b-it:free"))
    }

    func testKeyOwnerAndPasteDetection() {
        XCTAssertEqual(ProviderKind.owner(ofKey: " gsk_abc"), .groq)
        XCTAssertEqual(ProviderKind.owner(ofKey: "sk-or-v1-abc"), .openrouter)
        XCTAssertNil(ProviderKind.owner(ofKey: "AIzaSyX"))
        XCTAssertTrue(ProviderKind.looksLikeGeminiKey("AIzaSyX"))
        XCTAssertTrue(ProviderKind.isComplete("gsk_" + String(repeating: "a", count: 52)))
        XCTAssertFalse(ProviderKind.isComplete("gsk_" + String(repeating: "a", count: 20)))   // still typing
        XCTAssertTrue(ProviderKind.isComplete("sk-or-v1-" + String(repeating: "b", count: 64) + "\n"))
        XCTAssertFalse(ProviderKind.isComplete("random-key-without-known-prefix-123456789"))
    }

    func testSmartThinkingKeepsReasoningAndControlsCanBeDropped() {
        let smart = OpenAICompat.body(request(thinking: "high"), kind: .groq, model: "m", options: .init())
        XCTAssertEqual(smart["reasoning_effort"] as? String, "default")
        let plain = OpenAICompat.body(request(), kind: .groq, model: "m", options: .init(reasoningControls: false))
        XCTAssertNil(plain["reasoning_effort"])
        XCTAssertNil(plain["reasoning_format"])
    }

    func testSystemFoldedIntoFirstUserMessageWhenNeeded() throws {
        let body = OpenAICompat.body(request(), kind: .openrouter, model: "google/gemma-4-31b-it:free",
                                     options: .init(systemAsUser: true))
        let msgs = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(msgs.first?["role"] as? String, "user")
        XCTAssertEqual(msgs.first?["content"] as? String, "be brief\n\nhi")
        XCTAssertEqual((body["models"] as? [String])?.first, "google/gemma-4-31b-it:free")
        XCTAssertNil(body["reasoning_effort"])
    }

    func testParsesStreamLines() {
        XCTAssertEqual(OpenAICompat.parse(line: #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#),
                       .chunk(text: "Hel", usage: nil, finish: nil))
        XCTAssertEqual(OpenAICompat.parse(line: #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"x_groq":{"usage":{"prompt_tokens":12,"completion_tokens":3}}}"#),
                       .chunk(text: "", usage: TokenUsage(inputTokens: 12, outputTokens: 3), finish: "stop"))
        XCTAssertEqual(OpenAICompat.parse(line: #"data: {"error":{"message":"overloaded"}}"#), .error("overloaded"))
        XCTAssertNil(OpenAICompat.parse(line: ": OPENROUTER PROCESSING"))
        XCTAssertNil(OpenAICompat.parse(line: "data: [DONE]"))
        XCTAssertNil(OpenAICompat.parse(line: "data: {not json"))
    }

    func testThinkStripperAcrossChunks() {
        var s = ThinkStripper()
        var out = ""
        for piece in ["<thi", "nk>plan the ", "answer</th", "ink>Hi ", "there <", "b>"] { out += s.push(piece) }
        out += s.finish()
        XCTAssertEqual(out, "Hi there <b>")
    }

    func testRegistrySkipsPDFsAndCoolsDownFailures() {
        let reg = ProviderRegistry()
        reg.update([.init(kind: .groq, key: "k", model: "m"), .init(kind: .openrouter, key: "k2", model: "m2")])
        XCTAssertEqual(reg.usable(for: request()).map(\.kind), [.groq, .openrouter])
        XCTAssertTrue(reg.usable(for: request(inline: [InlinePart(mimeType: "application/pdf", data: Data())])).isEmpty)
        XCTAssertTrue(reg.usable(for: request(jpeg: Data(count: ProviderRegistry.maxInlineBytes + 1))).isEmpty)

        let now = Date()
        reg.failed(.groq, error: ProviderError.rateLimited(.groq, retryAfter: 30), now: now)
        XCTAssertEqual(reg.usable(for: request(), now: now.addingTimeInterval(5)).map(\.kind), [.openrouter])
        XCTAssertEqual(reg.usable(for: request(), now: now.addingTimeInterval(31)).map(\.kind), [.groq, .openrouter])
        // A request the model couldn't handle (e.g. 400) doesn't bench the provider.
        reg.failed(.openrouter, error: ProviderError.http(.openrouter, 400, "bad"), now: now)
        XCTAssertTrue(reg.usable(for: request(), now: now.addingTimeInterval(31)).contains { $0.kind == .openrouter })
        reg.succeeded(.groq)
        XCTAssertEqual(reg.until(.groq), .distantPast)
    }

    func testTokenBudgetSkipsProviderUntilRefill() {
        let reg = ProviderRegistry()
        reg.update([.init(kind: .groq, key: "k", model: "m"), .init(kind: .openrouter, key: "k2", model: "m2")])
        let now = Date()
        let shot = request(jpeg: Data(count: 10))
        reg.noteBudget(.groq, remaining: "1500", reset: "12.5s", now: now)   // text ~1.1k, screenshot ~3.1k
        XCTAssertEqual(reg.usable(for: shot, now: now).map(\.kind), [.openrouter])          // a screenshot needs ~2k
        XCTAssertEqual(reg.usable(for: request(), now: now).map(\.kind), [.groq, .openrouter])  // short text fits
        XCTAssertEqual(reg.usable(for: shot, now: now.addingTimeInterval(13)).map(\.kind), [.groq, .openrouter])
        reg.spend(.groq, 1400, now: now)   // 100 left: even a short question waits for the refill
        XCTAssertEqual(reg.usable(for: request(), now: now).map(\.kind), [.openrouter])
        reg.noteBudget(.groq, remaining: nil, reset: nil, now: now)   // no headers: nothing changes
    }

    func testParsesResetDurations() {
        XCTAssertEqual(ProviderRegistry.seconds("7.66s")!, 7.66, accuracy: 0.001)
        XCTAssertEqual(ProviderRegistry.seconds("1m2.5s")!, 62.5, accuracy: 0.001)
        XCTAssertEqual(ProviderRegistry.seconds("450ms")!, 0.45, accuracy: 0.001)
        XCTAssertEqual(ProviderRegistry.seconds("2h")!, 7200, accuracy: 0.001)
        XCTAssertNil(ProviderRegistry.seconds("soon"))
    }

    func testCooldownBacksOff() {
        XCTAssertEqual(ProviderRegistry.cooldown(for: ProviderError.badKey(.groq), streak: 1), 3600)
        XCTAssertEqual(ProviderRegistry.cooldown(for: ProviderError.rateLimited(.groq, retryAfter: 7), streak: 1), 7)
        XCTAssertEqual(ProviderRegistry.cooldown(for: ProviderError.rateLimited(.groq, retryAfter: nil), streak: 1), 60)
        XCTAssertEqual(ProviderRegistry.cooldown(for: ProviderError.slow(.groq), streak: 1), 30)
        XCTAssertEqual(ProviderRegistry.cooldown(for: ProviderError.slow(.groq), streak: 3), 120)
        XCTAssertNil(ProviderRegistry.cooldown(for: CancellationError(), streak: 1))
        XCTAssertNil(ProviderRegistry.cooldown(for: ProviderError.empty(.groq), streak: 1))
    }

    func testFreeAnswersCostNothing() {
        let meter = CostMeter(prices: [:], dailyBudgetUSD: 1)
        XCTAssertEqual(meter.cost(model: "groq/qwen/qwen3.8-27b", usage: TokenUsage(inputTokens: 1_000_000, outputTokens: 1_000_000)), 0)
        XCTAssertGreaterThan(meter.cost(model: "gemini-3.8-flash", usage: TokenUsage(inputTokens: 1_000_000, outputTokens: 0)), 0)
    }

    func testFreeNote() {
        XCTAssertEqual(TalkCoordinator.freeNote("groq/qwen/qwen3.8-27b"), "groq · qwen3.8-27b (free)")
        XCTAssertEqual(TalkCoordinator.freeNote("openrouter/google/gemma-4-31b-it:free"), "openrouter · gemma-4-31b-it (free)")
    }

    func testGreetingNotWhatsApp() {
        XCTAssertEqual(TalkCoordinator.cleanTranscript("Hi Sidekick WhatsApp"), "Hi Sidekick, what's up?")
        XCTAssertEqual(TalkCoordinator.cleanTranscript("hey whatsapp."), "hey, what's up?")
        XCTAssertEqual(TalkCoordinator.cleanTranscript("Open WhatsApp"), "Open WhatsApp")
        XCTAssertEqual(TalkCoordinator.cleanTranscript("Hi Sidekick, open WhatsApp"), "Hi Sidekick, open WhatsApp")
        XCTAssertEqual(TalkCoordinator.cleanTranscript("SIDEkick, what's on my screen?"), "Sidekick, what's on my screen?")
    }

    func testWavEncoding() {
        let d = GroqSTT.wav([0, 0.5, -1, 1])
        XCTAssertEqual(d.count, 44 + 8)
        XCTAssertEqual(String(decoding: d.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: d[8..<12], as: UTF8.self), "WAVE")
    }
}
