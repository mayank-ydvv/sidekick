import AppKit
import Darwin
import DropyCore

/// The person's animations: the `.json` files in
/// ~/Library/Application Support/Sidekick/Animations. The folder is watched, so a file
/// saved by the Animation Studio, a text editor or an AI agent is picked up at once.
/// Dropy also keeps a guide there (README.md, with AGENTS.md and CLAUDE.md pointing to
/// it for coding agents) and the built-in styles and examples under Examples/.
@MainActor
final class AnimationLibrary: ObservableObject {
    struct Entry: Identifiable, Equatable {
        /// The file name without ".json"; what the preference and the commands use.
        let id: String
        let url: URL
        var result: AnimationReadResult
        var modified: Date
        fileprivate let snapshot: FileSnapshot
        var contents: Data? { snapshot.contents }

        var animation: DropyAnimation? { result.animation }
        var name: String { result.animation?.name ?? id }
    }

    /// Which animation the overlay uses, and why when it is not the one chosen.
    struct Choice: Equatable {
        var animation: DropyAnimation
        /// Set when the chosen file could not be used.
        var problem: String?
    }

    /// `SIDEKICK_NOTCH_ANIMATIONS_FOLDER` points the app and its commands elsewhere (checks use a
    /// throwaway folder, never the person's).
    static let defaultFolder: URL = ProcessInfo.processInfo.environment["SIDEKICK_NOTCH_ANIMATIONS_FOLDER"]
        .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekick", isDirectory: true)
            .appendingPathComponent("Animations", isDirectory: true)

    let folder: URL
    var examplesFolder: URL { folder.appendingPathComponent("Examples", isDirectory: true) }
    @Published private(set) var entries: [Entry] = []
    /// Called after the files change (not for the initial scan).
    var onChange: (() -> Void)?
    private var watcher: AnimationFolderWatcher?
    private var scanTask: Task<Void, Never>?
    var isWatching: Bool { watcher != nil }

    init(folder: URL = AnimationLibrary.defaultFolder) {
        self.folder = folder
    }

    deinit { scanTask?.cancel() }

    /// How to run Dropy's animation commands from a terminal. It goes into the guide
    /// agents run commands from, so the path is single-quoted (a folder named with
    /// `$(…)` must not run anything), and a path that could break out of the guide's
    /// text is not written at all.
    static var command: String {
        guard let path = Bundle.main.executablePath, AnimationText.canEmbed(path: path) else {
            return AnimationGuide.genericCommand
        }
        return "\(AnimationText.shellQuoted(path)) animation"
    }

    /// The folder as the guide and prompts show it (the default location when the real
    /// path could break out of the text).
    var shownFolder: String {
        let path = folder.path
        return AnimationText.canEmbed(path: path) ? path : AnimationGuide.genericFolder
    }

    /// An animation file's path for a command in a prompt, single-quoted.
    func quotedPath(for id: String) -> String {
        let filename = entry(id)?.url.lastPathComponent ?? "\(id).json"
        return AnimationText.shellQuoted("\(shownFolder)/\(filename)")
    }

    fileprivate enum FileSnapshot: Equatable {
        case readable(Data)
        case oversized(Int)
        case unreadable

        var contents: Data? {
            guard case .readable(let data) = self else { return nil }
            return data
        }

        @MainActor func result(at url: URL) -> AnimationReadResult {
            let message: String
            switch self {
            case .readable(let data):
                return AnimationFile.read(data, fallbackName: AnimationLibrary.title(for: url.deletingPathExtension().lastPathComponent))
            case .oversized(let size):
                message = "The file is at least \(size) bytes; an animation file may be at most \(AnimationFile.maximumSize) bytes."
            case .unreadable:
                message = "The file could not be read."
            }
            return AnimationReadResult(animation: nil, issues: [AnimationIssue(.error, "", message)])
        }
    }

    static func read(_ url: URL) -> AnimationReadResult {
        snapshot(at: url).result(at: url)
    }

    /// A file's contents, or nil when it cannot be read or is too big to be an animation.
    static func data(at url: URL) -> Data? {
        snapshot(at: url).contents
    }

