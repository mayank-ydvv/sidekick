import AppKit

/// Commands Sidekick carries out instantly on the Mac, with no AI round trip: "open apple music", "launch safari",
/// "switch to slack", "quit spotify". Anything it isn't sure about goes to the AI as usual.
enum QuickCommand: Equatable {
    case open(URL, name: String)
    case quit(NSRunningApplication, name: String)
    /// "open whatsapp in the notch"
    case notch(bundleID: String, name: String)
    /// "close the app in the notch"
    case closeNotch

    /// Apps in the notch, for the two commands above.
    @MainActor static weak var apps: AppsInNotch?

    /// What to say/show after doing it.
    var reply: String {
        switch self {
        case .open(_, let name): "opening \(name.lowercased())"
        case .quit(_, let name): "quitting \(name.lowercased())"
        case .notch(_, let name): "opening \(name.lowercased()) in the notch"
        case .closeNotch: "putting it back"
        }
    }

    // MARK: Parsing (pure, tested)

    enum Verb: Equatable { case open, quit }

    static let openVerbs = ["open up", "open", "launch", "start", "bring up", "pull up", "switch to", "go to"]
    static let quitVerbs = ["quit", "close the app", "exit"]
    static let politeStart = ["hey sidekick", "sidekick", "hey", "ok", "okay", "please", "can you", "could you", "would you", "will you",
                              "can u", "just", "kindly", "yo", "bro", "bhai"]
    static let politeEnd = ["for me", "please", "now", "app", "application", "right now", "quickly", "bro", "bhai", "yaar"]

