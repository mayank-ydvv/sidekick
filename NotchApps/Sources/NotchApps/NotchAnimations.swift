import AppKit
import DropyCore
import SwiftUI

/// How the window opens and closes: three built-in styles, or animations you make yourself in the Animation Studio.
/// Each is a small file in Application Support/Sidekick/Animations, picked up the moment it's saved.
///
/// Sidekick keeps which one is chosen, as a short text: "balanced", or "my-animation.json" for a file.
@MainActor
public final class NotchAnimations: ObservableObject {
    public struct Item: Identifiable, Equatable {
        public let id: String
        public let name: String
        public let detail: String
        /// The file can't be used; `detail` says why.
        public let broken: Bool
        let motion: NotchMorph.Motion?
    }

    public nonisolated static let standard = "balanced"

    /// Your own animations.
    @Published public private(set) var mine: [Item] = []
    /// What is used right now.
    @Published public private(set) var current = MotionStyle.balanced.animation.name
    /// Why the chosen one isn't used.
    @Published public private(set) var problem: String?
    /// What the last action did, or why it couldn't.
    @Published public private(set) var message: String?
    @Published var replay = 0

    public let builtIn: [Item] = MotionStyle.allCases.map {
        Item(id: $0.rawValue, name: $0.title.lowercased(), detail: $0.summary, broken: false, motion: $0.animation.open)
    }
    public let examples: [Item] = DropyAnimation.gallery.map {
        Item(id: $0.id, name: $0.animation.name.lowercased(), detail: $0.animation.summary, broken: false, motion: $0.animation.open)
    }

    /// The choice changed here or from the command line; Sidekick saves it.
    public var onChoose: ((String) -> Void)?
    /// Closes the open app first; returns how long that takes.
    var makeRoom: (() -> TimeInterval)?
    /// The notch plays an animation / is done.
    public var onPlay: (() -> Void)?
    public var onPlayed: (() -> Void)?

    private let library = AnimationLibrary()
    private let demo = AnimationDemo()
    private lazy var studio = AnimationStudioController(library: library)
    private var target = NotchAnimations.standard
    private var running = false
    private var played: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    public init() {}

    /// Creates the folder when needed, reads the animations and watches for changes.
    public func start(_ target: String) {
        guard !running else { return choose(target) }
        running = true
        library.start()
        library.onChange = { [weak self] in self?.refresh() }
        studio.playOnNotch = { [weak self] animation, slowdown in self?.play(animation, slowdown: slowdown) ?? 0 }
        studio.use = { [weak self] id in self?.use(file: id) }
        studio.inUse = { [weak self] id in self?.isUsed(file: id) ?? false }
        listen()
        choose(target)
    }

    public func stop() {
        guard running else { return }
        running = false
        // A change made in the studio a moment ago is saved, not lost.
        studio.model?.saveNow()
        library.stop()
        demo.stop()
        // Stopped halfway: the notch still has to come back.
        if let played {
            played.cancel()
            self.played = nil
            onPlayed?()
        }
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers = []
    }

    // MARK: Choosing

    /// The settings changed (or start up): use this one.
    private func choose(_ target: String) {
        self.target = target
        refresh()
    }

    public func use(builtIn id: String) { pick(id) }
    public func use(file id: String) { pick(id + ".json") }

    private func pick(_ target: String) {
        choose(target)
        replay += 1
        onChoose?(target)
    }

    public func isUsed(builtIn id: String) -> Bool { target == id }
    public func isUsed(file id: String) -> Bool { target == id + ".json" && problem == nil }

    private var choice: AnimationLibrary.Choice {
        var p = DropyPreferences()
        Self.activation(target).apply(to: &p)
        return library.choice(for: p)
    }

    /// Unlike the library's own, this also accepts a file that is missing or broken, so the reason can be shown.
    static func activation(_ target: String) -> AnimationLibrary.Activation {
        if target.lowercased().hasSuffix(".json") { return .custom(String(target.dropLast(5))) }
        return .builtIn(MotionStyle(rawValue: target) ?? .balanced)
    }

    private func refresh() {
        let c = choice
        OverlayMotion.animation = c.animation
        current = c.animation.name
        problem = c.problem
        mine = library.entries.map { e in
            let error = e.result.errors.first.map { $0.path.isEmpty ? $0.message : "\($0.path): \($0.message)" }
            return Item(id: e.id, name: e.name, detail: error ?? (e.animation?.summary).flatMap { $0.isEmpty ? nil : $0 } ?? "\(e.id).json",
                        broken: error != nil, motion: e.animation?.open)
        }
    }

    // MARK: Playing

    /// Plays the one in use at the notch, with stand-in content.
    public func playCurrent() { _ = play(choice.animation) }
    public func play(example id: String) {
        if let a = DropyAnimation.gallery.first(where: { $0.id == id })?.animation { _ = play(a) }
    }
    public func play(file id: String) {
        if let a = library.entry(id)?.animation { _ = play(a) }
    }

