import Foundation

/// One feature in the guide: what it does, the steps (with the moment each starts in the demo), tips, and the script
/// that draws the demo.
struct GuideDemo: Identifiable {
    let id: String
    let title: String
    let icon: String
    let blurb: String
    let duration: Double
    let steps: (GuideKeys) -> [(at: Double, text: String)]
    let tips: (GuideKeys) -> [String]
    let frame: (Double, GuideKeys) -> GuideFrame
}

private typealias T = GuideTime

private func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

/// Where the buddy sits next to the pointer.
private func beside(_ m: CGPoint) -> CGPoint { pt(m.x + 0.035, m.y + 0.06) }

/// What the user says: typed on between `a` and `b`, shown until `until`.
private func say(_ s: String, _ t: Double, _ a: Double, _ b: Double, until: Double) -> String? {
    t >= a && t < until ? T.typed(s, T.lin(t, a, b)) : nil
}

/// A click `c` seconds ago, for the ripple.
private func clicked(_ t: Double, at c: Double...) -> Double? {
    c.map { t - $0 }.filter { $0 >= 0 && $0 < 0.45 }.first
}

/// Buddy flying from beside the pointer to `target` (from `a` to `b`), staying until `back`, then returning.
private func flyBuddy(_ t: Double, mouse: CGPoint, to target: CGPoint, _ a: Double, _ b: Double, back: Double) -> CGPoint? {
    if t < a { return nil }
    if t < back { return T.fly(beside(mouse), target, T.p(t, a, b)) }
    let k = T.p(t, back, back + 0.6)
    return k >= 1 ? nil : T.fly(target, beside(mouse), k)
}

extension GuideDemo {
    static func all() -> [GuideDemo] {
        [ask, point, circleToAsk, whereIs, teach, dictation, voiceEdits, circleDictation, aiCommands, notchChat, appsInNotch, tasks,
         alwaysOn, meetingNotes, cursorDesigns]
    }

    // MARK: Talking

    static let ask = GuideDemo(
        id: "ask", title: "ask anything", icon: "mic.fill",
        blurb: "Hold the talk keys, say your question, let go. Sidekick looks at your screen and answers out loud.",
        duration: 9.5,
        steps: { k in [(0, "hold \(k.talk) and keep holding"), (1.0, "while holding, ask your question out loud"),
                       (3.4, "let go. sidekick looks at your screen and thinks"), (4.2, "it answers out loud, and in the notch")] },
        tips: { _ in ["a quick tap does nothing: keep holding until the notch starts listening.",
                      "talk to it and it talks back. type in the notch chat and it replies in text.",
                      "press esc to stop it talking."] },
        frame: { t, k in
            var f = GuideFrame(window: .page)
            f.keys = GuideKeys.caps(k.talk)
            f.held = t > 0.6 && t < 3.4
            f.said = say("what's on this page?", t, 1.0, 2.4, until: 4.4)
            f.notch = t < 0.6 ? .idle : t < 3.4 ? .listening : t < 4.2 ? .thinking
                : t < 8.6 ? .speaking(T.typed("it's a pricing page. pro is $12 a month.", T.lin(t, 4.2, 5.8))) : .idle
            return f
        })

