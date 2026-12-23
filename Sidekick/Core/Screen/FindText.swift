import CoreGraphics
import Foundation
import Vision

/// One line of text read off the screenshot.
struct ScreenTextLine: @unchecked Sendable {
    var text: String
    /// Normalized 0…1, top-left origin.
    var box: CGRect
    /// Vision's result, for exact boxes of part of the line (nil in tests).
    var candidate: VNRecognizedText?
}

enum ScreenText {
    /// Reads all text on the screenshot (accurate mode; runs while the user is still talking).
    static func read(_ image: CGImage) -> [ScreenTextLine] {
        recognize(image).compactMap { obs in
            guard let c = obs.topCandidates(1).first else { return nil }
            return ScreenTextLine(text: c.string, box: topLeft(obs.boundingBox), candidate: c)
        }
    }

    /// The first read after an update can fail while macOS prepares its text model: try again, then settle for the
    /// quick reader rather than acting as if the screen were empty.
    static func recognize(_ image: CGImage) -> [VNRecognizedTextObservation] {
        for level in [VNRequestTextRecognitionLevel.accurate, .accurate, .fast] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.usesLanguageCorrection = false
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                return request.results ?? []
            } catch {
                Log.app.error("reading the screen failed (\(level == .fast ? "quick" : "accurate", privacy: .public)): \(error.localizedDescription, privacy: .public)")
            }
        }
        return []
    }

    /// Vision boxes are bottom-left origin.
    static func topLeft(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
}

