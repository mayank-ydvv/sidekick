import AppKit
import DropyCore

/// `Dropy animation <command>`: animation tools for the terminal and for AI coding
/// agents, run from the app's own binary before any app starts up. The running Dropy
/// is reached through distributed notifications (`AnimationRemote`).
@MainActor
enum AnimationCommand {
    static let usage = """
        Usage: \(AnimationLibrary.command) <command>

          check <file or name>                 Read an animation and list every problem, its timings and cost.
          render <file or name> [--out <png>]  Draw each motion as a filmstrip with its curves.
          play <file or name> [--slow <n>]     Play it on the notch of the running Dropy.
          watch <file or name> [--slow <n>]    Play it again every time the file is saved (Control-C stops).
          new <name> [--from <style, example or file>]
                                               Write a new animation into the animations folder.
          use <name>                           Make it the active animation (rapid, balanced, smooth are built in).
          list                                 The built-in styles, the examples and your animations.
          code <file or name>                  Print a one-line share code.
          import <code> [--name <name>]        Save the animation in a share code.
          docs                                 Print the format guide.

        Animations live in \(AnimationLibrary().shownFolder).
        """

    /// Runs the command in `arguments` (after "animation") and returns the exit status.
    static func run(_ arguments: [String]) -> Int32 {
        guard let command = arguments.first else { return fail(usage, status: 2) }
        let rest: AnimationCommandArguments
        do {
            rest = try AnimationCommandArguments(command: command, arguments: Array(arguments.dropFirst()))
        } catch {
            return fail(error.localizedDescription, status: 2)
        }
        let library = AnimationLibrary()
        library.prepareFolder()
        library.scan(notify: false)
        switch command {
        case "check": return check(rest, library)
        case "render": return render(rest, library)
        case "play": return play(rest, library)
        case "watch": return watch(rest, library)
        case "new": return new(rest, library)
        case "use": return use(rest, library)
        case "list": return list(library)
        case "code": return code(rest, library)
        case "import": return importCode(rest, library)
        case "docs":
            let generic = rest.options["--generic"] != nil
            print(generic ? AnimationGuide.readme(marker: AnimationGuide.repositoryMarker)
                          : AnimationGuide.readme(folder: library.shownFolder, command: AnimationLibrary.command), terminator: "")
            return 0
        case "help", "--help", "-h":
            print(usage)
            return 0
        default:
            return fail("Unknown command “\(command)”.\n\n\(usage)", status: 2)
        }
    }

    // MARK: Commands

    private static func check(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let target = arguments.positionals.first else { return fail("Which animation? \(AnimationLibrary.command) check <file or name>", status: 2) }
        guard let found = resolve(target, library) else { return notFound(target, library) }
        let result = found.result
        let errors = result.errors.count
        let warnings = result.warnings.count
        let verdict = errors > 0 ? "cannot be used (\(count(errors, "error")))"
            : warnings > 0 ? "valid, with \(count(warnings, "warning"))" : "valid"
        print("\(found.label): \(verdict)")
        for issue in result.issues {
            print("  \(issue.severity.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))\(issue.path.isEmpty ? "" : issue.path + ": ")\(issue.message)")
        }
        if let animation = result.animation { print(summary(of: animation)) }
        return errors > 0 ? 1 : 0
    }

    private static func render(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let target = arguments.positionals.first else {
            return fail("Which animation? \(AnimationLibrary.command) render <file or name> [--out <png>]", status: 2)
        }
        guard let found = resolve(target, library) else { return notFound(target, library) }
        guard let animation = found.result.animation else {
            return fail("\(found.label) has errors; run `\(AnimationLibrary.command) check \(target)` first.")
        }
        let out = option("--out", in: arguments).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("dropy-\(AnimationLibrary.slug(animation.name)).png")
        guard let png = AnimationFilmstrip.png(for: animation) else { return fail("Could not draw the animation.") }
        do {
            try png.write(to: out, options: .atomic)
        } catch {
            return fail("Could not write \(out.path): \(error.localizedDescription)")
        }
        print(out.path)
        return 0
    }