    static let point = GuideDemo(
        id: "point", title: "show me where", icon: "hand.point.up.left.fill",
        blurb: "Ask how to do something and the buddy flies to the exact button and points at it.",
        duration: 10,
        steps: { k in [(0, "hold \(k.talk) and ask “how do i …?”"), (3.0, "let go"),
                       (3.8, "the buddy flies to the right spot and points"),
                       (6.2, "click it yourself. the buddy comes back to your pointer")] },
        tips: { _ in ["it snaps to the real button, so it works in any app.",
                      "it can also circle, highlight and draw arrows when that's clearer."] },
        frame: { t, k in
            var f = GuideFrame(window: .page)
            f.keys = GuideKeys.caps(k.talk)
            f.held = t > 0.5 && t < 3.0
            f.said = say("how do i check out?", t, 0.9, 2.3, until: 3.8)
            let target = pt(GuideSpot.checkout.minX - 0.02, GuideSpot.checkout.maxY + 0.03)
            f.mouse = T.track(t, [(6.2, GuideSpot.rest), (7.2, pt(GuideSpot.checkout.midX, GuideSpot.checkout.midY))])
            f.click = clicked(t, at: 7.5)
            f.buddy = flyBuddy(t, mouse: f.mouse, to: target, 3.8, 4.6, back: 8.2)
            if t > 4.6 && t < 8.2 { f.label = ("click checkout", pt(GuideSpot.checkout.midX, GuideSpot.checkout.minY - 0.06)) }
            f.notch = t < 0.5 ? .idle : t < 3.0 ? .listening : t < 3.8 ? .thinking
                : t < 8.2 ? .speaking(T.typed("click the pink checkout button", T.lin(t, 3.8, 5.2))) : .idle
            return f
        })

    static let circleToAsk = GuideDemo(
        id: "circle", title: "circle to ask", icon: "lasso",
        blurb: "Circle anything with the mouse while holding the talk keys, then ask about it.",
        duration: 11,
        steps: { k in [(0, "hold \(k.talk)"), (1.0, "keep holding and move the mouse around the thing. no click needed"),
                       (3.2, "ask about it: “what does this mean?”"), (5.6, "let go. sidekick answers about what you circled")] },
        tips: { _ in ["you can also click and drag to draw.",
                      "the mark fades when you let go, but sidekick still knows what you circled."] },
        frame: { t, k in
            var f = GuideFrame(window: .page)
            f.keys = GuideKeys.caps(k.talk)
            f.held = t > 0.5 && t < 5.6
            let r = GuideSpot.chart
            if t < 1.2 { f.mouse = T.track(t, [(0.2, GuideSpot.rest), (1.2, T.around(r, 0))]) }
            else if t < 6.6 { f.mouse = T.around(r, T.lin(t, 1.2, 3.0)) }
            else { f.mouse = T.track(t, [(6.6, T.around(r, 1)), (7.6, GuideSpot.rest)]) }
            if t > 1.2 && t < 7.2 { f.ink = (r, T.lin(t, 1.2, 3.0)) }
            f.said = say("what does this mean?", t, 3.2, 4.6, until: 6.6)
            f.notch = t < 0.5 ? .idle : t < 5.6 ? .listening : t < 6.4 ? .thinking
                : t < 10.4 ? .speaking(T.typed("that's revenue for each month of q3. it's going up.", T.lin(t, 6.4, 8.2))) : .idle
            return f
        })

    static let whereIs = GuideDemo(
        id: "where", title: "where is … written?", icon: "text.magnifyingglass",
        blurb: "Ask where some text is. Sidekick finds it on your screen right away and circles it.",
        duration: 11,
        steps: { k in [(0, "hold \(k.talk) and ask “where is … written?”"), (3.6, "let go. it reads the screen and finds it right away"),
                       (4.6, "the buddy circles it"), (7.6, "move your mouse and the circle goes away")] },
        tips: { _ in ["works for any text on screen: buttons, menu items, file names, links.",
                      "if it's on screen more than once, every match gets circled."] },
        frame: { t, k in
            var f = GuideFrame(window: .page)
            f.keys = GuideKeys.caps(k.talk)
            f.held = t > 0.5 && t < 3.6
            f.said = say("where is garden party plans written?", t, 0.9, 3.0, until: 4.4)
            let r = GuideSpot.sidebarRow(1)
            f.mouse = T.track(t, [(7.6, GuideSpot.rest), (8.4, pt(0.5, 0.5))])
            if t >= 3.9 && t < 4.6 { f.buddy = T.fly(beside(GuideSpot.rest), T.around(r, 0), T.p(t, 3.9, 4.6)) }
            else if t >= 4.6 && t < 8.4 { f.buddy = T.around(r, T.lin(t, 4.6, 5.6)) }
            else if t >= 8.4 { f.buddy = T.fly(T.around(r, 1), beside(f.mouse), T.p(t, 8.4, 9.0)) }
            if t > 4.6 { f.circle = (r, T.lin(t, 4.6, 5.6), 1 - T.p(t, 8.4, 8.9)) }
            f.notch = t < 0.5 ? .idle : t < 3.6 ? .listening : t < 3.9 ? .thinking : t < 6.6 ? .speaking("here it is") : .idle
            return f
        })

