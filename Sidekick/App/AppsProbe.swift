import AppKit
import Carbon.HIToolbox
import NotchApps

/// `-appsProbe <bundle id>`: opens that app in the notch of the real, running Sidekick, checks where its window went,
/// closes it and checks that the window is back exactly where it was. Meant for a throwaway app with one window.
/// With `-appsProbeStep crash` it kills Sidekick halfway instead; the next start has to put the window back.
/// With `-appsProbeStep quit` it quits halfway. `keys` presses the real shortcuts with your own settings.
/// `smooth` measures how long Sidekick freezes while an app opens and closes, also with an app that answers slowly.
@MainActor
enum AppsProbe {
    static func run(env: AppEnvironment, bundleID: String) async {
        func say(_ s: String) { print("APPS " + s); fflush(stdout) }
        await sleep(2)
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            say("not running: \(bundleID)"); exit(1)
        }
        guard let home = frame(app) else { say("no window"); exit(1) }
        let step = LaunchFlags.string("appsProbeStep") ?? "cycle"
        say("before: \(home)")
        if step == "look" { say("waiting to go back: \(env.apps.windowsWaiting)"); exit(0) }

        if step == "smooth" { await smooth(env, app, home, bundleID, say); exit(0) }
        if step == "away" { await away(env, app, home, bundleID, say); exit(0) }
        if step == "keys" { await keys(env, app, home, bundleID, say); exit(0) }
        if step == "full" { await overFullScreen(env, app, home, bundleID, say); exit(0) }
        if step == "hidden" { await hiddenScreen(env, app, home, bundleID, say); exit(0) }

        for round in 1...(step == "cycle" ? 2 : 1) {
            let started = Date()
            env.apps.openForProbe(bundleID)
            var state = ""
            while Date().timeIntervalSince(started) < 8 {
                state = env.apps.stateForProbe?.state ?? "none"
                if state == "docked" || state == "live" || state.hasPrefix("failed") || state == "viewing" { break }
                await sleep(0.02)
            }
            say("round \(round): \(state) after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            await sleep(1.2)
            let inside = frame(app)
            say("round \(round): window \(inside.map(String.init(describing:)) ?? "gone"), panel \(env.apps.stateForProbe?.panel.map(String.init(describing:)) ?? "none"), "
                + "in front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID), notch aside \(env.notch.appInNotch)")
            if step == "crash" { say("killing sidekick"); kill(getpid(), SIGKILL) }
            if step == "quit" { say("quitting"); NSApp.terminate(nil); return }
            env.apps.close()
            await sleep(1.5)
            let back = frame(app)
            if inside == home { say("round \(round): FAILED, the window never moved") }
            say("round \(round): back \(back.map(String.init(describing:)) ?? "gone") same \(back == home), notch aside \(env.notch.appInNotch), waiting \(env.apps.windowsWaiting)")
        }
        exit(0)
    }

    /// Asks the main thread for an answer all the time and keeps the longest wait: that long, nothing could move, and
    /// key presses waited too.
    private final class FreezeMeter: @unchecked Sendable {
        private let lock = NSLock()
        private var longest = 0.0, over = 0, on = true
        init() {
            Thread.detachNewThread { [self] in
                while running {
                    let t = CACurrentMediaTime()
                    DispatchQueue.main.sync {}
                    let ms = (CACurrentMediaTime() - t) * 1000
                    lock.withLock { longest = max(longest, ms); if ms > 17 { over += 1 } }
                    usleep(1000)
                }
            }
        }
        private var running: Bool { lock.withLock { on } }
        func stop() { lock.withLock { on = false } }
        /// The longest wait since the last call, and how many were longer than a frame (60 a second).
        func take() -> String {
            lock.withLock {
                defer { longest = 0; over = 0 }
                return "longest freeze \(Int(longest.rounded())) ms, \(over) over a frame"
            }
        }
    }

