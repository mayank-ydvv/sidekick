import Foundation

/// How dictated text should look in the app you're typing into. Pure.
enum DictationStyle: String, Equatable, Sendable {
    /// Slack, Messages, WhatsApp…: casual — no full stop at the end of a one-line message.
    case chat
    /// Mail, Outlook…: proper sentences, ending with punctuation.
    case email
    /// Terminals and code editors: literal — no capital at the start, no full stop at the end.
    case code
    /// Everything else: clean sentences, as typed today.
    case document

    static let chatApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "desktop.WhatsApp",
        "com.hnc.Discord", "ru.keepcoder.Telegram", "com.microsoft.teams2", "com.microsoft.teams",
        "com.facebook.archon", "org.whispersystems.signal-desktop",
    ]
    static let emailApps: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
    ]
    static let codeApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
        "com.sublimetext.4", "net.kovidgoyal.kitty", "co.zeit.hyper",
    ]

    static func of(bundleID: String?) -> DictationStyle {
        guard let id = bundleID else { return .document }
        if chatApps.contains(id) { return .chat }
        if emailApps.contains(id) { return .email }
        if codeApps.contains(id) || id.hasPrefix("com.jetbrains.") { return .code }
        return .document
    }

    func apply(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return t }
        switch self {
        case .chat:
            if t.hasSuffix("."), !t.hasSuffix(".."), Self.sentenceCount(t) == 1 { t.removeLast() }
        case .email:
            if let last = t.last, last.isLetter || last.isNumber { t += "." }
        case .code:
            if t.hasSuffix("."), !t.hasSuffix("..") { t.removeLast() }
            t = Self.lowercasingFirstWord(t)
        case .document:
            break
        }
        return t
    }

    /// A line for the ai polish prompt.
    var polishHint: String {
        switch self {
        case .chat: "It's a chat message: keep it casual and short, no full stop at the end of a one-line message."
        case .email: "It's an email: clear, complete sentences with proper punctuation."
        case .code: "It's going into a terminal or code editor: keep it literal (commands, file names, code words exactly as said), no capital at the start and no full stop at the end."
        case .document: "It's a document: clean, natural sentences."
        }
    }

    static func sentenceCount(_ t: String) -> Int {
        let body = t.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
        return body.split(whereSeparator: { ".?!\n".contains($0) }).count
    }

    /// "Git status" → "git status", but never "I", "I'm", an acronym ("API") or a name with inner capitals ("iPhone").
    static func lowercasingFirstWord(_ t: String) -> String {
        let firstWord = t.prefix { !$0.isWhitespace }
        let bare = firstWord.trimmingCharacters(in: .punctuationCharacters)
        guard let first = bare.first, first.isUppercase, bare != "I", !bare.hasPrefix("I'"),
              !bare.dropFirst().contains(where: \.isUppercase) else { return t }
        return first.lowercased() + t.dropFirst()
    }
}

/// Things you can say while dictating instead of text. Pure.
enum DictationCommand: Equatable, Sendable {
    /// "scratch that": remove what you just dictated (the phrase as said).
    case scratch(String)
    /// "make that shorter", "translate this to hindi"…: rewrite your selection, or what you just dictated.
    case rewrite(String)

    static let scratchPhrases: Set<String> = ["scratch that", "delete that", "undo that", "scratch it", "never mind", "nevermind", "remove that"]
    /// Ordinary words too: typed as text when there's nothing to undo.
    static let softScratch: Set<String> = ["never mind", "nevermind"]
    static let rewriteStarts = [
        "make that", "make this", "make it", "rewrite that", "rewrite this", "rewrite it", "rephrase that", "rephrase this",
        "translate that", "translate this", "translate it", "shorten that", "shorten this", "fix that", "fix this",
        "fix the grammar", "turn that into", "turn this into", "change that to", "change this to", "summarize that",
        "summarize this", "expand that", "expand this",
    ]
    /// Longer than this is dictation that happens to start like a command ("make it to the station by six and…").
    static let maxCommandWords = 8

    static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(.whitespaces).union(CharacterSet(charactersIn: "'")).inverted)
            .joined()
            .split(separator: " ").joined(separator: " ")
    }

    static func parse(_ text: String) -> DictationCommand? {
        let n = normalized(text)
        if scratchPhrases.contains(n) { return .scratch(n) }
        let words = n.split(separator: " ")
        guard words.count >= 2, words.count <= maxCommandWords,
              rewriteStarts.contains(where: { n == $0 || n.hasPrefix($0 + " ") }) else { return nil }
        return .rewrite(n)
    }

    /// "meet at five, scratch that, meet at six" → "Meet at six": keeps only what came after the last "scratch that".
    static func dropScratched(_ text: String) -> String {
        let lower = text.lowercased()
        guard let r = lower.range(of: "scratch that", options: .backwards) else { return text }
        let tail = text[r.upperBound...].trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        guard !tail.isEmpty else { return "" }   // "… scratch that" at the very end: drop the whole thing
        return TextCleaner.capitalizeSentences(tail.last.map { ".?!".contains($0) } == true ? tail : tail + (text.hasSuffix(".") ? "." : ""))
    }
}