    static let teach = GuideDemo(
        id: "teach", title: "teach me", icon: "graduationcap.fill",
        blurb: "Say “teach me to …” and Sidekick walks you through it one step at a time, waiting for each click.",
        duration: 13,
        steps: { k in [(0, "hold \(k.talk) and say “teach me to …”"), (3.6, "it points at the first step and waits"),
                       (6.0, "click the right spot and it moves to the next step"), (9.8, "done")] },
        tips: { _ in ["press esc to stop a lesson.", "“how do i …?” just points; “teach me …” walks through every step."] },
        frame: { t, k in
            var f = GuideFrame(window: .doc)
            f.field = "Launch is on Friday. The payment screen needs a few more fixes."
            f.keys = GuideKeys.caps(k.talk)
            f.held = t > 0.5 && t < 3.0
            f.said = say("teach me to export as pdf", t, 0.9, 2.5, until: 3.6)
            let file = GuideSpot.file
            let export = GuideSpot.exportItem
            f.mouse = T.track(t, [(5.0, GuideSpot.rest), (5.9, file), (8.2, file), (9.0, export), (10.2, export), (11.0, GuideSpot.rest)])
            f.click = clicked(t, at: 6.0, 9.2)
            f.menuOpen = t >= 6.0 && t < 9.6
            if t >= 3.6 && t < 6.6 { f.buddy = T.fly(beside(GuideSpot.rest), pt(file.x + 0.03, file.y + 0.05), T.p(t, 3.6, 4.3)) }
            else if t >= 6.6 && t < 9.8 { f.buddy = T.fly(pt(file.x + 0.03, file.y + 0.05), pt(export.x + 0.12, export.y + 0.02), T.p(t, 6.6, 7.2)) }
            if t > 4.3 && t < 6.0 { f.label = ("step 1: click File", pt(file.x + 0.14, file.y + 0.12)) }
            if t > 7.2 && t < 9.2 { f.label = ("step 2: export as PDF", pt(export.x + 0.3, export.y)) }
            if t > 6.0 && t < 6.6 { f.success = pt(file.x, file.y + 0.06) }
            if t > 9.2 && t < 9.9 { f.success = pt(export.x + 0.1, export.y) }
            f.notch = t < 0.5 ? .idle : t < 3.0 ? .listening : t < 3.6 ? .thinking
                : t < 6.4 ? .speaking("first, click file") : t < 9.6 ? .speaking("now choose export as pdf")
                : t < 12.4 ? .speaking("done! that's how you export a pdf") : .idle
            return f
        })

    // MARK: Writing

