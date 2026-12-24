import AppKit
import SwiftUI

/// README screenshots with made-up sample data (never anyone's real chats, notes, music, weather or calendar).
/// Only runs inside a throwaway home folder, so the sample data can't mix with real data:
///   CFFIXED_USER_HOME=/tmp/sidekick-demo Sidekick -readmeShots <folder>
enum DemoMode {
    /// Weather, music and calendar show sample values instead of reading the Mac.
    static var active = false
}

@MainActor
enum ReadmeShots {
    static func run(env: AppEnvironment, folder: String) async {
        let realHome = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? ""
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, NSHomeDirectory() != realHome else {
            print("README refusing: run with CFFIXED_USER_HOME pointing at an empty folder"); fflush(stdout); exit(1)
        }
        DemoMode.active = true
        WindowManager.offscreen = true
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        env.state.hasAPIKey = true
        env.state.onDevice = .ready
        await seed(env)

        let notch = NotchController { c in AnyView(ChatView(ctx: env.chatContext(c))) }
        notch.ui.island = env.island
        notch.ui.hubServices = env.hub
        notch.settings = env.settings
        notch.openSettings = { _ in }

        notch.select(.home)
        notch.open(.peek)
        await settle(1.5)
        save(notch.panel.contentView, "notch-home", dir)

        notch.select(.notes)
        await settle(1.0)
        save(notch.panel.contentView, "notch-notes", dir)

        notch.select(.chat)
        notch.open(.compact)
        await settle(1.0)
        if let c = env.chat.visibleConversations.first(where: { $0.title.hasPrefix("explain") }) { env.chat.selectedId = c.id }
        await settle(1.5)
        save(notch.panel.contentView, "chat", dir)
        notch.close()

        let summarize = AICommand.defaults.first { $0.id == "summarize" }!
        env.commands.showDemo(summarize, input: "", output: """
        - **Sidekick lives in your Mac's notch** and answers out loud when you hold a key and ask.
        - **It sees your screen** to explain, point at buttons and take notes from calls.
        - **It can act for you:** open apps, fill forms, rewrite text and run small tasks.
        """)
        await settle(0.8)
        save(env.commandCard.view, "ai-command", dir)
        env.commands.close()

        OnboardingView.snapshotStep = 0
        env.showOnboarding()
        await settle(1.5)
        save(NSApp.windows.first { $0.title == "welcome to sidekick" }?.contentView?.superview, "welcome", dir)
        env.windows.close(id: "onboarding")

        env.showSettings(tab: "shortcuts")
        await settle(1.0)
        save(NSApp.windows.first { $0.title == "sidekick settings" }?.contentView?.superview, "settings-shortcuts", dir)

        // The guide's own drawing of an app in the notch: the real thing would show one of your windows.
        let keys = GuideKeys(SettingsData()), apps = GuideDemo.appsInNotch.frame(5.4, keys)
        await UISnapshot.render(GuideScene(frame: apps, prev: apps, style: SettingsData().cursor),
                                size: CGSize(width: 540, height: 320), "notch-apps", dir)

        print("README done → \(dir.path)"); fflush(stdout)
        exit(0)
    }

    static let swiftAnswer = """
        It means you're passing an **optional** string where a plain `String` is required. The value might be `nil`, and the function can't accept that.

        Unwrap it first. Either give it a fallback:

        ```swift
        greet(name ?? "friend")
        ```

        or only call it when there's a value:

        ```swift
        if let name {
            greet(name)
        }
        ```

        Avoid `name!` unless you're sure it can never be `nil`: it crashes if it is.
        """

    static func seed(_ env: AppEnvironment, answerSwiftQuestion: Bool = true) async {
        env.hub.weather.showDemo(.init(temp: 22, high: 25, low: 16, code: 1, city: "lisbon", updated: Date()))
        env.island.nowPlaying.showDemo(.init(title: "Golden Hour", artist: "Sample Artist", album: "Demo Album", duration: 214,
                                             elapsed: 83, updated: Date(), rate: 0, playing: false, bundleID: "com.apple.Music",
                                             artwork: artwork(), tint: NSColor(red: 0.95, green: 0.55, blue: 0.35, alpha: 1)))

        let notes: [(String, String)] = [
            ("design review — action items", "- send the new onboarding mockups to the team\n- check contrast on the dark theme\n- pick a date for the beta"),
            ("weekend trip ideas", "lisbon: tram 28, belém, a sunset at miradouro da graça"),
            ("groceries", "oat milk, coffee beans, lemons, pasta"),
        ]
        for (title, body) in notes.reversed() {
            var n = env.hub.notes.create()
            n.title = title
            n.body = body
            env.hub.notes.update(n)
        }

        let chats: [(String, [(String, String)])] = [
            ("plan a weekend in lisbon", [("user", "plan a relaxed weekend in lisbon"), ("assistant", "here's an easy two-day plan…")]),
            ("draft a reply to the team", [("user", "draft a friendly reply saying i'll review it tomorrow"), ("assistant", "Thanks for sending this over! I'll take a proper look tomorrow morning.")]),
            ("explain this swift error", [
                ("user", "what does this error mean? cannot convert value of type 'String?' to expected argument type 'String'"),
                ("assistant", swiftAnswer),
            ]),
        ]
        for (title, var messages) in chats {
            if !answerSwiftQuestion, title.hasPrefix("explain") { messages = Array(messages.prefix(1)) }
            guard let c = try? await env.db.createConversation(title: title), let cid = c.id else { continue }
            for (role, text) in messages {
                _ = try? await env.db.addMessage(MessageRecord(conversationId: cid, role: role, text: text,
                                                               model: role == "assistant" ? "llama-3.3-70b" : nil))
            }
        }
    }

    /// A soft gradient square for the sample album cover.
    private static func artwork() -> NSImage {
        NSImage(size: NSSize(width: 300, height: 300), flipped: false) { r in
            NSGradient(colors: [NSColor(red: 1, green: 0.62, blue: 0.35, alpha: 1), NSColor(red: 0.85, green: 0.27, blue: 0.5, alpha: 1),
                                NSColor(red: 0.36, green: 0.27, blue: 0.85, alpha: 1)])?.draw(in: r, angle: -45)
            return true
        }
    }

    static func settle(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    static func save(_ view: NSView?, _ name: String, _ dir: URL) {
        guard let view, view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("README \(name): no view"); return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
        print("README \(name) \(Int(view.bounds.width))x\(Int(view.bounds.height))"); fflush(stdout)
    }
}