/// "where is checkout written?" → finds "checkout" on the screen with OCR, so the buddy can circle it at once,
/// without asking the AI.
enum FindText {
    /// The text to look for, if this is a "where is X (written)" question.
    static func query(_ transcript: String) -> String? {
        var t = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".?!;:, "))
        t = t.replacingOccurrences(of: "sidekick,", with: "sidekick").replacingOccurrences(of: ", please", with: " please")
        // "mark a, b and c": keep the list. Anywhere else commas are just pauses.
        let isList = isMarkRequest(t)
        t = t.replacingOccurrences(of: ", and ", with: " and ").replacingOccurrences(of: ",", with: isList ? " and" : "")
        for polite in ["hey sidekick ", "sidekick ", "can you tell me ", "can you show me ", "could you show me ", "can you ", "could you ", "please ", "tell me "] where t.hasPrefix(polite) {
            t.removeFirst(polite.count)
        }
        if t.hasSuffix(" please") { t.removeLast(7) }
        let patterns = [
            #"^(?:where(?:'s| is| are| does it say| it says)|where do i see) (.+?)(?: written| on (?:the|my|this) (?:screen|page)| here)?$"#,
            #"^(?:find|locate|show me|point (?:to|at)) (?:the (?:word|text) )(.+?)(?: on (?:the|my|this) (?:screen|page))?$"#,
            #"^(?:find|locate|show me|point (?:to|at)) (.+?) on (?:the|my|this) (?:screen|page)$"#,
            #"^(?:show me |tell me )?where (.+?) is(?: written)?(?: on (?:the|my|this) (?:screen|page))?$"#,
            #"^(?:(?:find|locate|show me|tell me) )?where (.+?) are(?: (?:written|shown|listed|mentioned|displayed))?(?: on (?:the|my|this) (?:screen|page))?$"#,
        ]
        // Told to mark something: whatever verb ends the sentence is "written" (often misheard: "returned", "registered").
        let markPatterns = [
            #"^\#(markVerb) (?:me |out )?(?:(?:all )?(?:the )?(?:places?|spots?) |everywhere )?(?:where|wherever) (?:it says |does it say )?(.+?)(?: (?:is|are|was|were)(?: \w+)?)?(?: on (?:the|my|this) (?:screen|page))?$"#,
            #"^\#(markVerb) (?:out )?(?:the (?:words?|text) )?(.+?)(?: on (?:the|my|this) (?:screen|page))?$"#,
        ]
        // "mark it as read", "mark the task done" are things to do, not text to find.
        if t.hasPrefix("mark "), t.contains(" as ") || [" read", " unread", " done", " complete", " completed", " important"].contains(where: t.hasSuffix) {
            return nil
        }
        for p in isMarkRequest(t) ? markPatterns : patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
                  let r = Range(m.range(at: 1), in: t) else { continue }
            var q = String(t[r]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
            for lead in ["the word ", "the text ", "the ", "a ", "an ", "my "] where q.hasPrefix(lead) { q.removeFirst(lead.count) }
            for tail in [" button", " link", " tab", " option", " menu", " field", " icon", " label", " word", " text"] where q.hasSuffix(tail) {
                q.removeLast(tail.count)
            }
            q = q.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
            // Pronouns and whole-screen questions aren't text to find.
            let skip: Set<String> = ["it", "this", "that", "they", "i", "me", "you", "he", "she", "we", "us", "him", "her", "them",
                                     "here", "there", "what", "who", "my mouse", "the cursor", "my cursor", "everything"]
            guard q.count >= 3, q.count <= 80, !skip.contains(q), q.split(separator: " ").count <= (isList ? 12 : 6) else { return nil }
            return q
        }
        return nil
    }

    private static let markVerb = "(?:mark|circle|highlight|underline)"

    /// The user asked for something to be drawn on the screen ("mark where … is written", "circle the total").
    static func isMarkRequest(_ transcript: String) -> Bool {
        transcript.range(of: #"^\W*(?:(?:hey|hi|ok|okay|so|and|now|please|sidekick|can you|could you|just)\W+)*\#(markVerb)\s+\S"#,
                         options: [.regularExpression, .caseInsensitive]) != nil
    }

    struct Located {
        var boxes: [CGRect]
        var missing: [String]

        /// Enough of a list was found to mark it and name the rest. Less than half ("hard" out of "hard and blue travel
        /// plans") is more likely one misheard name, which the AI can work out.
        func isMostOf(_ query: String) -> Bool {
            func words(_ s: String) -> Int { s.split(separator: " ").filter { !["and", "the", "where", "a"].contains($0) }.count }
            return !boxes.isEmpty && missing.reduce(0) { $0 + words($1) } * 2 <= words(query)
        }

        /// What to say after marking part of a list.
        var partialReply: String {
            "marked what I found, but I can't see \(missing.map { "\"\($0)\"" }.joined(separator: " or ")) on your screen."
        }
    }

    /// Finds everything asked for: the whole phrase, or else each part of a list ("a, b and c").
    static func locate(_ query: String, in lines: [ScreenTextLine]) -> Located {
        let whole = find(query, in: lines)
        if !whole.isEmpty { return Located(boxes: whole, missing: []) }
        let parts = query.components(separatedBy: " and ").map { part -> String in
            var p = part.trimmingCharacters(in: .whitespaces)
            for lead in ["where ", "the ", "a "] where p.hasPrefix(lead) { p.removeFirst(lead.count) }
            return p
        }.filter { $0.count >= 3 }
        guard parts.count > 1 else { return Located(boxes: [], missing: [query]) }
        var out = Located(boxes: [], missing: [])
        for p in parts {
            let hits = find(p, in: lines, limit: 2)
            if hits.isEmpty { out.missing.append(p) }
            out.boxes += hits.filter { !out.boxes.contains($0) }
        }
        return out
    }

    /// The line that shares the most words with a phrase that isn't on screen as heard (speech-to-text got part of it
    /// wrong). Needs at least two of its words, and half of them, so it never marks something unrelated.
    static func closest(_ query: String, in lines: [ScreenTextLine]) -> (box: CGRect, text: String, share: Double)? {
        let small: Set<String> = ["and", "the", "of", "a", "an", "to", "for", "in", "on", "is", "are", "with", "or", "at", "by"]
        let wanted = norm(query).split(separator: " ").map(String.init).filter { !small.contains($0) }
        guard wanted.count >= 2 else { return nil }
        var best: (score: Double, box: CGRect, text: String, share: Double)?
        for line in lines {
            let words = norm(line.text).split(separator: " ").map(String.init)
            var matched: [Int] = []
            for w in wanted {
                let slip = w.count >= 8 ? 2 : w.count >= 5 ? 1 : 0
                if let i = words.indices.first(where: { !matched.contains($0) && distance(words[$0], w) <= slip }) { matched.append(i) }
            }
            guard matched.count >= 2, matched.count * 2 >= wanted.count, let a = matched.min(), let b = matched.max() else { continue }
            let score = Double(matched.count) + 1 / Double(words.count + 1)
            if score > best?.score ?? 0 {
                let box = subBox(line, fromWord: words[a], toWord: words[b]) ?? line.box
                best = (score, box, words[a...b].joined(separator: " "), Double(matched.count) / Double(wanted.count))
            }
        }
        return best.map { ($0.box, $0.text, $0.share) }
    }

    /// What's written on the screen and where, for the AI (it can tell which one was meant when a word was misheard).
    /// Lines that share a word with what was heard come first, so a busy screen doesn't push them out.
    static func list(_ lines: [ScreenTextLine], near query: String, limit: Int = 45) -> String {
        let wanted = norm(query).split(separator: " ").map(String.init).filter { $0.count >= 4 }
        func shares(_ l: ScreenTextLine) -> Bool {
            norm(l.text).split(separator: " ").contains { w in wanted.contains { distance(String(w), $0) <= 1 } }
        }
        let usable = lines.filter { $0.text.count >= 3 }
        return (usable.filter(shares) + usable.filter { !shares($0) }).prefix(limit).map {
            "\(Int($0.box.midY * 1000)),\(Int($0.box.midX * 1000)) \($0.text.prefix(48))"
        }.joined(separator: "\n")
    }

    struct Hit: Equatable { var box: CGRect; var score: Int }

    /// Boxes (normalized, top-left origin) of the best matches, best first, at most `limit`.
    static func find(_ query: String, in lines: [ScreenTextLine], limit: Int = 3) -> [CGRect] {
        let q = norm(query)
        let qWords = q.split(separator: " ").map(String.init)
        guard !qWords.isEmpty else { return [] }
        var hits: [Hit] = []
        for line in lines {
            let n = norm(line.text)
            guard !n.isEmpty else { continue }
            let words = n.split(separator: " ").map(String.init)
            // Shorter lines are more specific ("Checkout" beats "Proceed to checkout and pay").
            let specificity = max(0, 20 - words.count)
            if n == q {
                hits.append(Hit(box: line.box, score: 300 + specificity))
            } else if contains(words, qWords) {
                hits.append(Hit(box: subBox(line, query) ?? line.box, score: 200 + specificity))
            } else if let box = compactMatch(qWords, words: words, line: line) {
                // Speech-to-text splits or joins words ("code based" for "codebase") and slips a letter.
                hits.append(Hit(box: box, score: 150 + specificity))
            } else if qWords.count == 1, qWords[0].count >= 4,
                      words.contains(where: { distance($0, qWords[0]) <= (qWords[0].count >= 8 ? 2 : 1) }) {
                let w = words.first { distance($0, qWords[0]) <= (qWords[0].count >= 8 ? 2 : 1) } ?? qWords[0]
                hits.append(Hit(box: subBox(line, w) ?? line.box, score: 100 + specificity))
            }
        }
        guard let best = hits.map(\.score).max() else { return [] }
        // Only the best kind of match (don't mix exact hits with typo guesses).
        let tier = best / 100
        return hits.filter { $0.score / 100 == tier }.sorted { $0.score > $1.score }.prefix(limit).map(\.box)
    }

    /// Compares with spaces removed, allowing about one slip per 7 letters, over runs of the line's words.
    static func compactMatch(_ qWords: [String], words: [String], line: ScreenTextLine) -> CGRect? {
        let cq = qWords.joined()
        guard cq.count >= 6, !words.isEmpty else { return nil }
        let tol = max(1, cq.count / 7)
        var best: (d: Int, start: Int, len: Int)?
        for start in 0..<words.count {
            for len in 1...min(words.count - start, qWords.count + 2) {
                let cw = words[start..<start + len].joined()
                guard abs(cw.count - cq.count) <= tol else { continue }
                let d = distance(cw, cq, limit: tol)
                if d <= tol, best == nil || d < best!.d { best = (d, start, len) }
            }
        }
        guard let b = best else { return nil }
        return subBox(line, fromWord: words[b.start], toWord: words[b.start + b.len - 1]) ?? line.box
    }

    /// The box from the first word to the last (found in the line's own text).
    static func subBox(_ line: ScreenTextLine, fromWord a: String, toWord b: String) -> CGRect? {
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let text = line.candidate?.string ?? line.text
        guard let ra = text.range(of: a, options: opts),
              let rb = text.range(of: b, options: opts, range: ra.lowerBound..<text.endIndex) else { return nil }
        let r = ra.lowerBound..<rb.upperBound
        if let c = line.candidate, let obs = try? c.boundingBox(for: r) { return ScreenText.topLeft(obs.boundingBox) }
        let total = CGFloat(text.count)
        guard total > 0 else { return nil }
        let start = CGFloat(text.distance(from: text.startIndex, to: r.lowerBound)) / total
        let len = CGFloat(text.distance(from: r.lowerBound, to: r.upperBound)) / total
        return CGRect(x: line.box.minX + line.box.width * start, y: line.box.minY, width: line.box.width * len, height: line.box.height)
    }

    /// For AI circles: the matching text closest to where the AI pointed (normalized 0–1000, y first),
    /// so the circle lands exactly on the words instead of near them.
    static func snap(query: String, nearY y: Double, x: Double, in lines: [ScreenTextLine], maxDistance: Double = 300) -> CGRect? {
        let hits = find(query, in: lines, limit: 10)
        let scored = hits.map { b -> (CGRect, Double) in
            let dx = Double(b.midX) * 1000 - x, dy = Double(b.midY) * 1000 - y
            return (b, (dx * dx + dy * dy).squareRoot())
        }
        guard let best = scored.min(by: { $0.1 < $1.1 }) else { return nil }
        // One clear match anywhere is right even if the AI was far off; among several, trust the nearest only if close.
        return hits.count == 1 || best.1 <= maxDistance ? best.0 : nil
    }

    /// Does `words` contain `query` as a run of whole words?
    static func contains(_ words: [String], _ query: [String]) -> Bool {
        guard query.count <= words.count else { return false }
        for i in 0...(words.count - query.count) where Array(words[i..<i + query.count]) == query { return true }
        return false
    }

    /// The part of the line's box covering `part`: Vision's exact box when there is one, else a share of the width.
    static func subBox(_ line: ScreenTextLine, _ part: String) -> CGRect? {
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if let c = line.candidate, let r = c.string.range(of: part, options: opts),
           let obs = try? c.boundingBox(for: r) {
            return ScreenText.topLeft(obs.boundingBox)
        }
        guard let r = line.text.range(of: part, options: opts), !line.text.isEmpty else { return nil }
        let total = CGFloat(line.text.count)
        let start = CGFloat(line.text.distance(from: line.text.startIndex, to: r.lowerBound)) / total
        let len = CGFloat(line.text.distance(from: r.lowerBound, to: r.upperBound)) / total
        return CGRect(x: line.box.minX + line.box.width * start, y: line.box.minY, width: line.box.width * len, height: line.box.height)
    }

    /// Lowercase, no accents, punctuation as spaces.
    static func norm(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// Edit distance; anything over `limit` comes back as `limit + 1` early.
    static func distance(_ a: String, _ b: String, limit: Int = 2) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if abs(a.count - b.count) > limit { return limit + 1 }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    /// A normalized top-left box → global AppKit rect, padded so a circle drawn around it doesn't cover the text.
    static func screenRect(_ box: CGRect, mapper: CoordinateMapper) -> CGRect {
        let a = mapper.screenPoint(normY: Double(box.minY * 1000), normX: Double(box.minX * 1000))
        let b = mapper.screenPoint(normY: Double(box.maxY * 1000), normX: Double(box.maxX * 1000))
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return r.insetBy(dx: -max(12, r.width * 0.12), dy: -max(9, r.height * 0.45))
    }
}