    static let dictation = GuideDemo(
        id: "dictation", title: "dictation", icon: "keyboard.fill",
        blurb: "Hold the dictation keys and talk: your words are typed into whatever app you're in, cleaned up.",
        duration: 12.5,
        steps: { k in [(0, "click where you want to type"), (1.6, "hold \(k.dictate) and speak"),
                       (4.6, "let go. your words are typed, with punctuation"),
                       (7.0, "or double-tap \(k.dictate) for hands-free: talk without holding, it stops after 3 s of quiet")] },
        tips: { _ in ["it drops “um” and “uh”, and learns words you correct.",
                      "it matches the app: casual in chats, proper in email, literal in code and terminals."] },
        frame: { t, k in
            var f = GuideFrame(window: .doc)
            f.keys = GuideKeys.caps(k.dictate)
            f.mouse = T.track(t, [(0.3, GuideSpot.rest), (1.0, pt(0.3, 0.4)), (1.4, pt(0.3, 0.4)), (2.2, GuideSpot.rest)])
            f.click = clicked(t, at: 1.1)
            f.caret = t > 1.1
            f.held = (t > 1.6 && t < 4.6) || (t > 7.0 && t < 7.15) || (t > 7.3 && t < 7.45)
            if t > 6.8 && t < 8.4 { f.keyNote = "double-tap" }
            f.said = say("hey team the launch moves to friday", t, 2.0, 4.0, until: 5.0)
                ?? say("and the demo is at five", t, 7.8, 9.0, until: 9.6)
            let first = "Hey team, the launch moves to Friday."
            f.field = T.typed(first, T.lin(t, 5.0, 6.0)) + (t > 10.2 ? T.typed(" And the demo is at 5.", T.lin(t, 10.2, 10.8)) : "")
            f.notch = (t > 1.6 && t < 4.6) || (t > 7.45 && t < 10.0) ? .listening : .idle
            return f
        })

    static let voiceEdits = GuideDemo(
        id: "edits", title: "voice edits", icon: "wand.and.stars",
        blurb: "Change what you just dictated by saying how: shorter, more formal, translated, or gone.",
        duration: 10,
        steps: { k in [(0, "hold \(k.dictate) and say “make that shorter”"), (2.6, "it rewrites what you just dictated (or your selection)"),
                       (5.0, "say “scratch that” to remove it"), (7.2, "gone")] },
        tips: { _ in ["try “make it more formal” or “translate this to hindi”.",
                      "select any text first and the edit applies to that instead."] },
        frame: { t, k in
            var f = GuideFrame(window: .doc)
            f.keys = GuideKeys.caps(k.dictate)
            f.caret = true
            f.held = (t > 0.5 && t < 2.6) || (t > 5.0 && t < 6.8)
            f.said = say("make that shorter", t, 0.9, 2.0, until: 3.0) ?? say("scratch that", t, 5.3, 6.1, until: 7.0)
            let long = "Hey team, the launch moves to Friday because the payment screen still needs a few more fixes before we can ship it."
            let short = "Launch moves to Friday: the payment screen needs fixes."
            f.field = t < 3.8 ? long : t < 7.2 ? short : ""
            f.selected = (t > 2.8 && t < 3.8) || (t > 6.9 && t < 7.2) ? 1 : 0
            f.notch = f.held ? .listening : t > 2.6 && t < 3.8 ? .thinking : .idle
            return f
        })

    static let circleDictation = GuideDemo(
        id: "circle-write", title: "circle and write", icon: "pencil.and.scribble",
        blurb: "While dictating, circle what your text is about. Sidekick writes it for you and types it in.",
        duration: 12,
        steps: { k in [(0, "click where the text should go"), (1.6, "hold \(k.dictate) and circle what it's about"),
                       (4.4, "say what to write: “reply saying yes, tuesday works”"),
                       (6.8, "let go. sidekick writes it and types it in")] },
        tips: { _ in ["try “summarize this”, “answer this question” or “translate this to hindi”.",
                      "without a circle, dictation types your own words as usual."] },
        frame: { t, k in
            var f = GuideFrame(window: .email)
            f.keys = GuideKeys.caps(k.dictate)
            let r = GuideSpot.emailBody
            let reply = pt(0.4, 0.66)
            if t < 1.8 { f.mouse = T.track(t, [(0.3, GuideSpot.rest), (1.0, reply)]) }
            else if t < 2.6 { f.mouse = T.track(t, [(1.8, reply), (2.6, T.around(r, 0))]) }
            else if t < 7.2 { f.mouse = T.around(r, T.lin(t, 2.6, 4.2)) }
            else { f.mouse = T.track(t, [(7.2, T.around(r, 1)), (8.0, GuideSpot.rest)]) }
            f.click = clicked(t, at: 1.1)
            f.caret = t > 1.1
            f.held = t > 1.6 && t < 6.8
            if t > 2.6 && t < 8.3 { f.ink = (r, T.lin(t, 2.6, 4.2)) }
            f.said = say("reply saying yes, tuesday works", t, 4.4, 6.2, until: 7.4)
            f.field = T.typed("Hi Alex, yes! Tuesday at 3pm works for me. See you then.", T.lin(t, 7.8, 9.4))
            f.notch = f.held ? .listening : t > 6.8 && t < 7.8 ? .thinking : .idle
            return f
        })