    private static func smooth(_ env: AppEnvironment, _ app: NSRunningApplication, _ home: CGRect, _ id: String, _ say: (String) -> Void) async {
        func tell(_ s: String) { DistributedNotificationCenter.default().postNotificationName(.init(id), object: s, userInfo: nil, deliverImmediately: true) }
        var o = AppsInNotchSettings()
        o.otherDesktops = false
        env.apps.probe(options: o.options)
        await sleep(2)
        let meter = FreezeMeter()
        await sleep(1)
        say("doing nothing: \(meter.take())")
        for (name, command) in [("plain", ""), ("won't get smaller", "minimum"), ("answers slowly", "slow")] {
            if !command.isEmpty { tell(command); await sleep(0.6) }
            let place = frame(app)
            for round in 1...3 {
                _ = meter.take()
                let t = CACurrentMediaTime()
                env.apps.openForProbe(id)
                var state = ""
                while CACurrentMediaTime() - t < 8 {
                    state = env.apps.stateForProbe?.state ?? "none"
                    if state == "docked" || state.hasPrefix("failed") || state == "viewing" { break }
                    await sleep(0.005)
                }
                let opened = Int((CACurrentMediaTime() - t) * 1000)
                await sleep(0.3)
                say("\(name) \(round): \(state) in \(opened) ms, \(meter.take())")
                env.apps.close()
                await sleep(1.4)
                say("\(name) \(round): closed, \(meter.take()), back \(frame(app) == place), waiting \(env.apps.windowsWaiting)")
            }
        }
        meter.stop()
    }

