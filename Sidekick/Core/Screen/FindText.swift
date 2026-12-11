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
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { obs in
            guard let c = obs.topCandidates(1).first else { return nil }
            return ScreenTextLine(text: c.string, box: topLeft(obs.boundingBox), candidate: c)
        }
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
        t = t.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: CharacterSet(charactersIn: ".?!;: "))
        for polite in ["hey sidekick ", "sidekick ", "can you tell me ", "can you show me ", "could you show me ", "please ", "tell me "] where t.hasPrefix(polite) {
            t.removeFirst(polite.count)
        }
        if t.hasSuffix(" please") { t.removeLast(7) }
        let patterns = [
            #"^(?:where(?:'s| is| are| does it say| it says)|where do i see) (.+?)(?: written| on (?:the|my|this) (?:screen|page)| here)?$"#,
            #"^(?:find|locate|show me|point (?:to|at)) (?:the (?:word|text) )(.+?)(?: on (?:the|my|this) (?:screen|page))?$"#,
            #"^(?:find|locate|show me|point (?:to|at)) (.+?) on (?:the|my|this) (?:screen|page)$"#,
            #"^(?:show me |tell me )?where (.+?) is(?: written)?(?: on (?:the|my|this) (?:screen|page))?$"#,
            #"^(?:circle|highlight) (?:the (?:word|text) )?(.+?)$"#,
        ]
        for p in patterns {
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
            guard q.count >= 3, q.count <= 60, !skip.contains(q), q.split(separator: " ").count <= 6 else { return nil }
            return q
        }
        return nil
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

    /// Edit distance (small strings only).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if abs(a.count - b.count) > 2 { return 3 }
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

/// Spots a closed loop in the path the pointer made while the talk key is held (circling something).
enum MarkerLoop {
    /// If the newest point closes a loop around an area, the index range of that loop.
    static func detect(_ pts: [CGPoint], closeDistance: CGFloat = 22, minLength: CGFloat = 150, minSize: CGFloat = 32,
                       lookBack: Int = 360) -> ClosedRange<Int>? {
        guard pts.count > 8, let last = pts.last else { return nil }
        var length: CGFloat = 0
        let stop = max(0, pts.count - 1 - lookBack)
        var i = pts.count - 2
        while i >= stop {
            length += hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            if length >= minLength, hypot(pts[i].x - last.x, pts[i].y - last.y) <= closeDistance {
                let loop = Array(pts[i...])
                let xs = loop.map(\.x), ys = loop.map(\.y)
                let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
                // A real loop encloses area; a back-and-forth scribble doesn't.
                if w >= minSize, h >= minSize, abs(area(loop)) >= w * h * 0.3 { return i...(pts.count - 1) }
            }
            i -= 1
        }
        return nil
    }

    /// Shoelace area of a closed polygon.
    static func area(_ p: [CGPoint]) -> CGFloat {
        guard p.count > 2 else { return 0 }
        var s: CGFloat = 0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return s / 2
    }

    /// The box around strokes, as 0–1000 screenshot coordinates (for telling the AI where the user circled).
    static func describe(_ strokes: [[CGPoint]], mapper: CoordinateMapper) -> String? {
        let pts = strokes.flatMap { $0 }
        guard !pts.isEmpty else { return nil }
        let ns = pts.map { mapper.normalized(screen: $0) }
        let ys = ns.map(\.y), xs = ns.map(\.x)
        func r(_ v: Double) -> Int { Int(max(0, min(1000, v)).rounded()) }
        return "y \(r(ys.min()!))–\(r(ys.max()!)), x \(r(xs.min()!))–\(r(xs.max()!))"
    }
}