    static let aiCommands = GuideDemo(
        id: "commands", title: "ai commands", icon: "command",
        blurb: "Select text in any app and press a key to fix, shorten, translate, summarize or explain it.",
        duration: 11,
        steps: { k in
            let fix = k.commands.first { $0.name.lowercased().contains("grammar") } ?? k.commands.first
            let sum = k.commands.first { $0.name.lowercased().contains("summar") }
            return [(0, "select text in any app"),
                    (2.6, "press \(fix?.keys ?? "a command key")\(fix.map { " (\($0.name.lowercased()))" } ?? "")"),
                    (3.8, "it's fixed right there. ⌘Z undoes it"),
                    (6.0, sum.map { "\($0.keys) shows a summary under the notch instead" } ?? "other commands show their answer under the notch")]
        },
        tips: { k in
            k.commands.map { "\($0.keys): \($0.name.lowercased())" }
                + ["with nothing selected, they use your clipboard.", "change keys or add your own in settings → voice & shortcuts → shortcuts."]
        },
        frame: { t, k in
            var f = GuideFrame(window: .doc)
            let fix = k.commands.first { $0.name.lowercased().contains("grammar") } ?? k.commands.first
            let sum = k.commands.first { $0.name.lowercased().contains("summar") }
            let start = pt(GuideSpot.textArea.minX + 0.02, GuideSpot.textArea.minY + 0.04)
            f.mouse = T.track(t, [(0.3, GuideSpot.rest), (0.8, start), (2.0, pt(start.x + 0.55, start.y)), (2.4, pt(start.x + 0.55, start.y)), (3.0, GuideSpot.rest)])
            let before = "i has went to the store yesterday and buyed milk"
            let after = "I went to the store yesterday and bought milk."
            f.field = t < 3.8 ? before : after
            f.selected = t < 0.8 ? 0 : t < 2.0 ? T.lin(t, 0.8, 2.0) : t < 4.6 ? 1 : 0
            if t < 5.6 {
                f.keys = GuideKeys.caps(fix?.keys ?? "⌃⇧⌘G")
                f.held = t > 2.6 && t < 3.1
                if t > 2.4 { f.keyNote = fix?.name.lowercased() }
            } else {
                f.keys = GuideKeys.caps(sum?.keys ?? "⌃⇧⌘U")
                f.held = t > 6.0 && t < 6.5
                f.keyNote = sum?.name.lowercased() ?? "summarize"
            }
            f.notch = t > 3.1 && t < 3.8 ? .thinking : t > 6.6 && t < 10.4
                ? .card(title: "summary", text: T.typed("You went to the store yesterday and bought milk.", T.lin(t, 6.8, 8.0))) : .idle
            return f
        })

    // MARK: The notch