    @discardableResult
    private func play(_ animation: DropyAnimation, slowdown: Double = 1) -> TimeInterval {
        guard let slowdown = AnimationPlayback.slowdown(slowdown) else { return 0 }
        let wait = makeRoom?() ?? 0
        let length = (animation.morph.open.duration + animation.morph.resize.duration + animation.morph.close.duration
                      + AnimationDemo.holdOpen + AnimationDemo.holdResized) * slowdown
        played?.cancel()
        played = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            self.onPlay?()
            self.demo.play(animation, slowdown: slowdown)
            try? await Task.sleep(for: .seconds(length))
            guard !Task.isCancelled else { return }
            self.played = nil
            self.onPlayed?()
        }
        return wait + length
    }

    // MARK: Making your own

    public func edit(_ id: String) { studio.open(id) }

    /// A new one that starts as the animation in use.
    public func new() {
        var a = choice.animation
        let id = library.freeID(for: "My Animation")
        a.name = AnimationLibrary.title(for: id)
        a.summary = ""
        a.author = ""
        save(a, as: id)
    }

    public func surprise() {
        var generator = SystemRandomNumberGenerator()
        let a = DropyAnimation.surprise(using: &generator)
        save(a, as: library.freeID(for: a.name))
    }

    /// Copies an example into your animations.
    public func add(example id: String) {
        guard let a = DropyAnimation.gallery.first(where: { $0.id == id })?.animation else { return }
        save(a, as: library.freeID(for: a.name))
    }

    public func duplicate(_ id: String) {
        guard var a = library.entry(id)?.animation else { return }
        a.name += " Copy"
        save(a, as: library.freeID(for: a.name))
    }

    private func save(_ animation: DropyAnimation, as id: String) {
        do {
            try library.save(animation, as: id)
            message = nil
            studio.open(id)
        } catch {
            message = "couldn't save it: \(error.localizedDescription)"
        }
    }

    /// Moves the file to the Trash.
    public func delete(_ id: String) {
        if target == id + ".json" { pick(Self.standard) }
        library.delete(id)
        message = "moved \(id).json to the trash"
    }

    // MARK: Sharing

    /// Adds the animation from a share code on the clipboard.
    public func pasteCode() {
        guard let text = NSPasteboard.general.string(forType: .string),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(AnimationFile.shareCodePrefix) else {
            message = "copy a share code first. it starts with “\(AnimationFile.shareCodePrefix)”"
            return
        }
        let result = AnimationFile.read(shareCode: text)
        guard let a = result.animation else {
            message = result.errors.first?.message ?? "that share code can't be read"
            return
        }
        save(a, as: library.freeID(for: a.name))
    }

    public func copyCode(_ id: String) {
        guard let a = library.entry(id)?.animation else { return }
        copy(AnimationFile.shareCode(for: a), "copied. anyone with sidekick or dropy can paste it")
    }

    /// Instructions for a coding agent, with the file format.
    public func copyPrompt() {
        copy(AnimationGuide.prompt(folder: library.shownFolder, command: AnimationLibrary.command),
             "copied. paste it into an ai chat and describe the feel you want")
    }

    public func copyCommand() {
        copy(AnimationLibrary.command + " help", "copied. paste it into terminal to see what it can do")
    }

    private func copy(_ text: String, _ done: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        message = done
    }

    public func showInFinder(_ id: String? = nil) {
        library.prepareFolder()
        NSWorkspace.shared.activateFileViewerSelecting([id.flatMap { library.entry($0)?.url } ?? library.folder.appendingPathComponent("README.md")])
    }

    // MARK: From a terminal

    /// `Sidekick animation <command>` runs the animation tools and returns the exit status; nil for a normal start.
    public static func runCommand(_ arguments: [String]) -> Int32? {
        guard arguments.count > 1, arguments[1] == "animation" else { return nil }
        return AnimationCommand.run(Array(arguments.dropFirst(2)))
    }

    /// Any program can send these, so they only play what they carry or pick from the animations that are here.
    private func listen() {
        func on(_ request: AnimationRemote.Request, _ act: @escaping @MainActor (String, String, Double) -> Void) {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(request.rawValue), object: nil, queue: .main) { note in
                guard let id = note.object as? String, let payload = note.userInfo?["payload"] as? String else { return }
                let slow = (note.userInfo?["slow"] as? NSNumber)?.doubleValue ?? 1
                MainActor.assumeIsolated { act(id, payload, slow) }
            })
        }
        on(.play) { [weak self] id, code, slow in
            guard let self else { return }
            guard AnimationPlayback.slowdown(slow) != nil else { return AnimationRemote.answer(id, "Slowdown must be a finite number.") }
            guard let a = AnimationFile.read(shareCode: code).animation else { return AnimationRemote.answer(id, "Sidekick could not read that animation.") }
            let seconds = self.play(a, slowdown: slow)
            AnimationRemote.answer(id, String(format: "Playing “%@” on the notch for %.1f s: it opens, resizes, then closes.", a.name, seconds))
        }
        on(.use) { [weak self] id, target, _ in
            guard let self else { return }
            self.library.scan()
            guard let activation = self.library.activation(for: target) else {
                return AnimationRemote.answer(id, "There is no usable animation called “\(AnimationText.clean(target, limit: 60))”.")
            }
            self.pick(activation.target)
            AnimationRemote.answer(id, self.problem ?? "Sidekick now uses “\(self.current)”.")
        }
    }

    // MARK: Views

    /// The studio for an example, without opening its window (for screenshots).
    public func studioForSnapshot() -> AnyView {
        let a = DropyAnimation.gallery[0].animation
        return AnyView(AnimationStudioView(model: AnimationStudioModel(library: library, fileID: "example", animation: a)).textCase(.lowercase))
    }

    fileprivate var stage: DropyAnimation { choice.animation }
}

/// The animation in use, playing on a small screen.
public struct NotchAnimationPreview: View {
    @ObservedObject var animations: NotchAnimations

    public init(_ animations: NotchAnimations) { self.animations = animations }

    public var body: some View {
        // Ends open, so at rest it shows the window and not an empty notch.
        AnimationStage(animation: animations.stage, request: animations.replay, parts: [.open, .resize, .close, .open])
            .onTapGesture { animations.replay += 1 }
    }
}

/// A small graph of how an animation opens.
public struct NotchAnimationCurve: View {
    let item: NotchAnimations.Item

    public init(_ item: NotchAnimations.Item) { self.item = item }

    public var body: some View {
        if let m = item.motion {
            MotionSparkline(motion: m)
        } else {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
