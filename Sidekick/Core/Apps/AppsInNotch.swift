import AppKit
import Carbon.HIToolbox
import NotchApps

/// Settings → apps in the notch.
struct AppsInNotchSettings: Codable, Equatable {
    /// Off until you turn it on: while off, no keys are taken and nothing runs.
    var on = false
    var chord = KeyChord(keyCode: kVK_Space, modifiers: [.option])
    /// Bundle ids; the first nine have number keys.
    var favorites: [String] = []
    /// The shortcut brings back the app you used last instead of the list of windows. Off, an app you put back is out
    /// of the notch until you pick it again. (0.21.0 saved this as "opensLastApp", on unless you changed it; that value
    /// isn't read, so everyone starts with the list.)
    var reopensLastApp = false
    var size: NotchAppsOptions.Size = .medium
    var closing: NotchAppsOptions.Closing = .clickOutside
    /// Also opens windows that are on another desktop, through a hidden screen.
    var otherDesktops = true
    /// Favorites wait on the hidden screen between openings.
    var keepsReady = false
    /// Apps can be used over a full-screen one.
    var overFullScreen = true
    /// How it opens: a built-in style, or "name.json" for one of your own.
    var animation = NotchAnimations.standard

    init() {}

    /// Missing or unknown values keep their defaults, like the rest of the settings.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .on) { on = v }
        if let v = try? c.decodeIfPresent(KeyChord.self, forKey: .chord) { chord = v }
        if let v = try? c.decodeIfPresent([String].self, forKey: .favorites) { favorites = v }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .reopensLastApp) { reopensLastApp = v }
        if let v = try? c.decodeIfPresent(NotchAppsOptions.Size.self, forKey: .size) { size = v }
        if let v = try? c.decodeIfPresent(NotchAppsOptions.Closing.self, forKey: .closing) { closing = v }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .otherDesktops) { otherDesktops = v }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .keepsReady) { keepsReady = v }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .overFullScreen) { overFullScreen = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .animation), !v.isEmpty { animation = v }
    }

    // MARK: Keys

    /// ⌃⌘1…9. Not ⌃⌥: holding that is push to talk, so a slow ⌃⌥1 would start listening.
    static let favoriteModifiers: ModifierSet = [.control, .command]
    static let numberKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                             kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    enum Action: Equatable { case toggle, favorite(String) }

    /// What a key does. The main shortcut wins if someone picks a number key for it.
    func action(for pressed: KeyChord) -> Action? {
        guard on else { return nil }
        if pressed == chord { return .toggle }
        guard pressed.modifiers == Self.favoriteModifiers, let i = Self.numberKeys.firstIndex(of: pressed.keyCode),
              favorites.indices.contains(i) else { return nil }
        return .favorite(favorites[i])
    }

    /// Every key this takes from other apps.
    var chords: Set<KeyChord> {
        guard on else { return [] }
        let numbers = Self.numberKeys.prefix(favorites.count).map { KeyChord(keyCode: $0, modifiers: Self.favoriteModifiers) }
        return Set(numbers + [chord])
    }

    /// Why a key can't be the main shortcut (nil = fine).
    func chordProblem(_ c: KeyChord, home: KeyChord, commands: [AICommand]) -> String? {
        if let p = HotkeyValidator.chordProblem(c) { return p }
        if c == home { return "already opens the notch chat" }
        if let other = commands.first(where: { $0.chord == c }) { return "already used for \(other.name)" }
        if c.modifiers == Self.favoriteModifiers, Self.numberKeys.contains(c.keyCode) { return "⌃⌘ and a number opens a favorite" }
        return nil
    }

    var options: NotchAppsOptions {
        NotchAppsOptions(favorites: favorites, opensLastApp: reopensLastApp, size: size, closing: closing,
                         otherDesktops: otherDesktops, keepsReady: keepsReady, overFullScreen: overFullScreen,
                         favoriteKeys: Self.favoriteModifiers.symbols)
    }
}

/// Joins the NotchApps module to Sidekick: starts it when it's switched on, passes the keys and voice commands on,
/// and tells the notch when to step aside.
@MainActor
final class AppsInNotch {
    static let name = "apps in the notch"

    private let settings: AppSettings
    private var engine: NotchApps?
    /// An app opened in the notch, or it closed again.
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?

    init(settings: AppSettings) { self.settings = settings }

    let animations = NotchAnimations()

    var isOpen: Bool { engine?.isOpen ?? false }
    var windowsWaiting: Int { engine?.windowsWaiting ?? 0 }

    /// Starts, updates or stops the module to match the settings. It also starts when a crash left a window away
    /// from its place, whatever the switch says.
    func sync() {
        let s = settings.data.apps
        if s.on {
            if let engine, !engine.needsRestart(for: s.options) {
                engine.apply(s.options)
                animations.start(s.animation)
            } else { stop(); start() }
        } else {
            stop()
        }
    }

    func launch() {
        if settings.data.apps.on || NotchApps.hasWindowsToPutBack { start() }
    }

    private func start(_ options: NotchAppsOptions? = nil) {
        guard engine == nil else { return }
        let e = NotchApps(options: options ?? settings.data.apps.options)
        e.onOpen = { [weak self] in self?.onOpen?() }
        e.onClose = { [weak self] in self?.onClose?() }
        engine = e
        e.connect(animations)
        animations.onChoose = { [weak self] in self?.settings.data.apps.animation = $0 }
        animations.onPlay = { [weak self] in self?.onOpen?() }
        animations.onPlayed = { [weak self] in if self?.isOpen != true { self?.onClose?() } }
        if settings.data.apps.on { animations.start(settings.data.apps.animation) }
        e.start()
    }

    /// Puts every window back. Called when Sidekick quits.
    func stop() {
        animations.stop()
        engine?.stop()
        engine = nil
    }

    func handle(_ chord: KeyChord) -> Bool {
        guard let action = settings.data.apps.action(for: chord) else { return false }
        start()
        Log.hotkeys.info("apps in the notch: \(chord.symbols, privacy: .public)")
        switch action {
        case .toggle: engine?.toggle()
        case .favorite(let id): engine?.open(id)
        }
        return true
    }

    func toggle() { start(); engine?.toggle() }
    func close() { engine?.close() }
    func putWindowsBack() { start(); engine?.putWindowsBack() }

    /// "open whatsapp in the notch". Returns what to say.
    func open(_ bundleID: String, name: String) -> String {
        guard settings.data.apps.on else { return "turn on apps in the notch in settings first" }
        guard NotchApps.canMoveWindows else { return "i need accessibility permission to move windows" }
        start()
        engine?.show(bundleID)
        return "opening \(name.lowercased()) in the notch"
    }

    /// Probes open a test app without touching the switch in settings.
    func probe(options: NotchAppsOptions) {
        stop()
        start(options)
    }

    func openForProbe(_ bundleID: String) { start(); engine?.open(bundleID) }

    var hiddenScreenForProbe: (ready: Bool, occupied: Bool) { engine?.hiddenScreenForProbe ?? (false, false) }

    var liveForProbe: CGRect? { engine?.liveForProbe }
    var stateForProbe: (state: String, windowID: UInt32?, panel: CGRect?)? { engine?.stateForProbe }
}
