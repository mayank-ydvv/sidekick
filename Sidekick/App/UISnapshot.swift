import AppKit
import NotchApps
import SwiftUI

/// `Sidekick -snapshotUI <folder>`: saves a PNG of every main screen (notch hub tabs, chat, settings panes, setup)
/// so the look can be checked without screen recording. Draws each window's own views in-process, then quits.
/// Nothing is sent anywhere and no hotkeys are installed.
@MainActor
enum UISnapshot {
    static func run(env: AppEnvironment, folder: String) async {
        let dir = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        WindowManager.offscreen = true

        if LaunchFlags.string("snapshotOnly") == "apps" {
            // Apps in the notch switched on with sample favorites; your own settings are put back right after.
            let mine = env.settings.data.apps
            env.settings.data.apps.on = true
            env.settings.data.apps.favorites = ["com.apple.Notes", "com.apple.Music"]
            env.showSettings(tab: "apps")
            await settle(1.2)
            save(window("sidekick settings")?.contentView?.superview, "settings-apps", dir)
            // The whole page (it scrolls in the real window), and the studio.
            for (name, view, size) in [("settings-apps-full", AnyView(AppsTab(env: env)), CGSize(width: 580, height: 1700)),
                                       ("studio", env.apps.animations.studioForSnapshot(), CGSize(width: 1120, height: 760))] {
                let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.backgroundColor = NSColor(white: 0.13, alpha: 1)
                w.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
                w.orderFrontRegardless()
                await settle(6)  // the preview ends open after about 4.5 s
                save(w.contentView, name, dir)
                w.orderOut(nil)
            }
            for (rows, message) in [(3, "favorites first, then recently used."), (8, "favorites first, then recently used."), (1, "Music has no open window. choose another one."),
                                    (0, "no open windows. open an app first.")] {
                let list = NotchApps.listForSnapshot(rows: rows, message: message)
                let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: list.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.contentView = list
                w.orderFrontRegardless()
                await settle(0.4)
                save(list, "list-\(rows)", dir)
                w.orderOut(nil)
            }
            env.settings.data.apps = mine
            await settle(0.5)
            print("SNAPSHOT done → \(dir.path)"); fflush(stdout)
            exit(0)
        }

        let notch = NotchController { c in AnyView(ChatView(ctx: env.chatContext(c))) }
        notch.ui.island = env.island
        notch.ui.hubServices = env.hub
        notch.settings = env.settings
        notch.openSettings = { tab in env.showSettings(tab: tab) }

        for tab in HubTab.allCases where tab != .chat {
            notch.select(tab)
            notch.open(.peek)
            await settle(1.0)
            save(notch.panel.contentView, "hub-\(tab.rawValue)", dir)
        }
        notch.select(.chat)
        notch.open(.compact)
        await settle(1.5)
        save(notch.panel.contentView, "chat", dir)
        if let recent = env.chat.visibleConversations.first(where: { $0.kind != "voice" }) ?? env.chat.visibleConversations.first {
            env.chat.selectedId = recent.id
            await settle(1.0)
            save(notch.panel.contentView, "chat-conversation", dir)
        }
        notch.close()

        for tag in SettingsView.allPages {
            env.showSettings(tab: tag)
            await settle(0.8)
            save(window("sidekick settings")?.contentView?.superview, "settings-\(tag)", dir)
        }
        window("sidekick settings")?.close()

        // The whole cursor page (it scrolls in the real window).
        let tall = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 580, height: 2000), styleMask: [.borderless],
                            backing: .buffered, defer: false)
        tall.appearance = NSAppearance(named: .darkAqua)
        tall.backgroundColor = NSColor(white: 0.13, alpha: 1)
        tall.contentView = NSHostingView(rootView: CursorTab(env: env).frame(width: 580, height: 2000).background(Color(white: 0.13)).environment(\.colorScheme, .dark))
        tall.orderFrontRegardless()
        await settle(1.5)
        save(tall.contentView, "settings-cursor-full", dir)
        tall.close()

        for step in 0..<4 {
            OnboardingView.snapshotStep = step
            env.showOnboarding()
            await settle(1.2)
            save(window("welcome to sidekick")?.contentView?.superview, "setup-\(step)", dir)
            env.windows.close(id: "onboarding")
        }

        let sample = "Sidekick lives in your Mac's notch. Hold a key to ask about anything on screen, dictate into any app, take meeting notes from both sides of a call, and run small tasks like filing a reminder or filling a web form. It works with free API keys or Apple's on-device model, and keeps voice on your Mac."
        for c in AICommand.defaults where ["summarize", "shorter"].contains(c.id) {
            env.commands.run(c, on: sample)
            await env.commands.wait()
            await settle(0.6)
            print("COMMAND \(c.name): \(env.commands.output.replacingOccurrences(of: "\n", with: " ⏎ "))")
            save(env.commandCard.view, "command-\(c.id)", dir)
            env.commands.close()
        }

        print("SNAPSHOT done → \(dir.path)"); fflush(stdout)
        exit(0)
    }

    private static func window(_ title: String) -> NSWindow? { NSApp.windows.first { $0.title == title } }

    private static func settle(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func save(_ view: NSView?, _ name: String, _ dir: URL) {
        guard let view, view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("SNAPSHOT \(name): no view"); return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
        print("SNAPSHOT \(name) \(Int(view.bounds.width))x\(Int(view.bounds.height))"); fflush(stdout)
    }
}

extension UISnapshot {
    /// `Sidekick -guideShots <folder>`: each guide demo as a 2×2 sheet of stills (just after each step starts),
    /// plus the whole guide page. For checking the demos without recording the screen.
    static func runGuide(env: AppEnvironment, folder: String) async {
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let keys = GuideKeys(env.settings.data), style = env.settings.data.cursor
        for d in GuideDemo.all() {
            let times = d.steps(keys).map { min(d.duration - 0.05, $0.at + 1.3) }
            let sheet = LazyVGrid(columns: [GridItem(.fixed(540)), GridItem(.fixed(540))], spacing: 8) {
                ForEach(Array(times.enumerated()), id: \.offset) { _, t in
                    GuideScene(frame: d.frame(t, keys), prev: d.frame(max(0, t - 0.05), keys), style: style)
                }
            }
            .padding(8).background(Color(white: 0.13))
            await render(sheet, size: CGSize(width: 1104, height: 8 + 328 * CGFloat((times.count + 1) / 2)), "guide-\(d.id)", dir)
        }
        await render(GuideTab(env: env).frame(width: 580, height: 1500).background(Color(white: 0.13)),
                     size: CGSize(width: 580, height: 1500), "guide-page", dir)
        print("SNAPSHOT done → \(dir.path)"); fflush(stdout)
        exit(0)
    }

    private static func render<V: View>(_ view: V, size: CGSize, _ name: String, _ dir: URL) async {
        let w = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height), styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        print("SNAPSHOT \(name)"); fflush(stdout)
        w.close()
    }
}
