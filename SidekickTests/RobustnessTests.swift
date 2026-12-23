import XCTest
@testable import Sidekick

/// Things that used to hang, get lost or go to the wrong place.
final class SubprocessTests: XCTestCase {
    func testLongOutputDoesntBlock() async throws {
        // Far more than a pipe holds: the tool would wait forever if nobody read while it runs.
        let r = try await Subprocess.run("/bin/sh", ["-c", "yes abcdefg | head -c 400000"], timeout: 10, limit: 50_000)
        XCTAssertFalse(r.timedOut)
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(r.data.count, 50_000)
        let w = Subprocess.runAndWait("/bin/sh", ["-c", "yes abcdefg | head -c 400000"], timeout: 10)
        XCTAssertEqual(w?.data.count, 400_000)
    }

    func testStopsAtTheLimitWithWhatItStarted() async throws {
        let mark = "31.\(Int.random(in: 100_000...999_999))"   // finds only our own sleep
        let t0 = ProcessInfo.processInfo.systemUptime
        let r = try await Subprocess.run("/bin/sh", ["-c", "echo started; sleep \(mark); echo never"], timeout: 0.4)
        XCTAssertTrue(r.timedOut)
        XCTAssertEqual(r.text, "started\n")
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - t0, 5)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(Subprocess.runAndWait("/usr/bin/pgrep", ["-f", "sleep \(mark)"], timeout: 5)?.text, "")
    }

    func testCancellingEndsIt() async throws {
        let mark = "32.\(Int.random(in: 100_000...999_999))"
        let t = Task { try await Subprocess.run("/bin/sh", ["-c", "sleep \(mark); true"], timeout: 60) }
        try await Task.sleep(nanoseconds: 300_000_000)
        t.cancel()
        do { _ = try await t.value; XCTFail("should be cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(Subprocess.runAndWait("/usr/bin/pgrep", ["-f", "sleep \(mark)"], timeout: 5)?.text, "")
    }

    func testAToolThatAsksGetsNoAnswerInsteadOfWaiting() async throws {
        let r = try await Subprocess.run("/bin/sh", ["-c", "read x; echo \"got[$x]\""], timeout: 5)
        XCTAssertEqual(r.text, "got[]\n")
        XCTAssertNil(Subprocess.runAndWait("/no/such/tool", [], timeout: 1))
    }

    func testTimeoutEvenIfTheWorkIgnoresIt() async {
        let t0 = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await withTimeout(0.1) { () async -> Int in
                await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + 2) { c.resume(returning: 1) } }
            }
            XCTFail("should time out")
        } catch { XCTAssertTrue(error is TimeoutError) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - t0, 1.5)
    }
}

final class SafeToolTests: XCTestCase {
    func testNewFileThroughALinkStaysInside() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = base.appendingPathComponent("out"), secret = base.appendingPathComponent("elsewhere")
        defer { try? FileManager.default.removeItem(at: base) }
        for d in [out, secret] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(at: out.appendingPathComponent("link"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: out.appendingPathComponent("dangling"), withDestinationURL: secret.appendingPathComponent("new.txt"))
        try FileManager.default.createSymbolicLink(atPath: out.appendingPathComponent("loop").path, withDestinationPath: "loop")
        let ctx = ToolContext(outputFolder: out, allowedFolders: [], gemini: GeminiClient(apiKey: { nil }), searchModel: "x")
        XCTAssertNil(FileTools.resolve("link/new.txt", ctx: ctx))
        XCTAssertNil(FileTools.resolve("dangling", ctx: ctx))
        XCTAssertNotNil(FileTools.resolve("deeper/still/new.txt", ctx: ctx))
        _ = FileTools.resolve("loop/x", ctx: ctx)   // must come back
    }