    /// Films the ways to close: another app's big window comes forward, a small one does, the shortcut, the shortcut with
    /// only the list open, with a window from another desktop, and with an app that answers slowly. The list is filmed too
    /// small to read: it has the titles of real windows.
    private static func away(_ env: AppEnvironment, _ app: NSRunningApplication, _ home: CGRect, _ id: String, _ say: (String) -> Void) async {
        func tell(_ to: String, _ s: String) { DistributedNotificationCenter.default().postNotificationName(.init(to), object: s, userInfo: nil, deliverImmediately: true) }
        guard let folder = LaunchFlags.string("appsProbeFilm"),
              let other = NSRunningApplication.runningApplications(withBundleIdentifier: "com.example.fulltest").first else { return say("needs -appsProbeFilm and the second test app") }
        var o = AppsInNotchSettings()
        o.otherDesktops = false
        env.apps.probe(options: o.options)
        await sleep(1)
        for way in ["big", "small", "shortcut", "shortcut 2", "shortcut 3", "slow", "list", "desktop"] {
            // The big one is the app you come from, so the window has to go home behind it.
            tell("com.example.fulltest", way == "small" ? "small" : "big")
            if way == "desktop" {
                o.otherDesktops = true
                env.apps.probe(options: o.options)
                tell(id, "desktop other")
                await sleep(1)
            }
            if way == "slow" { tell(id, "slow") }
            await sleep(0.4)
            let open = way == "list" ? "selecting" : "docked"
            if way == "list" { env.apps.toggle() } else { env.apps.openForProbe(id) }
            let asked = Date()
            while Date().timeIntervalSince(asked) < 8, env.apps.stateForProbe?.state != open { await sleep(0.02) }
            guard env.apps.stateForProbe?.state == open, let panel = env.apps.stateForProbe?.panel else { say("\(way): never opened"); continue }
            await sleep(1)
            let film = AppsProbeFilm()
            do { try await film.start(area: CGRect(x: panel.minX, y: 0, width: panel.width, height: panel.height + 20), shrink: way == "list" ? 6 : 2) } catch { say("can't film: \(error)"); return }
            await sleep(0.5)
            let t = CACurrentMediaTime()
            if way != "big", way != "small" { env.apps.toggle() } else {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(other.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
            while CACurrentMediaTime() - t < 1, env.apps.stateForProbe?.state != "closed" { await sleep(0.001) }
            let noticed = Int((CACurrentMediaTime() - t) * 1000)
            await sleep(1)
            if way == "desktop" {
                env.apps.putWindowsBack()
                await sleep(0.5)
            }
            let n = await film.save(since: t, to: URL(fileURLWithPath: folder).appendingPathComponent(way))
            if way == "slow" { tell(id, "quick") }
            say("\(way): noticed after \(noticed) ms, \(n) pictures, back \(frame(app) == home), waiting \(env.apps.windowsWaiting)")
        }
    }

    /// Presses the shortcut you chose, then ⌃⌘1, as a keyboard would, so the whole way from the key to the window is
    /// checked. The shortcut shows the list; the app is picked by typing its name, put back, and has to stay out.
    private static func keys(_ env: AppEnvironment, _ app: NSRunningApplication, _ home: CGRect, _ id: String, _ say: (String) -> Void) async {
        let mine = env.settings.data.apps
        say("switched on \(mine.on), shortcut \(mine.chord.symbols), listening for keys \(env.hotkeys.isRunning), "
            + "keys blocked by a password field \(IsSecureEventInputEnabled()), in front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
        func press(_ c: KeyChord) {
            let source = CGEventSource(stateID: .hidSystemState)
            var flags: CGEventFlags = []
            if c.modifiers.contains(.option) { flags.insert(.maskAlternate) }
            if c.modifiers.contains(.control) { flags.insert(.maskControl) }
            if c.modifiers.contains(.command) { flags.insert(.maskCommand) }
            if c.modifiers.contains(.shift) { flags.insert(.maskShift) }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(c.keyCode), keyDown: down)
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
            }
        }
        func state(_ wanted: [String], _ seconds: Double) async -> String {
            let t = Date()
            var now = ""
            while Date().timeIntervalSince(t) < seconds {
                now = env.apps.stateForProbe?.state ?? "none"
                if wanted.contains(now) || now.hasPrefix("failed") { break }
                await sleep(0.02)
            }
            return "\(now) after \(Int(Date().timeIntervalSince(t) * 1000)) ms"
        }
        var on = mine
        on.on = true
        on.favorites = [id]
        env.settings.data.apps = on
        env.applyHotkeys()
        await sleep(0.5)
        func type(_ text: String) {
            for c in text.utf16 {
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: [c])
                    e?.post(tap: .cghidEventTap)
                }
            }
        }
        for (name, chord) in [("shortcut", on.chord), ("⌃⌘1", KeyChord(keyCode: kVK_ANSI_1, modifiers: [.control, .command])), ("shortcut after the favorite", on.chord)] {
            press(chord)
            if chord == on.chord {
                say("\(name): \(await state(["selecting"], 4))")
                await sleep(1.5)
                let now = env.apps.stateForProbe?.state ?? "none"
                say("\(name): still the list \(now == "selecting"), window untouched \(frame(app) == home), keyboard here \(NSApp.keyWindow != nil)")
                guard now == "selecting", NSApp.keyWindow != nil else { env.apps.close(); break }
                type(app.localizedName ?? "")
                await sleep(0.4)
                press(KeyChord(keyCode: kVK_Return, modifiers: []))
            }
            say("\(name): \(await state(["docked", "live", "viewing"], 8))")
            await sleep(0.8)
            say("\(name): window \(frame(app).map(String.init(describing:)) ?? "gone")")
            press(chord)
            say("\(name) again: \(await state(["closed"], 4))")
            await sleep(1.2)
            say("\(name): back \(frame(app) == home), waiting \(env.apps.windowsWaiting)")
        }
        // Put back and straight on to the list: the list keeps the keyboard, and the window still goes home.
        env.apps.openForProbe(id)
        _ = await state(["docked"], 8)
        for pause in [0.05, 0.12, 0.25] {
            await sleep(0.8)
            press(on.chord)
            await sleep(pause)
            press(on.chord)
            let list = await state(["selecting"], 4)
            await sleep(1)
            say("list \(Int(pause * 1000)) ms after putting back: \(list), keyboard here \(NSApp.keyWindow != nil && NSApp.isActive), back \(frame(app) == home), waiting \(env.apps.windowsWaiting)")
            press(on.chord)
            _ = await state(["closed"], 4)
            await sleep(0.8)
            env.apps.openForProbe(id)
            _ = await state(["docked"], 8)
        }
        env.apps.close()
        await sleep(1)
        env.settings.data.apps = mine
        env.applyHotkeys()
        await sleep(0.5)
    }

    /// The hidden screen: a favorite kept ready waits there, Sidekick's own parts don't notice it, a video removes it,
    /// and a window from another desktop comes over and goes back. The test app listens for commands.
    private static func hiddenScreen(_ env: AppEnvironment, _ app: NSRunningApplication, _ home: CGRect, _ id: String, _ say: (String) -> Void) async {
        func tell(_ s: String) { DistributedNotificationCenter.default().postNotificationName(.init(id), object: s, userInfo: nil, deliverImmediately: true) }
        func hidden() -> String { let h = env.apps.hiddenScreenForProbe; return "hidden screen \(h.ready ? "on" : "off")\(h.occupied ? " with a window" : "")" }
        func open() async -> String {
            let t = Date()
            env.apps.openForProbe(id)
            var state = ""
            while Date().timeIntervalSince(t) < 9 {
                state = env.apps.stateForProbe?.state ?? "none"
                if ["docked", "live", "viewing"].contains(state) || state.hasPrefix("failed") { break }
                await sleep(0.02)
            }
            return "\(state) after \(Int(Date().timeIntervalSince(t) * 1000)) ms"
        }
        var o = AppsInNotchSettings()
        o.favorites = [id]
        o.keepsReady = true
        env.apps.probe(options: o.options)
        await sleep(3)
        let overlayBefore = env.coordinator.overlay.windowCountForProbe
        say("kept ready: \(hidden()); screens \(NSScreen.screens.count), real \(NSScreen.real.count), cursor windows \(overlayBefore)")
        say("first: \(await open())")
        await sleep(0.8)
        env.apps.close()
        await sleep(1.5)
        say("closed: \(hidden()); window at \(frame(app).map(String.init(describing:)) ?? "none")")
        if let shot = try? await env.capturer.captureForReading() { say("screenshot \(shot.width)x\(shot.height) of the real screen \(NSScreen.focused.frame.size)") }
        say("second: \(await open())")
        env.apps.close()
        await sleep(1.5)
        // Not kept ready any more: the hidden screen goes by itself, then an opening from another desktop makes it.
        o.keepsReady = false
        env.apps.probe(options: o.options)
        await sleep(1.5)
        say("not kept ready: \(hidden()); window back \(frame(app) == home)")
        tell("desktop other")
        await sleep(1)
        say("moved to another desktop: on this one \(frame(app) != nil)")
        say("from another desktop: \(await open())")
        await sleep(0.8)
        say("now on this one \(frame(app).map(String.init(describing:)) ?? "no")")
        env.apps.close()
        await sleep(2)
        say("closed: on this one \(frame(app) != nil), waiting \(env.apps.windowsWaiting), \(hidden())")
        env.apps.putWindowsBack()
        await sleep(10)
        say("put back: \(frame(app).map(String.init(describing:)) ?? "none"), \(hidden())")

        o.keepsReady = true
        env.apps.probe(options: o.options)
        await sleep(3)
        tell("video on")
        await sleep(4)
        say("a video starts: \(hidden()); window back \(frame(app) == home)")
        say("opening during the video: \(await open()), \(hidden())")
        env.apps.close()
        await sleep(1)
        tell("video off")
        exit(0)
    }

    /// Live: a second test app goes full screen, the first opens over it, and the mouse is moved in, clicked, and moved
    /// out again (the test app prints the click it gets). Moves the real pointer, so only when nobody is at the Mac.
    private static func overFullScreen(_ env: AppEnvironment, _ app: NSRunningApplication, _ home: CGRect, _ id: String, _ say: (String) -> Void) async {
        func tell(_ to: String, _ s: String) { DistributedNotificationCenter.default().postNotificationName(.init(to), object: s, userInfo: nil, deliverImmediately: true) }
        let big = "com.example.fulltest", start = CGEvent(source: nil)?.location ?? .zero
        func state() -> String { env.apps.stateForProbe?.state ?? "none" }
        func open() async -> String {
            let t = Date()
            env.apps.openForProbe(id)
            while Date().timeIntervalSince(t) < 12, !["docked", "live", "viewing", "dockedElsewhere"].contains(state()), !state().hasPrefix("failed") { await sleep(0.02) }
            return "\(state()) after \(Int(Date().timeIntervalSince(t) * 1000)) ms"
        }
        tell(big, "front")
        await sleep(0.5)
        tell(big, "full")
        await sleep(3)
        say("full screen in front: \(FullscreenDetector.isFullscreen(on: .notched))")
        var o = AppsInNotchSettings()
        env.apps.probe(options: o.options)
        say("over full screen: \(await open())")
        await sleep(0.5)
        if let cast = env.apps.liveForProbe {
            let source = CGEventSource(stateID: .hidSystemState)
            func move(_ d: CGPoint) async {
                for _ in 0..<12 {
                    let at = CGEvent(source: nil)?.location ?? .zero
                    let e = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: at.x + d.x / 12, y: at.y + d.y / 12), mouseButton: .left)
                    e?.setIntegerValueField(.mouseEventDeltaX, value: Int64((d.x / 12).rounded()))
                    e?.setIntegerValueField(.mouseEventDeltaY, value: Int64((d.y / 12).rounded()))
                    e?.post(tap: .cghidEventTap)
                    await sleep(0.016)
                }
            }
            func onHidden() -> Bool { HiddenScreens.pointerOffset != nil }
            CGWarpMouseCursorPosition(CGPoint(x: cast.midX, y: cast.maxY + 80))
            CGAssociateMouseAndMouseCursorPosition(1)
            await sleep(0.1)
            await move(CGPoint(x: 0, y: -(cast.height / 2 + 80)))
            await sleep(0.4)
            let seen = NSScreen.pointer, h = NSScreen.screens[0].frame.height
            say("mouse moved in: handed over \(onHidden()), seen at \(Int(seen.x)),\(Int(h - seen.y)) (middle is \(Int(cast.midX)),\(Int(cast.midY)))")
            let at = CGEvent(source: nil)?.location ?? .zero
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
                await sleep(0.06)
            }
            await sleep(0.8)
            say("clicked: still open \(state() == "live"), app in front \(app.isActive)")
            await move(CGPoint(x: 0, y: cast.height / 2 + 80))
            await sleep(0.3)
            say("mouse moved out: given back \(!onHidden())")
        }
        env.apps.close()
        await sleep(2)
        say("closed: waiting \(env.apps.windowsWaiting), pointer back \(HiddenScreens.pointerOffset == nil)")
        o.overFullScreen = false
        env.apps.probe(options: o.options)
        tell(id, "restarted")
        say("switched off: \(await open())")
        env.apps.close()
        await sleep(1)
        tell(id, "closed")
        tell(big, "full")
        await sleep(3)
        tell(id, "full screen left")
        env.apps.putWindowsBack()
        await sleep(2)
        say("full screen left: window back \(frame(app) == home), hidden screen \(env.apps.hiddenScreenForProbe.ready ? "on" : "off")")
        tell(big, "quit")
        CGWarpMouseCursorPosition(start)
        CGAssociateMouseAndMouseCursorPosition(1)
        exit(0)
    }

    /// The app's window that is on screen (apps also have invisible ones), in global top-left points.
    private static func frame(_ app: NSRunningApplication) -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where w[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && w[kCGWindowLayer as String] as? Int == 0 {
            if let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d), r.width > 200, r.height > 150 { return r }
        }
        return nil
    }

    private static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
}
