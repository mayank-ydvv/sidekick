import AppKit
import ApplicationServices

/// Browser actions for the task agent: see your open tabs, switch to one, read the page you're on, fill in a form and
/// click a link or button. Pages are read through Accessibility (works in Safari and Chromium browsers with no extra
/// settings); tabs through AppleScript. Never types passwords or card numbers, and clicking anything that sends,
/// buys, posts or deletes always asks first.
enum BrowserTools {
    static let all: [AgentTool] = [tabs, switchTab, read, fill, click]
    /// Tools that act on the page (asked once per task, like other computer use).
    static let acting: Set<String> = ["browser_switch_tab", "browser_fill", "browser_click"]

    enum Family: Equatable { case safari, chromium }

    struct Browser: Equatable {
        var name: String
        var bundleID: String
        var family: Family
    }

    static let known: [Browser] = [
        Browser(name: "Safari", bundleID: "com.apple.Safari", family: .safari),
        Browser(name: "Safari Technology Preview", bundleID: "com.apple.SafariTechnologyPreview", family: .safari),
        Browser(name: "Chrome", bundleID: "com.google.Chrome", family: .chromium),
        Browser(name: "Arc", bundleID: "company.thebrowser.Browser", family: .chromium),
        Browser(name: "Brave", bundleID: "com.brave.Browser", family: .chromium),
        Browser(name: "Edge", bundleID: "com.microsoft.edgemac", family: .chromium),
        Browser(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", family: .chromium),
    ]

    struct Tab: Equatable {
        var browser: String
        var window: Int
        var index: Int
        var active: Bool
        var title: String
        var url: String
    }

    // MARK: AppleScript (pure, tested)

    /// Lists every tab as "window<TAB>tab<TAB>active<TAB>title<TAB>url" lines.
    static func listScript(_ b: Browser) -> String {
        let title = b.family == .safari ? "name" : "title"
        let active = b.family == .safari
            ? "(index of current tab of window w)"
            : "(active tab index of window w)"
        return """
        set sep to ASCII character 9
        set out to ""
        tell application id "\(b.bundleID)"
            repeat with w from 1 to count of windows
                set act to 0
                try
                    set act to \(active)
                end try
                try
                    repeat with t from 1 to count of tabs of window w
                        set out to out & w & sep & t & sep & (t = act) & sep & (\(title) of tab t of window w) & sep & (URL of tab t of window w) & linefeed
                    end repeat
                end try
            end repeat
        end tell
        return out
        """
    }

    static func switchScript(_ b: Browser, window: Int, tab: Int) -> String {
        let select = b.family == .safari
            ? "set current tab of window \(window) to tab \(tab) of window \(window)"
            : "set active tab index of window \(window) to \(tab)"
        return """
        tell application id "\(b.bundleID)"
            \(select)
            set index of window \(window) to 1
            activate
        end tell
        return "ok"
        """
    }

    static func parseTabs(_ output: String, browser: String) -> [Tab] {
        output.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 5, let w = Int(f[0]), let t = Int(f[1]) else { return nil }
            return Tab(browser: browser, window: w, index: t, active: f[2] == "true", title: f[3], url: f[4])
        }
    }

    static func format(_ tabs: [Tab]) -> String {
        tabs.map { "[\($0.browser) w\($0.window) t\($0.index)\($0.active ? " · active" : "")] \($0.title.isEmpty ? "(untitled)" : $0.title) — \($0.url)" }
            .joined(separator: "\n")
    }

    // MARK: Matching (pure, tested)