    /// Splits "could you open apple music for me please" into (.open, "apple music"). Nil for anything that isn't
    /// a bare open/quit command (questions, "open the file i was working on", multi-step requests).
    static func parse(_ text: String) -> (Verb, String)? {
        var s = text.lowercased().replacingOccurrences(of: "’", with: "'")
        s = s.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "'.")).inverted).joined(separator: " ")
        s = s.replacingOccurrences(of: ".", with: " ").split(separator: " ").joined(separator: " ")
        var changed = true
        while changed {
            changed = false
            for p in politeStart where s == p || s.hasPrefix(p + " ") { s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces); changed = true }
        }
        var verb: Verb?
        for v in openVerbs where s.hasPrefix(v + " ") { verb = .open; s = String(s.dropFirst(v.count + 1)); break }
        if verb == nil { for v in quitVerbs where s.hasPrefix(v + " ") { verb = .quit; s = String(s.dropFirst(v.count + 1)); break } }
        guard let verb else { return nil }
        changed = true
        while changed {
            changed = false
            for p in politeEnd where s.hasSuffix(" " + p) { s = String(s.dropLast(p.count + 1)); changed = true }
        }
        for article in ["the ", "my ", "up "] where s.hasPrefix(article) { s = String(s.dropFirst(article.count)) }
        s = s.trimmingCharacters(in: .whitespaces)
        // An app name is short and has no joining words ("open safari and search…", "open the file from yesterday").
        let words = s.split(separator: " ")
        guard (1...4).contains(words.count), words.allSatisfy({ !["and", "then", "in", "on", "with", "from", "to", "that", "this", "it", "file", "folder", "tab", "website", "page", "link"].contains(String($0)) }) else { return nil }
        return (verb, s)
    }

    /// "open whatsapp in the notch", "put spotify up in the notch": the app's name. "close the app in the notch": an
    /// empty name. Nil for anything else. The speech model often writes "notch" as another word that sounds like it.
    static func parseNotch(_ text: String) -> (Verb, String)? {
        var s = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined(separator: " ")
        s = s.split(separator: " ").joined(separator: " ")
        var changed = true
        while changed {
            changed = false
            for p in politeStart where s.hasPrefix(p + " ") { s = String(s.dropFirst(p.count + 1)); changed = true }
            for p in politeEnd where s.hasSuffix(" " + p) && !p.hasPrefix("app") { s = String(s.dropLast(p.count + 1)); changed = true }
        }
        let open = "open up|open|launch|start|show me|show|bring up|bring|pull up|put|pop|get|use"
        let close = "close|hide|remove|dismiss|put back|put away|take"
        let place = "(?:up |down |back )?(?:in|into|inside|under|on|to|at|from|out of|off) (?:the |my |your )?(?:notch|knotch|nautch|notche|natch)(?: bar| area)?"
        func name(after verbs: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: "^(?:\(verbs)) (.+?) \(place)$"),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
            var n = String(s[r])
            for a in ["the ", "my "] where n.hasPrefix(a) { n = String(n.dropFirst(a.count)) }
            for e in [" app", " window"] where n.hasSuffix(e) { n = String(n.dropLast(e.count)) }
            return n.split(separator: " ").count <= 4 && !n.contains(" and ") ? n : nil
        }
        if let n = name(after: close) { return (.quit, ["app", "window", "it", "that", "this"].contains(n) ? "" : n) }
        if let n = name(after: open) { return (.open, n) }
        if s.range(of: "^(?:\(close)) (?:the |my )?(?:notch|knotch) (?:app|window)$", options: .regularExpression) != nil { return (.quit, "") }
        return nil
    }

    /// Other names people use for apps.
    static let aliases: [String: String] = [
        "apple music": "music", "itunes": "music", "apple tv": "tv", "apple podcasts": "podcasts", "apple maps": "maps",
        "apple notes": "notes", "chrome": "google chrome", "vs code": "visual studio code", "vscode": "visual studio code",
        "settings": "system settings", "system preferences": "system settings", "preferences": "system settings",
        "app store": "app store", "terminal app": "terminal", "word": "microsoft word", "excel": "microsoft excel",
        "powerpoint": "microsoft powerpoint", "outlook": "microsoft outlook", "teams": "microsoft teams", "edge": "microsoft edge",
        "photoshop": "adobe photoshop", "messages app": "messages", "imessage": "messages", "whats app": "whatsapp",
        "facetime": "facetime", "calculator app": "calculator", "files": "finder", "brave": "brave browser",
    ]

    static func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Picks the app for a spoken name from installed app names; only a confident match.
    static func match(_ spoken: String, among names: [String]) -> String? {
        let want = key(aliases[spoken] ?? spoken)
        guard want.count >= 2 else { return nil }
        let keyed = names.map { ($0, key($0)) }
        if let exact = keyed.first(where: { $0.1 == want }) { return exact.0 }
        if let exact = keyed.first(where: { $0.1 == "apple" + want || "apple" + $0.1 == want }) { return exact.0 }
        // "spotify" ↔ "Spotify Premium"? Only when exactly one app starts with it and it's at least 4 letters.
        let starts = keyed.filter { $0.1.hasPrefix(want) }
        if want.count >= 4, starts.count == 1 { return starts[0].0 }
        return nil
    }

    // MARK: Resolving on this Mac

    static let appFolders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                             NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"]

    /// name → app URL for every installed app (first found wins).
    static func installedApps() -> [String: URL] {
        var out: [String: URL] = [:]
        let fm = FileManager.default
        for folder in appFolders {
            guard let items = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for item in items where item.hasSuffix(".app") {
                let name = String(item.dropLast(4))
                if out[name] == nil { out[name] = URL(fileURLWithPath: folder).appendingPathComponent(item) }
            }
        }
        if out["Finder"] == nil { out["Finder"] = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app") }
        return out
    }

    /// The command for this text, if it's one Sidekick can do right away on this Mac.
    @MainActor
    static func resolve(_ text: String) -> QuickCommand? {
        if let (verb, spoken) = parseNotch(text) {
            if verb == .quit { return apps?.isOpen == true ? .closeNotch : nil }
            let installed = installedApps()
            guard let name = match(spoken, among: Array(installed.keys)), let url = installed[name],
                  let id = Bundle(url: url)?.bundleIdentifier else { return nil }
            return .notch(bundleID: id, name: name)
        }
        guard let (verb, spoken) = parse(text) else { return nil }
        switch verb {
        case .open:
            let apps = installedApps()
            guard let name = match(spoken, among: Array(apps.keys)), let url = apps[name] else { return nil }
            return .open(url, name: name)
        case .quit:
            let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            let names = running.compactMap(\.localizedName)
            guard let name = match(spoken, among: names), let app = running.first(where: { $0.localizedName == name }),
                  app.bundleIdentifier != "com.apple.finder" else { return nil }
            return .quit(app, name: name)
        }
    }

    /// Does it, and returns what to say.
    @MainActor
    func perform() -> String {
        switch self {
        case .open(let url, _):
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        case .quit(let app, _):
            app.terminate()   // the app still asks about unsaved work
        case .notch(let id, let name):
            if let said = Self.apps?.open(id, name: name) { return said }
        case .closeNotch:
            Self.apps?.close()
        }
        return reply
    }
}