    private static func playbackSlowdown(_ arguments: AnimationCommandArguments) -> Double? {
        guard arguments.options["--slow"] != nil else { return 1 }
        guard let raw = option("--slow", in: arguments), let value = Double(raw) else { return nil }
        return AnimationPlayback.slowdown(value)
    }

    private static func play(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let target = arguments.positionals.first else {
            return fail("Which animation? \(AnimationLibrary.command) play <file or name> [--slow <n>]", status: 2)
        }
        guard let found = resolve(target, library) else { return notFound(target, library) }
        guard let animation = found.result.animation else {
            return fail("\(found.label) has errors; run `\(AnimationLibrary.command) check \(target)` first.")
        }
        guard let slow = playbackSlowdown(arguments) else {
            return fail("--slow requires a finite number.", status: 2)
        }
        guard AnimationRemote.dropyIsRunning else { return fail("Dropy isn't running. Open it, then try again.") }
        let reply = AnimationRemote.send(.play, payload: AnimationFile.shareCode(for: animation), slow: slow)
        guard let reply else { return fail("Dropy didn't answer. Is it this copy of Dropy that's running?") }
        print(reply)
        return 0
    }

    /// Plays the animation, then again each time its file changes, listing its problems.
    private static func watch(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let target = arguments.positionals.first else {
            return fail("Which file? \(AnimationLibrary.command) watch <file or name> [--slow <n>]", status: 2)
        }
        let expanded = URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
        let url = FileManager.default.fileExists(atPath: expanded.path) ? expanded
            : isPath(target) ? nil : library.entry(libraryID(for: target))?.url
        guard let url else { return notFound(target, library) }
        guard let slow = playbackSlowdown(arguments) else {
            return fail("--slow requires a finite number.", status: 2)
        }
        guard AnimationRemote.dropyIsRunning else { return fail("Dropy isn't running. Open it, then try again.") }
        // Line by line, so a person or an agent reading the output sees each play at once.
        setvbuf(stdout, nil, _IOLBF, 0)
        print("Watching \(AnimationText.clean(url.lastPathComponent, limit: 100)). Save it to play it on the notch; Control-C stops.")
        var changes = AnimationLibrary.FileChanges()
        while true {
            if let result = changes.poll(url) {
                let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
                for issue in result.issues {
                    print("  \(issue.severity.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))\(issue.path.isEmpty ? "" : issue.path + ": ")\(issue.message)")
                }
                if let animation = result.animation {
                    let reply = AnimationRemote.send(.play, payload: AnimationFile.shareCode(for: animation), slow: slow)
                    print("\(time)  \(reply ?? "Dropy didn't answer.")")
                } else {
                    print("\(time)  Not played: fix the errors above and save again.")
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
    }

    private static func new(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        let name = arguments.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return fail("Name it: \(AnimationLibrary.command) new <name> [--from <style, example or file>]", status: 2)
        }
        var animation = MotionStyle.balanced.animation
        if let from = option("--from", in: arguments) {
            guard let found = resolve(from, library) else { return notFound(from, library) }
            guard let base = found.result.animation else { return fail("\(found.label) has errors; pick another to start from.") }
            animation = base
        }
        let id = AnimationLibrary.slug(name)
        guard library.entry(id) == nil else {
            return fail("\(id).json already exists in \(library.folder.path). Pick another name, or edit that file.")
        }
        animation.name = name.contains(" ") || name != name.lowercased() ? name : AnimationLibrary.title(for: id)
        animation.summary = ""
        animation.author = ""
        do {
            print(try library.save(animation, as: id).path)
            return 0
        } catch {
            return fail("Could not write the file: \(error.localizedDescription)")
        }
    }

    private static func use(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let target = arguments.positionals.first else { return fail("Which animation? \(AnimationLibrary.command) use <name>", status: 2) }
        guard !isPath(target) else {
            return fail("Use an animation name from the animations folder, rather than a file path.", status: 2)
        }
        guard let activation = library.activation(for: target) else {
            return fail("There is no usable animation called “\(AnimationText.clean(target, limit: 100))” in \(library.folder.path). Run `\(AnimationLibrary.command) check \(AnimationText.shellQuoted(target))` for details.")
        }
        if AnimationRemote.dropyIsRunning {
            guard let reply = AnimationRemote.send(.use, payload: activation.target) else {
                return fail("Dropy didn't answer. Is it this copy of Dropy that's running?")
            }
            print(reply)
        } else {
            // Not running: change the saved preferences directly.
            let store = PreferenceStore()
            store.update { activation.apply(to: &$0) }
            let name = library.choice(for: store.value).animation.name
            print("Dropy will use \(name) when it starts.")
        }
        return 0
    }

    private static func list(_ library: AnimationLibrary) -> Int32 {
        print("Built in:")
        for style in MotionStyle.allCases { print("  \(style.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0))\(style.summary)") }
        print("\nExamples (start from one with --from <name>):")
        for (id, animation) in DropyAnimation.gallery { print("  \(id.padding(toLength: 16, withPad: " ", startingAt: 0))\(animation.summary)") }
        print("\nYours, in \((library.folder.path as NSString).abbreviatingWithTildeInPath):")
        if library.entries.isEmpty { print("  None yet. \(AnimationLibrary.command) new <name> makes one.") }
        for entry in library.entries {
            let state = entry.result.errors.isEmpty
                ? (entry.result.warnings.isEmpty ? "ok" : count(entry.result.warnings.count, "warning")) : "has errors"
            print("  \(entry.id.padding(toLength: 16, withPad: " ", startingAt: 0))\(entry.name) (\(state))")
        }
        return 0
    }

    private static func code(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let target = arguments.positionals.first else { return fail("Which animation? \(AnimationLibrary.command) code <file or name>", status: 2) }
        guard let found = resolve(target, library) else { return notFound(target, library) }
        guard let animation = found.result.animation else { return fail("\(found.label) has errors; fix them first.") }
        print(AnimationFile.shareCode(for: animation))
        return 0
    }

    private static func importCode(_ arguments: AnimationCommandArguments, _ library: AnimationLibrary) -> Int32 {
        guard let code = arguments.positionals.first(where: { $0.hasPrefix(AnimationFile.shareCodePrefix) }) else {
            return fail("Paste the code: \(AnimationLibrary.command) import \(AnimationFile.shareCodePrefix)… [--name <name>]", status: 2)
        }
        let name = option("--name", in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if name?.isEmpty == true { return fail("--name requires a nonblank animation name.", status: 2) }
        let result = AnimationFile.read(shareCode: code)
        guard var animation = result.animation else {
            return fail(result.errors.map(\.message).joined(separator: "\n"))
        }
        if let name { animation.name = name }
        let id = library.freeID(for: animation.name)
        do {
            print(try library.save(animation, as: id).path)
            return 0
        } catch {
            return fail("Could not write the file: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    private struct Found {
        let label: String
        let result: AnimationReadResult
    }

    /// A file path, a name in the animations folder, a built-in style or an example.
    private static func resolve(_ target: String, _ library: AnimationLibrary) -> Found? {
        let expanded = (target as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        if FileManager.default.fileExists(atPath: url.path) {
            return Found(label: AnimationText.clean(url.lastPathComponent, limit: 100), result: AnimationLibrary.read(url))
        }
        // A path identifies exactly that file. Never turn a missing path into
        // a same-named library entry or built-in animation.
        guard !isPath(target) else { return nil }
        let id = libraryID(for: target)
        if let entry = library.entry(id) { return Found(label: entry.url.lastPathComponent, result: entry.result) }
        guard !target.lowercased().hasSuffix(".json") else { return nil }
        if let style = MotionStyle(rawValue: id.lowercased()) {
            return Found(label: style.title, result: AnimationReadResult(animation: style.animation, issues: []))
        }
        if let example = DropyAnimation.gallery.first(where: { $0.id == id.lowercased() }) {
            return Found(label: example.animation.name, result: AnimationReadResult(animation: example.animation, issues: []))
        }
        return nil
    }

    /// A catalog ID can contain dots. Only strip the optional JSON extension.
    private static func libraryID(for target: String) -> String {
        target.lowercased().hasSuffix(".json") ? String(target.dropLast(5)) : target
    }

    private static func isPath(_ target: String) -> Bool {
        target.contains("/") || target.hasPrefix("~")
    }

    private static func notFound(_ target: String, _ library: AnimationLibrary) -> Int32 {
        fail("No animation called “\(target)”: not a file, nor a name in \((library.folder.path as NSString).abbreviatingWithTildeInPath), a built-in style or an example. See `\(AnimationLibrary.command) list`.")
    }

    static func summary(of animation: DropyAnimation) -> String {
        var lines: [String] = []
        for part in DropyAnimation.Part.allCases {
            let motion = animation[part]
            let extent = motion.extent
            var notes: [String] = []
            if extent.upperBound > 1.002 { notes.append("overshoots \(Int(((extent.upperBound - 1) * 100).rounded())) %") }
            if extent.lowerBound < -0.002 { notes.append("pulls back \(Int((-extent.lowerBound * 100).rounded())) %") }
            if part == .close { notes.append("forward-only") }
            let duration = String(format: "%.2f s", motion.duration)
            lines.append("  \(part.title.padding(toLength: 8, withPad: " ", startingAt: 0))\(duration)\(notes.isEmpty ? "" : "  (\(notes.joined(separator: ", ")))")")
        }
        let content = animation.content
        lines.append(String(format: "  Content  appears %.2f s in, takes %.2f s, leaves in %.2f s", content.revealDelay,
                            content.revealDuration, content.hideDuration))
        let cost = animation.cost
        lines.append("  Cost     \(cost.level.title): \(cost.reason)")
        return lines.joined(separator: "\n")
    }

    private static func option(_ name: String, in arguments: AnimationCommandArguments) -> String? {
        arguments.options[name]
    }

    private static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }

    private static func fail(_ message: String, status: Int32 = 1) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return status
    }
}

/// The running Dropy and the command line talk through distributed notifications: a
/// request carries an id, and the app answers on the reply name with the same id.
enum AnimationRemote {
    enum Request: String {
        case play = "com.mayankyadav.sidekick.animation.play"
        case use = "com.mayankyadav.sidekick.animation.use"
    }

    static let reply = Notification.Name("com.mayankyadav.sidekick.animation.reply")

    @MainActor
    static var dropyIsRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.mayankyadav.sidekick")
            .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
    }

    /// Sends a request and waits up to three seconds for the answer.
    @MainActor
    static func send(_ request: Request, payload: String, slow: Double = 1) -> String? {
        final class Answer: @unchecked Sendable { var text: String? }
        let id = UUID().uuidString
        let center = DistributedNotificationCenter.default()
        let answer = Answer()
        let observer = center.addObserver(forName: reply, object: id, queue: .main) { note in
            answer.text = note.userInfo?["message"] as? String ?? "Done."
        }
        center.postNotificationName(Notification.Name(request.rawValue), object: id,
                                    userInfo: ["payload": payload, "slow": slow], deliverImmediately: true)
        let deadline = Date().addingTimeInterval(3)
        while answer.text == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        center.removeObserver(observer)
        return answer.text
    }

    /// Answers a request (in the app).
    static func answer(_ id: String, _ message: String) {
        DistributedNotificationCenter.default().postNotificationName(reply, object: id, userInfo: ["message": message],
                                                                     deliverImmediately: true)
    }
}