    /// Lowercased words only, for comparing labels.
    static func norm(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// How well a field/button label matches what the model asked for: 3 exact, 2 starts with, 1 contains, 0 no.
    static func score(label: String, query: String) -> Int {
        let l = norm(label), q = norm(query)
        guard !l.isEmpty, !q.isEmpty else { return 0 }
        if l == q { return 3 }
        // The label's own words must all be in what was asked: a button called "x" isn't the "next" button.
        let asked = " \(q) ", inLabel = " \(l) "
        if inLabel.hasPrefix(asked) || asked.hasPrefix(inLabel) || (q.count >= 3 && l.hasPrefix(q)) { return 2 }
        if asked.contains(inLabel) || inLabel.contains(asked) || (q.count >= 3 && l.contains(q)) { return 1 }
        return 0
    }

    /// Sites that play music or video, for finding the playing tab when its title doesn't say.
    static let mediaSites = ["youtube.com", "youtu.be", "netflix.com", "primevideo.com", "hotstar.com", "jiocinema.com",
                             "spotify.com", "soundcloud.com", "twitch.tv", "vimeo.com", "music.apple.com", "tv.apple.com",
                             "disneyplus.com", "hulu.com", "max.com", "gaana.com", "jiosaavn.com", "wynk.in", "zee5.com",
                             "sonyliv.com", "dailymotion.com", "crunchyroll.com", "mxplayer.in", "deezer.com", "tidal.com"]

    static func isMediaSite(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        return mediaSites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The tab that's most likely playing: the tab whose title has what's playing in it (YouTube's
    /// "(2) Song – YouTube", Spotify's "Song • Artist"), else a tab on a music/video site. The active tab wins ties.
    static func mediaTab(_ tabs: [Tab], title: String, artist: String) -> Tab? {
        let t = norm(title), a = norm(artist)
        let titleWords = Set(t.split(separator: " "))
        func score(_ tab: Tab) -> Int {
            let name = norm(tab.title)
            let words = Set(name.split(separator: " "))
            if t.count >= 3, name.contains(t) { return !a.isEmpty && name.contains(a) ? 5 : 4 }
            if titleWords.count >= 2 {
                let shared = titleWords.intersection(words).count
                if Double(shared) / Double(titleWords.count) >= 0.6 { return 3 }
            }
            return isMediaSite(tab.url) ? 1 : 0
        }
        let scored = tabs.map { ($0, score($0)) }.filter { $0.1 > 0 }
        return scored.max { l, r in
            if l.1 != r.1 { return l.1 < r.1 }
            if l.0.active != r.0.active { return !l.0.active }
            return l.0.window > r.0.window   // front window first
        }?.0
    }

    /// Clicks that send, buy, post, delete or sign up for something always need the user's ok.
    static func isOutwardFacing(_ label: String) -> Bool {
        let words = Set(norm(label).split(separator: " ").map(String.init))
        let risky: Set<String> = ["submit", "send", "buy", "pay", "purchase", "order", "checkout", "delete", "remove", "post",
                                  "publish", "confirm", "subscribe", "book", "reserve", "transfer", "donate", "apply", "share",
                                  "reply", "tweet", "upload", "register", "signup", "unsubscribe", "accept", "agree", "place", "comment"]
        if !words.isDisjoint(with: risky) { return true }
        let n = norm(label)
        return n.contains("sign up") || n.contains("log out") || n.contains("sign out")
    }

    // MARK: Finding the browser

    static func running() -> [(Browser, NSRunningApplication)] {
        let apps = NSWorkspace.shared.runningApplications
        return known.compactMap { b in apps.first { $0.bundleIdentifier == b.bundleID }.map { (b, $0) } }
    }

    /// The browser the model named, else the frontmost one, else the first running one.
    static func pick(_ name: String?) -> (Browser, NSRunningApplication)? {
        let all = running()
        if let name, !name.isEmpty {
            let n = norm(name)
            return all.first { norm($0.0.name) == n || n.contains(norm($0.0.name)) || norm($0.0.name).contains(n) }
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return all.first { $0.0.bundleID == front } ?? all.first
    }

    // MARK: Tools

    static let tabs = AgentTool(
        name: "browser_tabs",
        description: "List the tabs open in the user's browsers (Safari, Chrome, Arc, Brave, Edge, Vivaldi): browser, window, tab number, title and URL. Use it for \"my open tabs\", \"that article I had open\", or before browser_switch_tab.",
        parameters: Schema.object([:]),
        requiresConfirmation: { _, _ in false },
        run: { _, _ in
            let open = await MainActor.run { running() }
            guard !open.isEmpty else { return ToolResult(text: "no supported browser is open") }
            var all: [Tab] = []
            for (b, _) in open {
                guard let out = await BrowserURL.run(listScript(b), timeout: 5) else {
                    all.append(Tab(browser: b.name, window: 0, index: 0, active: false,
                                   title: "(couldn't read — allow Sidekick to control \(b.name) in System Settings → Privacy → Automation)", url: ""))
                    continue
                }
                all += parseTabs(out, browser: b.name)
            }
            return ToolResult(text: all.isEmpty ? "no tabs open" : String(format(all).prefix(20_000)))
        })

    static let switchTab = AgentTool(
        name: "browser_switch_tab",
        description: "Bring a tab to the front, by browser, window and tab number from browser_tabs.",
        parameters: Schema.object(["browser": Schema.string("e.g. Chrome, Safari"), "window": Schema.integer("Window number"),
                                   "tab": Schema.integer("Tab number")], required: ["browser", "window", "tab"]),
        requiresConfirmation: { _, _ in false },
        run: { args, _ in
            guard let w = args["window"] as? Int, let t = args["tab"] as? Int,
                  let (b, _) = await MainActor.run(body: { pick(args["browser"] as? String) }) else { return .error("that browser isn't open") }
            guard await BrowserURL.run(switchScript(b, window: w, tab: t), timeout: 5) != nil else {
                return .error("couldn't switch to window \(w) tab \(t) in \(b.name) — list the tabs again, they may have changed")
            }
            return ToolResult(text: "switched \(b.name) to window \(w) tab \(t)")
        })

    static let read = AgentTool(
        name: "browser_read",
        description: "Read the page that's open in the browser right now (the active tab): its text, headings, links, buttons and form fields — including pages the user is logged into. For another tab, use browser_switch_tab first (or fetch_url for a public page).",
        parameters: Schema.object(["browser": Schema.string("Optional: which browser, e.g. Chrome")]),
        requiresConfirmation: { _, _ in false },
        run: { args, _ in
            guard let (b, app) = await MainActor.run(body: { pick(args["browser"] as? String) }) else { return .error("no supported browser is open") }
            guard let page = PageAX.webArea(pid: app.processIdentifier, chromium: b.family == .chromium) else {
                return .error("couldn't read the page in \(b.name) — is a normal web page open?")
            }
            let text = PageAX.text(of: page)
            return ToolResult(text: "\(b.name) page:\n" + (text.isEmpty ? "(no readable text)" : text))
        })

    static let fill = AgentTool(
        name: "browser_fill",
        description: "Fill in form fields on the page open in the browser, matched by their label or placeholder (as shown by browser_read). Text fields get the value; checkboxes take \"true\"/\"false\". Doesn't submit — use browser_click for that. Never use for passwords, card numbers or codes.",
        parameters: Schema.object([
            "fields": Schema.array("Fields to fill", items: Schema.object(["field": Schema.string("Label or placeholder"),
                                                                           "value": Schema.string("Value to enter")], required: ["field", "value"])),
            "browser": Schema.string("Optional: which browser"),
        ], required: ["fields"]),
        requiresConfirmation: { _, _ in false },
        run: { args, _ in
            guard let list = args["fields"] as? [[String: Any]], !list.isEmpty else { return .error("no fields given") }
            guard let (b, app) = await MainActor.run(body: { pick(args["browser"] as? String) }) else { return .error("no supported browser is open") }
            guard let page = PageAX.webArea(pid: app.processIdentifier, chromium: b.family == .chromium) else { return .error("couldn't find the page") }
            let fields = PageAX.fields(in: page)
            var report: [String] = []
            for item in list {
                guard let want = item["field"] as? String, let value = item["value"] as? String else { continue }
                if ComputerUse.looksSensitive(value) { report.append("\(want): skipped — i don't enter card numbers or codes"); continue }
                let best = fields.map { ($0, score(label: $0.label, query: want)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
                guard let f = best else { report.append("\(want): not found"); continue }
                if f.secure { report.append("\(want): that's a password field — the user types it"); continue }
                let ok = await PageAX.set(f, value: value, app: app)
                report.append("\(want) → \"\(f.label)\": \(ok ? "filled" : "couldn't fill")")
            }
            if report.contains(where: { $0.hasSuffix("not found") }) {
                report.append("fields on the page: " + fields.prefix(40).map { "\"\($0.label)\"" }.joined(separator: ", "))
            }
            return ToolResult(text: report.joined(separator: "\n"))
        })

    static let click = AgentTool(
        name: "browser_click",
        description: "Click a link or button on the page open in the browser, by its text (as shown by browser_read). Buttons that send, buy, post, delete or sign up ask the user first.",
        parameters: Schema.object(["text": Schema.string("The link or button text"), "browser": Schema.string("Optional: which browser")],
                                  required: ["text"]),
        requiresConfirmation: { args, _ in isOutwardFacing(args["text"] as? String ?? "") },
        run: { args, _ in
            guard let want = args["text"] as? String else { return .error("missing text") }
            guard let (b, app) = await MainActor.run(body: { pick(args["browser"] as? String) }) else { return .error("no supported browser is open") }
            guard let page = PageAX.webArea(pid: app.processIdentifier, chromium: b.family == .chromium) else { return .error("couldn't find the page") }
            let targets = PageAX.clickables(in: page)
            guard let best = targets.map({ ($0, score(label: $0.label, query: want)) }).filter({ $0.1 > 0 }).max(by: { $0.1 < $1.1 })?.0 else {
                return .error("no link or button called \"\(want)\". on the page: " + targets.prefix(40).map { "\"\($0.label)\"" }.joined(separator: ", "))
            }
            // The label actually clicked might be riskier than what the model asked for ("send" vs "send now").
            if isOutwardFacing(best.label), !isOutwardFacing(want) {
                return .error("the closest match is \"\(best.label)\", which sends or changes something — call browser_click with that exact text so the user can approve it")
            }
            if AXUIElementPerformAction(best.element, kAXPressAction as CFString) == .success {
                return ToolResult(text: "clicked \"\(best.label)\"")
            }
            if let f = AXTree.frame(best.element, primaryHeight: ComputerUse.primaryHeight) {
                await MainActor.run { _ = app.activate() }
                await ComputerUse.synthClick(CGPoint(x: f.midX, y: f.midY))
                return ToolResult(text: "clicked \"\(best.label)\" (mouse)")
            }
            return .error("couldn't click \"\(best.label)\"")
        })
}

/// Reading and operating a web page through the browser's accessibility tree.
enum PageAX {
    struct Item: @unchecked Sendable {
        var element: AXUIElement
        var role: String
        var label: String
        var secure = false
    }

    /// The web content of the browser's front window.
    static func webArea(pid: pid_t, chromium: Bool) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if chromium {
            // Chromium builds its accessibility tree only when asked.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        for attempt in 0..<3 {
            if let win = AXTree.element(app, kAXFocusedWindowAttribute) ?? AXTree.element(app, kAXMainWindowAttribute),
               let area = find(in: win, role: "AXWebArea") { return area }
            if attempt < 2 { Thread.sleep(forTimeInterval: 0.4) }   // a freshly enabled tree takes a moment
        }
        return nil
    }

    static func find(in root: AXUIElement, role: String, maxVisited: Int = 3000) -> AXUIElement? {
        var queue = [root], head = 0
        while head < queue.count, head < maxVisited {
            let el = queue[head]; head += 1
            if AXTree.string(el, kAXRoleAttribute) == role { return el }
            queue.append(contentsOf: children(el))
        }
        return nil
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return (v as? [AXUIElement]) ?? []
    }

    /// Depth-first walk in reading order.
    static func walk(_ root: AXUIElement, maxVisited: Int = 12_000, _ visit: (AXUIElement, String) -> Bool) {
        var stack = [root], visited = 0
        while let el = stack.popLast(), visited < maxVisited {
            visited += 1
            let role = AXTree.string(el, kAXRoleAttribute) ?? ""
            if !visit(el, role) { continue }   // false = don't descend
            stack.append(contentsOf: children(el).reversed())
        }
    }

    static func label(_ el: AXUIElement) -> String {
        if let t = AXTree.element(el, kAXTitleUIElementAttribute), let s = AXTree.string(t, kAXValueAttribute) ?? AXTree.string(t, kAXTitleAttribute),
           !s.isEmpty { return s }
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute] {
            if let s = AXTree.string(el, attr), !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        }
        return ""
    }

    /// Probe: never fall back to typing (which would bring the browser forward).
    nonisolated(unsafe) static var noTyping = false

    static let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXCheckBox", "AXRadioButton", "AXPopUpButton"]

    /// The page as text: headings, paragraphs, links, buttons and fields, capped at 30 KB.
    static func text(of page: AXUIElement) -> String {
        var lines: [String] = []
        var size = 0
        var lastText = ""
        walk(page) { el, role in
            guard size < 30_000 else { return false }
            var line: String?
            var descend = true
            switch role {
            case "AXHeading":
                let t = label(el)
                if !t.isEmpty { line = "## " + t }
            case "AXStaticText":
                if let v = AXTree.string(el, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty, v != lastText {
                    line = v; lastText = v
                }
            case "AXLink":
                let t = label(el)
                if !t.isEmpty { line = "[link] " + t; lastText = t }
            case "AXButton":
                let t = label(el)
                if !t.isEmpty { line = "[button] " + t }
                descend = false
            case _ where fieldRoles.contains(role):
                let secure = AXTree.string(el, kAXSubroleAttribute) == "AXSecureTextField"
                let value = AXTree.string(el, kAXValueAttribute) ?? ""
                line = secure ? "[password field: \(label(el))]" : "[field: \(label(el))]" + (value.isEmpty ? "" : " = \(value.prefix(80))")
                descend = false
            default: break
            }
            if let line {
                lines.append(line)
                size += line.count + 1
            }
            return descend
        }
        return lines.joined(separator: "\n")
    }

    static func fields(in page: AXUIElement) -> [Item] {
        var out: [Item] = []
        walk(page) { el, role in
            guard fieldRoles.contains(role) else { return true }
            out.append(Item(element: el, role: role, label: label(el), secure: AXTree.string(el, kAXSubroleAttribute) == "AXSecureTextField"))
            return false
        }
        return out.filter { !$0.label.isEmpty }
    }

    static func clickables(in page: AXUIElement) -> [Item] {
        var out: [Item] = []
        walk(page) { el, role in
            guard role == "AXLink" || role == "AXButton" else { return true }
            var l = label(el)
            if l.isEmpty {   // a link whose text is in a child
                walk(el, maxVisited: 30) { c, r in
                    if l.isEmpty, r == "AXStaticText", let v = AXTree.string(c, kAXValueAttribute), !v.isEmpty { l = v }
                    return l.isEmpty
                }
            }
            if !l.isEmpty { out.append(Item(element: el, role: role, label: l)) }
            return false
        }
        return out
    }

    /// Fills one field. Text: Accessibility first, typing as a fallback. Checkbox: clicks it if it's not as wanted.
    static func set(_ f: Item, value: String, app: NSRunningApplication) async -> Bool {
        let el = f.element
        if f.role == "AXCheckBox" || f.role == "AXRadioButton" {
            let want = ["true", "yes", "on", "1", "checked"].contains(value.lowercased())
            let now = (AXTree.string(el, kAXValueAttribute) ?? "0") == "1"
            if want == now { return true }
            return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
        }
        if f.role == "AXPopUpButton" { return false }
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, value as CFString) == .success,
           AXTree.string(el, kAXValueAttribute) == value { return true }
        // Web forms often ignore an Accessibility write: focus it and type instead.
        if noTyping { return false }
        await MainActor.run { _ = app.activate() }
        try? await Task.sleep(nanoseconds: 250_000_000)
        // Only type once the browser really is in front: "select all" and typing would hit another app otherwise.
        guard await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier }) else { return false }
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        await ComputerUse.synthKey(0, .maskCommand)   // ⌘A: replace what's there
        await ComputerUse.synthType(value)
        return (AXTree.string(el, kAXValueAttribute) ?? "").contains(value)
    }
}
