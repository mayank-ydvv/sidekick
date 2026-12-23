import Foundation

/// Fast, local cleanup for dictated text. Pure; O(n).
enum TextCleaner {
    static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "hmm", "mm"]

    /// Spoken punctuation/commands → symbols. Longest phrases first.
    static let spoken: [(String, String)] = [
        ("new paragraph", "\n\n"), ("new line", "\n"), ("next line", "\n"),
        ("question mark", "?"), ("exclamation mark", "!"), ("exclamation point", "!"),
        ("full stop", "."), ("period", "."), ("comma", ","), ("colon", ":"), ("semicolon", ";"),
    ]

    static func clean(_ input: String) -> String {
        var words = tokenize(input)
        // 1) Spoken commands (matched case-insensitively, ignoring punctuation Whisper glued on).
        var out: [String] = []
        var i = 0
        outer: while i < words.count {
            for (phrase, symbol) in spoken {
                let parts = phrase.split(separator: " ").map(String.init)
                if i + parts.count <= words.count,
                   zip(parts, words[i..<(i + parts.count)]).allSatisfy({ $0 == bare($1) }),
                   !isOrdinary(phrase, before: i > 0 ? bare(words[i - 1]) : "",
                               after: i + parts.count < words.count ? bare(words[i + parts.count]) : "") {
                    out.append(symbol)
                    i += parts.count
                    continue outer
                }
            }
            if !isFiller(words[i], before: i > 0 ? words[i - 1] : "") { out.append(words[i]) }
            i += 1
        }
        words = out
        // 2) Join, attaching punctuation tokens to the previous word.
        var text = ""
        for w in words {
            if w == "\n" || w == "\n\n" {
                text = trimTrailingSpaces(text) + w
            } else if [".", ",", "?", "!", ":", ";"].contains(w) {
                text = trimTrailingSpaces(text)
                // Replace punctuation Whisper already added ("hello, comma" → "hello,").
                if let last = text.last, ".,?!:;".contains(last) { text.removeLast() }
                text += w
            } else {
                if !text.isEmpty, !(text.last?.isNewline ?? false) { text += " " }
                text += w
            }
        }
        // 3) Tidy: drop stray commas left by removed fillers, capitalize sentence starts.
        text = text.replacingOccurrences(of: " ,", with: ",")
        while text.contains(",,") { text = text.replacingOccurrences(of: ",,", with: ",") }
        if text.hasPrefix(",") { text.removeFirst() }
        return capitalizeSentences(text.trimmingCharacters(in: .whitespaces))
    }

    private static let articles: Set<String> = ["the", "a", "an", "each", "every", "my", "your", "his", "their", "our"]
    private static let periods: Set<String> = ["trial", "time", "grace", "notice", "free", "long", "short", "same", "whole", "waiting", "brief"]

    /// The words themselves are meant, not the sign: "the trial period ends", "a period of time", "a new line of shoes".
    static func isOrdinary(_ phrase: String, before: String, after: String) -> Bool {
        articles.contains(before) || after == "of" || (phrase == "period" && periods.contains(before))
    }

    /// "um", "uh"… but not "10 mm" or "the ER".
    private static func isFiller(_ word: String, before: String) -> Bool {
        guard fillers.contains(bare(word)) else { return false }
        if bare(word) == "mm", before.last?.isNumber == true { return false }
        let letters = word.filter(\.isLetter)
        return !(letters.count == 2 && letters == letters.uppercased())
    }

    private static func tokenize(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    /// Lowercased word without surrounding punctuation.
    static func bare(_ w: String) -> String {
        w.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    private static func trimTrailingSpaces(_ s: String) -> String {
        var t = s
        while t.last == " " { t.removeLast() }
        return t
    }

    static func capitalizeSentences(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var capNext = true
        for ch in s {
            if capNext, ch.isLetter {
                out += ch.uppercased()
                capNext = false
                continue
            }
            out.append(ch)
            if ".?!\n".contains(ch) { capNext = true }
            else if !ch.isWhitespace { capNext = false }
        }
        return out
    }
}
