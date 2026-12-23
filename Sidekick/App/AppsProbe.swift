import AppKit

/// `-appsProbe <bundle id>`: opens that app in the notch of the real, running Sidekick, checks where its window went,
/// closes it and checks that the window is back exactly where it was. Meant for a throwaway app with one window.
/// With `-appsProbeStep crash` it kills Sidekick halfway instead; the next start has to put the window back.
/// With `-appsProbeStep quit` it quits halfway.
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