    static let notchChat = GuideDemo(
        id: "chat", title: "notch chat", icon: "bubble.left.and.bubble.right.fill",
        blurb: "Hover the notch to open a chat. Type a question; it can look at your screen when you ask about it.",
        duration: 10,
        steps: { k in [(0, "move the pointer up to the notch"), (2.0, "the chat opens. type your question"),
                       (4.6, "the answer streams in"), (8.4, "move away to close it. \(k.home) opens it from the keyboard")] },
        tips: { _ in ["attach files, search old chats, pin them, or pop the chat out into its own window.",
                      "the notch also has music, weather, timers, notes, a file tray and clipboard history."] },
        frame: { t, _ in
            var f = GuideFrame(window: .page)
            let top = pt(0.5, 0.035)
            f.mouse = T.track(t, [(0.4, GuideSpot.rest), (1.4, top), (8.4, top), (9.2, GuideSpot.rest)])
            let q = T.typed("what does the pro plan include?", T.lin(t, 2.4, 4.0))
            let a = T.typed("pro is $12 a month: unlimited projects and priority support.", T.lin(t, 4.6, 6.4))
            f.notch = t < 1.4 ? .idle : t < 2.0 ? .hover : t < 8.8 ? .chat(question: q.isEmpty ? "…" : q, answer: a) : .idle
            return f
        })

    static let appsInNotch = GuideDemo(
        id: "apps", title: "apps in the notch", icon: "macwindow",
        blurb: "Drop any app's real window down from the notch, use it, and it goes back to exactly where it was.",
        duration: 10.5,
        steps: { k in [(0, "turn it on in settings → apps in the notch"), (1.0, "press \(k.app) and pick an app from the list"),
                       (2.9, "it's the real window, so type and click as usual"),
                       (7.4, "press \(k.app) again, or click somewhere else. the window goes back to its place")] },
        tips: { k in ["the window's own red button closes it for real, like always. to put it back, press \(k.app) again.",
                      "want \(k.app) to bring back the same app each time? choose “the app i used last” in settings.",
                      "pick favorites in settings: \(k.favorite) opens the first one.",
                      "or say “open notes in the notch”, and “close the notch app” when you're done.",
                      "if sidekick or your mac stops halfway, the window goes back the next time sidekick starts."] },
        frame: { t, k in
            var f = GuideFrame(window: .page)
            f.keys = GuideKeys.caps(k.app)
            f.held = (t > 0.9 && t < 1.3) || (t > 7.3 && t < 7.7)
            let row = pt(0.30, 0.11), inside = pt(0.56, 0.42)
            f.mouse = T.track(t, [(1.3, GuideSpot.rest), (2.1, row), (2.7, row), (3.1, inside), (7.8, inside), (8.8, GuideSpot.rest)])
            f.click = clicked(t, at: 2.3)
            f.notch = t > 1.1 && t < 2.4 ? .card(title: "open in the notch", text: "Notes\nSafari\nCalendar")
                : t > 1.1 && t < 7.5
                ? .app(title: "Notes", lines: ["Shopping", "• milk", "• bread"],
                       typing: "• " + T.typed("coffee, the good one", T.lin(t, 3.2, 5.4))) : .idle
            return f
        })

    static let tasks = GuideDemo(
        id: "tasks", title: "do it for me", icon: "bolt.fill",
        blurb: "Ask Sidekick to do something on your Mac. It runs the task in the background and tells you when it's done.",
        duration: 10,
        steps: { k in [(0, "hold \(k.talk) and ask it to do something"), (3.0, "it says what it'll do and starts"),
                       (4.2, "the task runs in the background"), (6.0, "done. press esc to stop a task any time")] },
        tips: { _ in ["it can open apps, files and sites, play music, make files, add calendar events and click through apps.",
                      "it always asks before deleting, sending or buying anything, and never types passwords."] },
        frame: { t, k in
            var f = GuideFrame(window: t < 6.0 ? .page : .browser)
            f.keys = GuideKeys.caps(k.talk)
            f.held = t > 0.5 && t < 3.0
            f.said = say("open github on chrome", t, 0.9, 2.3, until: 3.4)
            f.notch = t < 0.5 ? .idle : t < 3.0 ? .listening : t < 4.2 ? .speaking("opening github in chrome")
                : t < 6.0 ? .working("opening github…") : t < 8.6 ? .done("done") : .idle
            return f
        })