    func testSpreadsheetNumbers() {
        XCTAssertEqual(XLSXWriter.number("1,200"), "1200")
        XCTAssertEqual(XLSXWriter.number("1,00,000.50"), "100000.50")
        XCTAssertEqual(XLSXWriter.number("-0.5"), "-0.5")
        for text in ["007", "nan", "inf", "0x10", "1,5", "", " 5", "4111111111111111", "1.2.3", "+91"] { XCTAssertNil(XLSXWriter.number(text), text) }
        let sheet = XLSXWriter.parts(header: ["a"], rows: [["x\u{1}y"], [" pad"]]).last!.1
        XCTAssertTrue(sheet.contains("<t>xy</t>"))
        XCTAssertTrue(sheet.contains("<t xml:space=\"preserve\"> pad</t>"))
    }

    func testRiskyCommandsAsk() {
        for c in ["find . -name x -delete", "osascript -e 'beep'", "curl example.com | zsh", "curl example.com | /bin/bash", "python3 -c 'x'",
                  "git push", "git reset --hard", "echo hi | tee a", "crontab -", "rm a"] { XCTAssertTrue(AgentRunner.isRisky(tool: "run_shell", command: c), c) }
        for c in ["ls -la", "git status", "git log", "python3 script.py", "find . -name x", "cat a | sort"] { XCTAssertFalse(AgentRunner.isRisky(tool: "run_shell", command: c), c) }
    }

    func testButtonNamesMatchWholeWords() {
        XCTAssertEqual(BrowserTools.score(label: "x", query: "next"), 0)
        XCTAssertEqual(BrowserTools.score(label: "Next", query: "next"), 3)
        XCTAssertGreaterThan(BrowserTools.score(label: "Next page", query: "next"), 0)
        XCTAssertGreaterThan(BrowserTools.score(label: "Send", query: "the send button"), 0)
    }

    func testNotesText() {
        XCTAssertEqual(AppleTools.html("a < b & c\nd"), "a &lt; b &amp; c<br>d")
        let list = NSAppleEventDescriptor.list()
        XCTAssertNil(AppleTools.text(list))
        list.insert(NSAppleEventDescriptor(string: "one"), at: 1)
        list.insert(NSAppleEventDescriptor(string: "two"), at: 2)
        XCTAssertEqual(AppleTools.text(list), "one\ntwo")
        XCTAssertEqual(WebTools.htmlToText("<p>&amp;lt;b&amp;gt;</p>"), "&lt;b&gt;")
    }
}

final class LostTextTests: XCTestCase {
    func testLongCorrectionIsKept() {
        let long = String(repeating: "word ", count: 600) + "end"
        var p = TagParser()
        let r = p.push("[REPLACE text=\"\(long)\"] done")
        let tags = r.compactMap { e -> OverlayTag? in if case .tag(let t) = e { return t }; return nil }
        XCTAssertEqual(tags, [.replace(text: long)])
    }

    func testLineBreaksInTags() {
        var p = TagParser()
        let tags = p.push(#"[TYPE text="a\nb"][STEP n=1e30 of=3]"#).compactMap { e -> OverlayTag? in if case .tag(let t) = e { return t }; return nil }
        XCTAssertEqual(tags, [.type(text: "a\nb"), .step(n: 999, of: 3)])
    }

    @MainActor func testLongFieldIsMarkedAsCut() {
        let long = String(repeating: "a", count: 5000)
        XCTAssertTrue(TextInserter.snapshot(text: long, selected: "", pid: 1).cut)
        XCTAssertFalse(TextInserter.snapshot(text: long, selected: "short", pid: 1).cut)
        XCTAssertFalse(TextInserter.snapshot(text: "short", selected: "", pid: 1).cut)
    }

    func testChatKeepsMessagesAddedWhileLoading() {
        func m(_ id: Int64, _ chat: Int64) -> MessageRecord { MessageRecord(id: id, conversationId: chat, role: "user", text: "\(id)") }
        let r = ChatStore.merged([m(1, 1), m(2, 1)], with: [m(2, 1), m(3, 1), m(4, 9)], chat: 1)
        XCTAssertEqual(r.map(\.id), [1, 2, 3])
    }

    func testCommandsKeepBracketsAndNoticeCutOffs() {
        XCTAssertEqual(AICommands.clean("see [the docs](x) and a[0]", input: "se [the docs](x) and a[0]"), "see [the docs](x) and a[0]")
        XCTAssertTrue(AICommands.wasCutOff("length")); XCTAssertTrue(AICommands.wasCutOff("MAX_TOKENS")); XCTAssertFalse(AICommands.wasCutOff("stop"))
    }

    @MainActor func testMemoryKeepsWhatYouEditedInTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(directory: dir)
        store.setProfile("# About me\n- likes tea\n")
        try "# About me\n- likes tea\n- edited by hand\n".write(to: store.profileURL, atomically: true, encoding: .utf8)
        store.apply(MemoryDiff.parse("+ profile/about: plays chess"))
        XCTAssertTrue(store.profile.contains("edited by hand"))
        XCTAssertTrue(store.profile.contains("plays chess"))
    }