    private static func snapshot(at url: URL) -> FileSnapshot {
        // Inspect the opened target, not metadata for a symlink or an earlier
        // version of the file. Nonblocking open also refuses to wait on a FIFO.
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        guard info.st_size <= AnimationFile.maximumSize else { return .oversized(Int(info.st_size)) }
        var data = Data()
        do {
            // The file can grow after fstat. Read at most one byte past the limit
            // and handle short reads without ever allocating an unbounded buffer.
            while let chunk = try handle.read(upToCount: AnimationFile.maximumSize + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= AnimationFile.maximumSize else { return .oversized(data.count) }
            }
            return .readable(data)
        } catch { return .unreadable }
    }

    /// A terminal watch compares bounded content snapshots as well as save times.
    /// This catches timestamp-preserving edits while retaining replay-on-save for
    /// unchanged content. Missing files produce one diagnostic until recreated.
    @MainActor struct FileChanges {
        private var previous: FileSnapshot?
        private var previousModification: Date?

        mutating func poll(_ url: URL) -> AnimationReadResult? {
            let snapshot = AnimationLibrary.snapshot(at: url)
            // URL resource values may be cached on a reused URL. Fetch fresh
            // filesystem attributes so repeated polls observe ordinary saves too.
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            guard snapshot != previous || modified != previousModification else { return nil }
            previous = snapshot
            previousModification = modified
            return snapshot.result(at: url)
        }
    }

    /// Whether a file name can be listed and used as an animation's name in commands.
    static func isUsable(id: String) -> Bool {
        id.count <= 100 && AnimationText.canEmbed(path: id) && !id.contains("/")
    }

    // MARK: Starting

    /// Creates the folder and its guide, reads the animations and starts watching.
    func start() {
        guard watcher == nil else { return }
        prepareFolder()
        scan(notify: false)
        watch()
    }

    func stop() {
        watcher = nil
        scanTask?.cancel()
        scanTask = nil
    }

    /// The folder, the guide for people and agents, and the examples, written only when
    /// they differ. A README, AGENTS.md or CLAUDE.md the person wrote themselves (one
    /// without Dropy's marker) is left alone.
    func prepareFolder() {
        let manager = FileManager.default
        try? manager.createDirectory(at: examplesFolder, withIntermediateDirectories: true)
        writeIfChanged(AnimationGuide.readme(folder: shownFolder, command: Self.command), to: folder.appendingPathComponent("README.md"))
        for name in ["AGENTS.md", "CLAUDE.md"] {
            writeIfChanged(AnimationGuide.agentPointer, to: folder.appendingPathComponent(name))
        }
        for (id, animation) in Self.examples {
            let url = examplesFolder.appendingPathComponent("\(id).json")
            let data = AnimationFile.data(for: animation)
            if Self.data(at: url) != data { try? data.write(to: url, options: .atomic) }
        }
    }

    private func writeIfChanged(_ text: String, to url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            // An unreadable, oversized or non-UTF-8 document is still the person's
            // file. Check ownership with a bounded read before replacing anything.
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            let marker = Data(AnimationGuide.generatedMarker.utf8)
            guard (try? handle.read(upToCount: marker.count)) == marker else { return }
        }
        let data = Data(text.utf8)
        guard Self.data(at: url) != data else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// The built-in styles and the gallery, as written to Examples/.
    static var examples: [(id: String, animation: DropyAnimation)] {
        MotionStyle.allCases.map { ($0.rawValue, $0.animation) } + DropyAnimation.gallery
    }