    static let alwaysOn = GuideDemo(
        id: "always-on", title: "always listening", icon: "ear.fill",
        blurb: "Turn on hands-free listening and just talk to Sidekick, no keys needed.",
        duration: 11,
        steps: { k in [(0, "triple-tap \(k.alwaysOn)"), (1.4, "sidekick keeps listening"),
                       (2.4, "just talk, no keys"), (8.6, "triple-tap \(k.alwaysOn) again to stop")] },
        tips: { _ in ["headphones work best, so it doesn't hear itself.", "the notch shows when it's listening."] },
        frame: { t, k in
            var f = GuideFrame(window: .page)
            f.keys = GuideKeys.caps(k.alwaysOn)
            f.held = [0.5, 0.8, 1.1, 8.6, 8.9, 9.2].contains { t > $0 && t < $0 + 0.12 }
            if (t > 0.3 && t < 1.8) || (t > 8.4 && t < 9.8) { f.keyNote = "triple-tap" }
            f.said = say("what's the pro plan price?", t, 2.4, 4.0, until: 4.6)
            f.notch = t < 1.4 ? .idle : t < 4.4 ? .listening : t < 5.0 ? .thinking
                : t < 7.0 ? .speaking("pro is $12 a month") : t < 9.4 ? .listening : .idle
            return f
        })

    static let meetingNotes = GuideDemo(
        id: "notes", title: "meeting notes", icon: "note.text",
        blurb: "On a call, Sidekick can transcribe and write up the meeting: summary, decisions and action items.",
        duration: 11,
        steps: { _ in [(0, "on a call, hover the notch"), (2.4, "press “take notes” (or say “take notes on this call”)"),
                       (2.8, "it transcribes as people talk"), (7.0, "press stop. the notes are written into the notes tab")] },
        tips: { _ in ["it only starts when you ask, and keeps no audio.", "let the others know you're taking notes."] },
        frame: { t, _ in
            var f = GuideFrame(window: .doc)
            f.field = "Weekly sync: launch, payments, demo."
            let top = pt(0.5, 0.035)
            f.mouse = T.track(t, [(0.4, GuideSpot.rest), (1.2, top), (3.0, top), (3.8, GuideSpot.rest), (6.2, GuideSpot.rest), (6.9, top), (7.6, top), (8.4, GuideSpot.rest)])
            f.click = clicked(t, at: 2.4, 7.0)
            let secs = Int(max(0, t - 2.6) * 7)
            f.notch = t < 1.2 ? .idle : t < 2.4 ? .card(title: "on a call", text: "▸ take notes")
                : t < 7.0 ? .recording(String(format: "taking notes · %d:%02d", secs / 60, secs % 60))
                : t < 10.4 ? .card(title: "notes saved", text: "summary · decisions · action items · open questions") : .idle
            return f
        })

    static let cursorDesigns = GuideDemo(
        id: "cursor", title: "cursor designs", icon: "cursorarrow.rays",
        blurb: "Pick how the buddy looks: classic, neon, cute or playful, or make your own.",
        duration: 9,
        steps: { _ in [(0, "open settings → cursor"), (1.5, "pick a design: it changes right away"),
                       (4.5, "or make your own: shape, colours, theme and trail"), (7.5, "save it to use again")] },
        tips: { _ in ["circles sidekick draws use your cursor's colour.", "the preview there follows your mouse."] },
        frame: { t, _ in
            var f = GuideFrame(window: .page)
            let a = t / 9 * 2 * .pi
            f.mouse = pt(0.5 + 0.22 * sin(a), 0.5 + 0.12 * sin(2 * a))
            let presets = CursorStyle.presets
            let design = presets[Int(t / 1.5) % presets.count]
            f.design = design
            f.label = (design.name, pt(f.mouse.x + 0.03, f.mouse.y - 0.07))
            return f
        })
}