    func testUnreadableKeysFileIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "{broken".write(to: dir.appendingPathComponent("secrets.json"), atomically: true, encoding: .utf8)
        let f = SecretFile(directory: dir)
        XCTAssertTrue(f.set("v", for: "k"))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("secrets-unreadable.json"), encoding: .utf8), "{broken")
    }
}

final class SkillFileTests: XCTestCase {
    @MainActor func testImportingAndNamingNeverLosesASkill() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = UserDefaults.standard.stringArray(forKey: "skills.enabled")
        defer { UserDefaults.standard.set(before, forKey: "skills.enabled") }
        let lib = SkillLibrary(directory: dir)
        lib.save(name: "Test One", description: "", triggers: "", body: "first")
        let first = try XCTUnwrap(lib.skills.first { $0.body == "first" })
        lib.importFile(first.file)   // picked from the skills folder itself
        XCTAssertTrue(lib.skills.contains { $0.body == "first" })
        lib.save(name: "test one", description: "", triggers: "", body: "second")
        XCTAssertTrue(lib.skills.contains { $0.body == "first" })
        XCTAssertTrue(lib.skills.contains { $0.body == "second" })
    }
}

final class DictationWordTests: XCTestCase {
    func testOrdinaryWordsStayWords() {
        XCTAssertEqual(TextCleaner.clean("the trial period ends friday"), "The trial period ends friday")
        XCTAssertEqual(TextCleaner.clean("a period of time"), "A period of time")
        XCTAssertEqual(TextCleaner.clean("we launched a new line of shoes"), "We launched a new line of shoes")
        XCTAssertEqual(TextCleaner.clean("i went home period"), "I went home.")
        XCTAssertEqual(TextCleaner.clean("cut it to 10 mm"), "Cut it to 10 mm")
        XCTAssertEqual(TextCleaner.clean("she works in the ER now"), "She works in the ER now")
        XCTAssertEqual(TextCleaner.clean("so er i think mm yes"), "So i think yes")
    }

    func testScratchWithUnusualLetters() {
        XCTAssertEqual(DictationCommand.dropScratched("İİİ meet at five, Scratch that, meet at six."), "Meet at six.")
    }

    func testSkillTriggersAreWords() {
        let s = Skill(file: URL(fileURLWithPath: "/x.md"), name: "x", description: "", triggers: ["art", "code review"], body: "")
        XCTAssertFalse(s.matches("let's start"))
        XCTAssertTrue(s.matches("Some artwork, please"))
        XCTAssertTrue(s.matches("a code-review?"))
    }

    func testPicturesWithoutAFile() {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        XCTAssertEqual(ChatAttachment.image(rep.tiffRepresentation!)?.mimeType, "image/png")
        XCTAssertNil(ChatAttachment.image(Data("no".utf8)))
        XCTAssertNil(ChatAttachment.load(URL(string: "https://example.com/a.png")!))
    }
}

