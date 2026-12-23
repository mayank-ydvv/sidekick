import AppKit
import AVFoundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let env = AppEnvironment()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Unit tests use the app as host; don't start hotkeys, downloads or windows.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        if let files = LaunchFlags.string("sttProbe") {
            Task { await STTProbe.run(env: env, files: files.split(separator: ",").map(String.init)) }
            return
        }
        if LaunchFlags.bool("memoryProbe") {
            Task { await MemoryProbe.run(env: env) }
            return
        }
        if LaunchFlags.bool("requestCalendar") {
            // Hidden: ask for Calendar + Reminders access now (the system shows its own Allow dialogs).
            Task { @MainActor in
                NSApp.activate(ignoringOtherApps: true)
                print("CAL before: calendar=\(AppleTools.accessDescription(.event)) reminders=\(AppleTools.accessDescription(.reminder))")
                _ = await AppleTools.requestAccess(.event)
                _ = await AppleTools.requestAccess(.reminder)
                print("CAL after: calendar=\(AppleTools.accessDescription(.event)) reminders=\(AppleTools.accessDescription(.reminder))")
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let q = LaunchFlags.string("searchProbe") {
            Task { await SearchProbe.run(env: env, query: q) }
            return
        }
        if let t = LaunchFlags.string("replaceProbe") {
            ReplaceProbe.text = String(decoding: Array(t.utf8), as: UTF8.self)
            Task { await ReplaceProbe.run() }
            return
        }
        if LaunchFlags.bool("healthProbe") {
            Task { await HealthProbe.run(env: env) }
            return
        }
        if let files = LaunchFlags.string("markProbe") {
            Task { await MarkProbe.run(env: env, files: files.split(separator: ",").map(String.init)) }
            return
        }
        if LaunchFlags.bool("micProbe") {
            Task { await MicProbe.run(env: env) }
            return
        }
        if LaunchFlags.bool("cameraProbe") {
            CameraProbe.run()
            return
        }
        if LaunchFlags.bool("ocrProbe") {
            Task { await OCRProbe.run(env: env) }
            return
        }
        if let t = LaunchFlags.string("typeProbe") {
            TypeProbe.text = String(decoding: Array(t.utf8), as: UTF8.self)
            Task { await TypeProbe.run() }
            return
        }
        if LaunchFlags.bool("pasteProbe") {
            // Pastes a fake (invalid) Groq-shaped key into the real Settings → ai & keys groq box with ⌘V and reports
            // what the field and the save flow did. The clipboard is restored afterwards.
            env.showSettings(tab: "ai")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [env] in
                MainActor.assumeIsolated { PasteProbe.run(env: env) }
            }
            return
        }
        if let q = LaunchFlags.string("chatProbe") {
            ChatProbe.questions = String(decoding: Array(q.utf8), as: UTF8.self).components(separatedBy: "|")
            Task { await ChatProbe.run(env: env) }
            return
        }
        if LaunchFlags.bool("ttsCheck") { Task { await TTSCheck.run() }; return }
        if LaunchFlags.bool("keychainProbe") {
            // Writes, reads back and deletes a throwaway item (checks new Keychain entries can be created).
            let acct = "selftest-probe"
            let wrote = Keychain.set("probe-value", for: acct)
            let back = Keychain.get(acct) == "probe-value"
            let deleted = Keychain.delete(acct)
            print("KEYCHAIN write=\(wrote) readBack=\(back) delete=\(deleted)")
            for k in ProviderKind.allCases { print("KEYCHAIN \(k.name) key present=\(Keychain.get(k.keychainAccount) != nil)") }
            fflush(stdout); exit(0)
        }
        if let q = LaunchFlags.string("talkProbe") {
            // Handed over via a static (passing the string into the async call crashed in optimized builds).
            TalkProbe.question = String(decoding: Array(q.utf8), as: UTF8.self)
            Task { await TalkProbe.run(env: env) }
            return
        }
        if let prefix = LaunchFlags.string("voiceProbe") {
            Task { await VoiceProbe.run(prefix: prefix) }
            return
        }
        if LaunchFlags.bool("langProbe") {
            Task { await LangProbe.run(env: env) }
            return
        }
        if let pidText = LaunchFlags.string("browserProbe"), let pid = pid_t(pidText) {
            // Reads, fills and clicks a test form hosted by another (test) process, through the same Accessibility
            // code the browser tools use. Never touches the user's browsers.
            PageAX.noTyping = true
            Task.detached {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                var found: AXUIElement?
                for _ in 0..<10 where found == nil {
                    found = PageAX.find(in: app, role: "AXWebArea")
                    if found == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                }
                guard let page = found else {
                    var roles: [String] = []
                    PageAX.walk(app, maxVisited: 40) { el, r in roles.append(r); return true }
                    print("BROWSER no web area; trusted=\(AXIsProcessTrusted()) tree: \(roles)"); exit(1)
                }
                print("BROWSER read:\n" + PageAX.text(of: page))
                let fields = PageAX.fields(in: page)
                guard let me = NSRunningApplication(processIdentifier: pid) else { exit(1) }
                for (want, value) in [("Full name", "Test Person"), ("email", "test@example.com"), ("Subscribe to updates", "true"), ("password", "x")] {
                    guard let f = fields.map({ ($0, BrowserTools.score(label: $0.label, query: want)) }).filter({ $0.1 > 0 }).max(by: { $0.1 < $1.1 })?.0 else {
                        print("BROWSER fill \(want): not found"); continue
                    }
                    if f.secure { print("BROWSER fill \(want): password field, skipped"); continue }
                    print("BROWSER fill \(want) → \(f.label): \(await PageAX.set(f, value: value, app: me))")
                }
                let clicks = PageAX.clickables(in: page)
                print("BROWSER clickables: \(clicks.map(\.label)) · 'Send message' asks first: \(BrowserTools.isOutwardFacing("Send message"))")
                if let p = clicks.first(where: { $0.label == "Preview" }) {
                    print("BROWSER press Preview: \(AXUIElementPerformAction(p.element, kAXPressAction as CFString) == .success)")
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
                print("BROWSER after:\n" + PageAX.text(of: page))
                fflush(stdout); exit(0)
            }
            return
        }
        if LaunchFlags.bool("updateProbe") {
            env.updater.onProbeResult = { r in print("UPDATE \(AppUpdater.version) → \(r)"); fflush(stdout); exit(0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [env] in env.updater.probe() }
            return
        }
        if let q = LaunchFlags.string("intentProbe") {
            // Runs the Siri / Shortcuts actions in-process (the note it saves is deleted again).
            let question = String(decoding: Array(q.utf8), as: UTF8.self)
            Task {
                var ask = AskSidekickIntent()
                ask.question = question
                do { _ = try await ask.perform(); print("INTENT ask ok: \(try await env.quickAnswer(question))") }
                catch { print("INTENT ask failed: \(error)") }
                var save = SaveSidekickNoteIntent()
                save.text = "intent probe note, safe to delete"
                save.title = nil
                do {
                    _ = try await save.perform()
                    let n = env.hub.notes.notes.first { $0.body == "intent probe note, safe to delete" }
                    print("INTENT save ok title=\(n?.title ?? "missing")")
                    if let n { env.hub.notes.remove(n) }
                } catch { print("INTENT save failed: \(error)") }
                do { _ = try await StopMeetingNotesIntent().perform(); print("INTENT stop-notes ok (not recording)") }
                catch { print("INTENT stop-notes failed: \(error)") }
                fflush(stdout); exit(0)
            }
            return
        }
        if LaunchFlags.bool("meetingLifecycleProbe") {
            // start → two 5 s chunks → stop, counting audio only (nothing transcribed or kept).
            Task {
                let m = env.meetingNotes!
                m.countOnly = true
                m.chunkSeconds = 5
                await m.start(callApp: nil)
                print("MEETING started phase=\(m.phase) islandNotes=\(env.island.notesSince != nil) live=\(env.island.live.map(\.id))")
                try? await Task.sleep(nanoseconds: 11_000_000_000)
                m.stop()
                while m.phase != .idle { try? await Task.sleep(nanoseconds: 200_000_000) }
                print("MEETING stopped phase=\(m.phase) islandNotes=\(env.island.notesSince != nil) alert=\(String(describing: env.island.alert?.kind))")
                fflush(stdout); exit(0)
            }
            return
        }
        if let dir = LaunchFlags.string("meetingProbe") {
            // me.wav / them.wav (16 kHz mono): the call's sound first, then you — as two people taking turns.
            Task {
                func load(_ name: String) -> [Float] {
                    guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: dir).appendingPathComponent(name)),
                          let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
                          (try? f.read(into: b)) != nil, let ch = b.floatChannelData?[0] else { return [] }
                    return Array(UnsafeBufferPointer(start: ch, count: Int(b.frameLength)))
                }
                let them = load("them.wav"), me = load("me.wav")
                let gap = [Float](repeating: 0, count: Int(AudioCapture.sampleRate * 1.5))
                let system = them + gap + [Float](repeating: 0, count: me.count)
                let mic = [Float](repeating: 0, count: them.count) + gap + me
                print("MEETING system audio samples in 2 s: \(await env.meetingNotes.probeSystemAudio())")
                env.ensureWhisper()
                while !(await env.stt.isReady) { try? await Task.sleep(nanoseconds: 300_000_000) }
                if let r = await env.meetingNotes.probe(mic: mic, system: system) {
                    print("MEETING title: \(r.title)\nMEETING body:\n\(r.body)")
                } else { print("MEETING no notes") }
                fflush(stdout); exit(0)
            }
            return
        }
        if let q = LaunchFlags.string("findProbe") {
            // Checks: how fast the screen is read, small and full size, and how many matches each finds (counts only).
            Task {
                let cap = ScreenCapturer()
                let t0 = ProcessInfo.processInfo.systemUptime
                guard let shot = try? await cap.capture(readBrowserURL: false) else { print("FIND no capture"); exit(1) }
                let small = ScreenText.read(shot.image)
                let t1 = ProcessInfo.processInfo.systemUptime
                let full = (try? await cap.captureForReading()).map { ScreenText.read($0) } ?? []
                let t2 = ProcessInfo.processInfo.systemUptime
                print("FIND small: \(small.count) lines \(Int((t1 - t0) * 1000))ms, hits \(FindText.find(q, in: small).count)")
                print("FIND full: \(full.count) lines \(Int((t2 - t1) * 1000))ms, hits \(FindText.find(q, in: full).count)")
                fflush(stdout); exit(0)
            }
            return
        }
        if let out = LaunchFlags.string("circleProbe") {
            // Checks: the buddy circles the Apple menu; prints where things ended up and saves the overlay.
            Task { @MainActor in
                let o = env.coordinator.overlay
                o.start()
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let screen = NSScreen.screens.first else { exit(1) }
                let r = CGRect(x: screen.frame.minX + 8, y: screen.frame.maxY - NSStatusBar.system.thickness, width: 30, height: NSStatusBar.system.thickness)
                o.clearAnnotations()
                o.circle(r.insetBy(dx: -10, dy: -6), label: "the apple menu")
                // A second match, drawn without the buddy (like "found it in 2 places").
                o.circle(CGRect(x: screen.frame.minX + 300, y: screen.frame.midY, width: 120, height: 30), label: nil, traced: false)
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                print("CIRCLE layers=\(o.stickyLayerCount) sticky=\(o.hasStickyCircle) buddy=\(Int(o.buddyPoint.x)),\(Int(o.buddyPoint.y)) target=\(Int(r.midX)),\(Int(r.midY))")
                o.debugRender(to: URL(fileURLWithPath: out))
                fflush(stdout)
                exit(0)
            }
            return
        }
        if let folder = LaunchFlags.string("readmeGif") {
            Task { await ReadmeShots.runGif(env: env, folder: folder) }
            return
        }
        if let folder = LaunchFlags.string("readmeShots") {
            Task { await ReadmeShots.run(env: env, folder: folder) }
            return
        }
        if let folder = LaunchFlags.string("guideShots") {
            Task { await UISnapshot.runGuide(env: env, folder: folder) }
            return
        }
        if let folder = LaunchFlags.string("snapshotUI") {
            Task { await UISnapshot.run(env: env, folder: folder) }
            return
        }
        if LaunchFlags.bool("uiTest") {
            Task { await UITest.run(env: env) }
            return
        }
        if LaunchFlags.bool("geminiProbe") {
            Task { await GeminiProbe.run(env: env) }
            return
        }
        if LaunchFlags.bool("featureTest") {
            Task { await FeatureTest.run(env: env) }
            return
        }
        if LaunchFlags.bool("selfTest") {
            Task { await SelfTest.run(env: env) }
            return
        }
        #if DEBUG
        if let path = LaunchFlags.string("benchWhisper") {
            Task { await WhisperBench.run(path: path, model: env.settings.data.whisperModel, stt: env.stt) }
            return
        }
        #endif
        quitCleanlyOnSignal()
        env.launch()
        if let id = LaunchFlags.string("appsProbe") { Task { await AppsProbe.run(env: env, bundleID: id) } }
        // Hidden (visual checks): with `-pointDemo YES`, posting the distributed notification
        // "com.mayankyadav.sidekick.pointDemo" makes the buddy point at the Apple menu.
        if LaunchFlags.bool("pointDemo") {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.mayankyadav.sidekick.pointDemo"),
                                                                object: nil, queue: .main) { [env] _ in
                MainActor.assumeIsolated { env.coordinator.overlay.demo() }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.mayankyadav.sidekick.island"),
                                                                object: nil, queue: .main) { [env] n in
                let cmd = n.object as? String ?? ""
                MainActor.assumeIsolated { env.debugIsland(cmd) }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.mayankyadav.sidekick.message"),
                                                                object: nil, queue: .main) { [env] n in
                let text = n.object as? String ?? "didn't catch that"
                MainActor.assumeIsolated { env.coordinator.debugMessage(text) }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.mayankyadav.sidekick.heading"),
                                                                object: nil, queue: .main) { [env] n in
                let deg = Double(n.object as? String ?? "0") ?? 0
                MainActor.assumeIsolated { env.coordinator.overlay.debugHeading(deg * .pi / 180) }
            }
        }
    }

    private var termination: DispatchSourceSignal?

    /// `kill` and `pkill` (updates from the terminal, `build.sh install`) quit like the menu does, so a window under
    /// the notch still goes home.
    private func quitCleanlyOnSignal() {
        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s.setEventHandler { NSApp.terminate(nil) }
        s.resume()
        termination = s
    }

    func applicationWillTerminate(_ notification: Notification) {
        env.apps.stop()   // first: other apps' windows go home whatever happens next
        if env.agent.isActive { env.agent.cancel() }
        env.coordinator.cancelAll()
        env.hotkeys.stop()
    }
}
