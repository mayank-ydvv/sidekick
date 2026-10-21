import Foundation

/// Groq's hosted Whisper large-v3-turbo (free tier with the user's Groq key). Far more accurate than the on-device
/// small model on short, name-heavy phrases ("hi Sidekick, what's up"), and ~0.3 s round trip.
/// Audio goes to Groq only when the user turns this on; the on-device model is the fallback.
enum GroqSTT {
    static let model = "whisper-large-v3-turbo"
    static let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!

    enum Failure: Error, Equatable { case http(Int, String), badResponse, rateLimited(Int?) }

    /// Skips Groq for a while after a failure (limit reached, outage, bad key) so listening doesn't wait on it.
    final class Health: @unchecked Sendable {
        private let lock = NSLock()
        private var restUntil = Date.distantPast
        private var streak = 0
        var available: Bool { lock.lock(); defer { lock.unlock() }; return restUntil <= Date() }
        func succeeded() { lock.lock(); streak = 0; restUntil = .distantPast; lock.unlock() }
        func failed(_ error: Error) {
            lock.lock(); defer { lock.unlock() }
            streak += 1
            let wait: TimeInterval
            switch error as? Failure {
            case .rateLimited(let s): wait = Double(max(s ?? 60, 5))
            case .http(401, _), .http(403, _): wait = 3600
            default: wait = min(600, 20 * pow(2, Double(streak - 1)))   // offline, timeout, 5xx
            }
            restUntil = Date().addingTimeInterval(wait)
        }
    }
    static let health = Health()

    /// Groq first when allowed and healthy; nil means "use the on-device model" (off, no key, resting, or failed).
    static func tryTranscribe(_ samples: [Float], enabled: Bool, language: String?, prompt: String?) async -> String? {
        guard enabled, health.available, let key = Keychain.get(ProviderKind.groq.keychainAccount), !key.isEmpty else { return nil }
        let t0 = ProcessInfo.processInfo.systemUptime
        do {
            let text = try await transcribe(samples, key: key, language: language, prompt: prompt, timeout: 4)
            health.succeeded()
            Log.stt.notice("groq whisper \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))ms")
            return text
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            health.failed(error)
            Log.stt.notice("groq whisper failed, using the on-device model: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    static func transcribe(_ samples: [Float], key: String, language: String?, prompt: String?,
                           session: URLSession = .shared, timeout: TimeInterval = 6) async throws -> String {
        let boundary = "sidekick-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var fields = ["model": model, "response_format": "json", "temperature": "0"]
        if let language, !language.isEmpty { fields["language"] = language }
        if let prompt, !prompt.isEmpty { fields["prompt"] = prompt }
        req.httpBody = multipart(fields: fields, wav: wav(samples), boundary: boundary)
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 429 {
            throw Failure.rateLimited(http?.value(forHTTPHeaderField: "retry-after").flatMap { Double($0) }.map { Int($0.rounded(.up)) })
        }
        guard code == 200 else { throw Failure.http(code, GeminiClient.message(from: data)) }
        struct R: Decodable { var text: String }
        guard let r = try? JSONDecoder().decode(R.self, from: data) else { throw Failure.badResponse }
        return r.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 16 kHz mono 16-bit PCM WAV.
    static func wav(_ samples: [Float], rate: Int = 16_000) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            var v = Int16(max(-1, min(1, s)) * 32767).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }

    static func multipart(fields: [String: String], wav: Data, boundary: String) -> Data {
        var body = Data()
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