    // MARK: Reading

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    /// Reads every animation file in the folder (not the examples).
    func scan(notify: Bool = true) {
        let manager = FileManager.default
        // Deleted while Dropy runs: put the folder and its guide back.
        if !manager.fileExists(atPath: folder.path) { prepareFolder() }
        let urls = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles])) ?? []
        var next: [Entry] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            let id = url.deletingPathExtension().lastPathComponent
            // A name with control characters or backticks could restyle a terminal or
            // smuggle text into what an agent reads; such files are not listed.
            guard Self.isUsable(id: id) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let snapshot = Self.snapshot(at: url)
            // File copies and external editors can preserve modification dates.
            // Reuse parsing only when the bytes or the read failure are unchanged.
            let result: AnimationReadResult
            if let old = entry(id), old.url == url, old.snapshot == snapshot {
                result = old.result
            } else {
                result = snapshot.result(at: url)
            }
            next.append(Entry(id: id, url: url, result: result, modified: modified, snapshot: snapshot))
        }
        next.sort {
            let byName = $0.name.localizedStandardCompare($1.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            // Copies often retain their display name. Directory enumeration has
            // no stable order; use file identity to keep equal-name rows in place.
            if $0.id != $1.id { return $0.id < $1.id }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
        guard next != entries else { return }
        entries = next
        if notify { onChange?() }
    }

    /// Which animation to use for `preferences`: the chosen file when it can be used,
    /// otherwise the chosen built-in style, with the reason.
    func choice(for preferences: DropyPreferences) -> Choice {
        let style = preferences.motionStyle.animation
        guard let id = preferences.customAnimation else { return Choice(animation: style) }
        guard let entry = entry(id) else {
            return Choice(animation: style, problem: "“\(id).json” is no longer in the animations folder. Using \(style.name).")
        }
        guard let animation = entry.animation else {
            let first = entry.result.errors.first.map { $0.path.isEmpty ? $0.message : "\($0.path): \($0.message)" } ?? ""
            return Choice(animation: style, problem: "“\(entry.name)” has a problem, so \(style.name) is used until it is fixed. \(first)")
        }
        return Choice(animation: animation)
    }

    /// Activation preserves an explicit JSON filename, including one whose stem
    /// matches a built-in style. The command and notification receiver share it.
    enum Activation: Equatable {
        case builtIn(MotionStyle)
        case custom(String)

        var target: String {
            switch self {
            case .builtIn(let style): style.rawValue
            case .custom(let id): id + ".json"
            }
        }

        func apply(to preferences: inout DropyPreferences) {
            switch self {
            case .builtIn(let style):
                preferences.motionStyle = style
                preferences.customAnimation = nil
            case .custom(let id): preferences.customAnimation = id
            }
        }
    }

    func activation(for target: String) -> Activation? {
        guard !target.contains("/"), !target.hasPrefix("~") else { return nil }
        let explicitFile = target.lowercased().hasSuffix(".json")
        if !explicitFile, let style = MotionStyle(rawValue: target.lowercased()) { return .builtIn(style) }
        let id = explicitFile ? String(target.dropLast(5)) : target
        guard entry(id)?.animation != nil else { return nil }
        return .custom(id)
    }

    // MARK: Writing

    /// Creates `<id>.json` and reads the folder again. All callers add a new file;
    /// existing files must survive name collisions or another writer winning a race.
    @discardableResult
    func save(_ animation: DropyAnimation, as id: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(id).json")
        try AnimationFile.data(for: animation).write(to: url, options: .withoutOverwriting)
        scan()
        return url
    }

    /// A file name for `name` that is not taken yet: "Springy Drop" → "springy-drop",
    /// then "springy-drop-2"…
    func freeID(for name: String) -> String {
        // The catalog can be stale, and it accepts every case of the JSON
        // extension. Reserve those IDs even on a case-sensitive volume.
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let occupiedIDs = Set(urls.filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent })
        func isOccupied(_ id: String) -> Bool {
            if occupiedIDs.contains(id) { return true }
            // Let the filesystem match case aliases and count dangling symlinks
            // without following them.
            var info = stat()
            let path = folder.appendingPathComponent("\(id).json").path
            return lstat(path, &info) == 0
        }

        let base = Self.slug(name)
        var id = base
        var number = 2
        while isOccupied(id) {
            id = "\(base)-\(number)"
            number += 1
        }
        return id
    }

    /// Moves the file to the Trash, so a mistake can be undone in Finder.
    func delete(_ id: String) {
        guard let entry = entry(id) else { return }
        try? FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
        scan()
    }

    static func slug(_ name: String) -> String {
        let lowered = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var slug = ""
        for character in lowered {
            if character.isLetter || character.isNumber { slug.append(character) } else if !slug.hasSuffix("-") { slug.append("-") }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "animation" : String(slug.prefix(60))
    }

    /// "springy-drop" → "Springy Drop", for files without a name.
    static func title(for id: String) -> String {
        id.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: Watching

    private func watch() {
        guard watcher == nil else { return }
        watcher = AnimationFolderWatcher(folder: folder) { [weak self] in
            self?.scheduleScan()
        }
        if watcher == nil {
            NSLog("notch apps: animations: cannot watch %@", folder.path)
        }
    }

    /// Editors often save in several steps; read once they are done.
    private func scheduleScan() {
        guard watcher != nil, scanTask == nil else { return }
        scanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.watcher != nil else { return }
            self.scanTask = nil
            self.scan()
        }
    }
}