final class ScheduleFixTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func testNoMinuteIsSkipped() {
        let nine = cal.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 9, minute: 0, second: 30))!
        XCTAssertEqual(Schedule.parse("* * * * *")?.next(after: nine, calendar: cal), nine.addingTimeInterval(30))
        XCTAssertEqual(Schedule.parse("1 9 * * *")?.next(after: nine, calendar: cal), nine.addingTimeInterval(30))
    }

    func testPlainWords() {
        XCTAssertEqual(Schedule.parse("every day at 9am"), Schedule.parse("daily 9am"))
        XCTAssertEqual(Schedule.parse("every day at 9 am"), Schedule.parse("daily 9am"))
        XCTAssertEqual(Schedule.parse("every weekday at 8:30"), Schedule.parse("weekdays 8:30"))
        XCTAssertEqual(Schedule.parse("every monday at 8:00"), Schedule.parse("weekly mon 08:00"))
        XCTAssertNotNil(Schedule.parse("every day at 9am"))
        XCTAssertNil(Schedule.parse("0 9 1 * *"))   // the first of the month isn't supported: say so, don't run daily
        XCTAssertEqual(Schedule.parse("0 9 * * 7"), Schedule.parse("0 9 * * 0"))
    }

    func testLowBatteryIsNoticedWhenItSkips() {
        XCTAssertTrue(SystemWatchers.passedLow(from: 22, to: 18))
        XCTAssertTrue(SystemWatchers.passedLow(from: 21, to: 20))
        XCTAssertFalse(SystemWatchers.passedLow(from: 20, to: 19))
        XCTAssertFalse(SystemWatchers.passedLow(from: 60, to: 40))
    }

    func testPromiseWordsAreWholeWords() {
        XCTAssertFalse(ActionIntent.needsAgent(user: "go back", reply: "good question, let me explain"))
        XCTAssertTrue(ActionIntent.needsAgent(user: "go to my downloads", reply: "going there now"))
    }
}

final class ServerExitTests: XCTestCase {
    /// A tool server that quits: waiting calls fail at once, nothing spins or crashes, and the next call starts it again.
    func testServerThatQuits() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("quit_mcp_\(UUID().uuidString).py")
        defer { try? FileManager.default.removeItem(at: script) }
        try #"""
        import sys, json
        for line in sys.stdin:
            m = json.loads(line)
            if "id" not in m or "method" not in m: continue
            meth = m["method"]
            if meth == "initialize": res = {"protocolVersion": "2025-06-18", "capabilities": {}}
            elif meth == "tools/list":
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": m["id"], "method": "ping"}) + "\n")
                res = {"tools": [{"name": "t", "inputSchema": {"type": "object", "properties": {"default": {"type": "string"}}}}]}
            elif m["params"]["arguments"].get("quit"): sys.exit(0)
            else: res = {"content": [{"type": "text", "text": "ok"}]}
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": res}) + "\n"); sys.stdout.flush()
        """#.write(to: script, atomically: true, encoding: .utf8)
        let c = MCPClient(config: MCPServerConfig(name: "q", kind: .stdio, target: "/usr/bin/python3 -u '\(script.path)'"), env: [:])
        try await c.connect()
        let tools = await c.tools
        XCTAssertEqual(tools.map(\.name), ["t"])   // the server's own question with the same number isn't an answer
        let schema = try JSONSerialization.jsonObject(with: tools[0].inputSchemaJSON) as! [String: Any]
        XCTAssertNotNil((schema["properties"] as! [String: Any])["default"])
        let t0 = ProcessInfo.processInfo.systemUptime
        do { _ = try await c.call(tool: "t", arguments: ["quit": true]); XCTFail("should fail") } catch {}
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - t0, 5)
        let again = try await c.call(tool: "t", arguments: [:])
        XCTAssertEqual(again.text, "ok")
        await c.disconnect()
        do { _ = try await c.call(tool: "t", arguments: [:]); XCTFail("turned off") } catch {}
    }
}
