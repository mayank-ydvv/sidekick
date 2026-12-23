import AppKit
import DropyCore

/// What people can change about apps in the notch. Sidekick owns these values; the module only reads them.
public struct NotchAppsOptions: Equatable, Sendable {
    public enum Size: String, Codable, CaseIterable, Sendable { case small, medium, large, window }
    public enum Closing: String, Codable, CaseIterable, Sendable { case clickOutside, pointerLeaves, onlyMe }

    /// Bundle ids, in the order of their number keys.
    public var favorites: [String]
    /// The main shortcut opens the app used last; off shows the list of windows.
    public var opensLastApp: Bool
    public var size: Size
    public var closing: Closing
    /// How the number keys look in the window menu ("⌃⌘").
    public var favoriteKeys: String

    public init(favorites: [String] = [], opensLastApp: Bool = true, size: Size = .medium,
                closing: Closing = .clickOutside, favoriteKeys: String = "⌃⌘") {
        self.favorites = favorites
        self.opensLastApp = opensLastApp
        self.size = size
        self.closing = closing
        self.favoriteKeys = favoriteKeys
    }

    func apply(to value: inout DropyPreferences) {
        value.favorites = favorites.map { FavoriteApp(bundleIdentifier: $0) }
        value.pinnedBundleIdentifier = nil
        value.openBehavior = opensLastApp ? .lastUsed : .picker
        value.sizePreset = switch size {
        case .small: .compact
        case .medium: .medium
        case .large: .wide
        case .window: .nativeSize
        }
        value.dismissBehavior = switch closing {
        case .clickOutside: .clickOutside
        case .pointerLeaves: .pointerLeave
        case .onlyMe: .manual
        }
        value.favoriteShortcutsEnabled = true
        // Only the notch, and never the person's Dock.
        value.position = .notch
        value.hidesDock = false
    }
}

/// Apps in the notch: brings another app's real window under the notch and puts it back when it closes.
///
/// This is the module's only door. It does what Dropy's app delegate did for Dropy: it builds the parts, connects
/// them, and takes them down in the right order. Every move of a window is written to disk first, so a window left
/// under the notch by a crash goes home the next time this starts.
@MainActor
public final class NotchApps {
    private let preferences: PreferenceStore
    private let journal: PlacementJournal
    private let recovery: PlacementRecovery
    private let videoActivity = VideoActivity()
    private let overlay: OverlayController
    private var running = false

    /// The overlay opened / started closing.
    public var onOpen: (() -> Void)?
    public var onClose: (() -> Void)?

    public init(options: NotchAppsOptions) {
        preferences = PreferenceStore()
        preferences.update { options.apply(to: &$0) }
        journal = PlacementJournal()
        recovery = PlacementRecovery(journal: journal)
        overlay = OverlayController(preferences: preferences, journal: journal, stage: nil)
        overlay.videoActivity = videoActivity
        overlay.favoriteKeys = options.favoriteKeys
        overlay.onOpen = { [weak self] in self?.onOpen?() }
        overlay.onClose = { [weak self] in self?.onClose?() }
        overlay.onDeferredRestore = { [weak self] in self?.recovery.requestRecovery(for: $0) }
        recovery.onSettled = { [weak self] _ in self?.overlay.journalChanged() }
    }

    /// A window is still away from its place (after a crash, or because its app was busy), so this should be
    /// started even when the feature is switched off.
    public static var hasWindowsToPutBack: Bool {
        FileManager.default.fileExists(atPath: PlacementJournal.defaultURL.path)
    }

    /// Forgets which windows were opened before ("delete all data").
    public static func forgetHistory() { UserDefaults.standard.removeObject(forKey: PreferenceStore.key) }

    /// Puts back what an earlier run left behind, then keeps watching for it to become possible.
    public func start() {
        guard !running else { return }
        running = true
        videoActivity.start()
        recovery.start()
    }

    /// Closes, puts every window back and lets go of everything. Also what quitting calls.
    public func stop() {
        guard running else { return }
        running = false
        videoActivity.stop()
        overlay.shutdown()
        recovery.stop()
        // What can't be put back now (an app that isn't answering) stays on record for the next start.
        journal.restoreAll()
    }

    // MARK: Opening

    public var isOpen: Bool { overlay.state != .closed }

    /// Whether macOS lets Sidekick move windows.
    public static var canMoveWindows: Bool { WindowPlacer.isTrusted }

    /// The main shortcut: opens the last app (or the list), or closes.
    public func toggle() { overlay.toggle() }

    /// Opens this app under the notch, starting it first when needed. Closes it when it's already there.
    public func open(_ bundleID: String) { overlay.openApp(bundleID) }

    /// Like `open`, but leaves the app where it is when it's already in the notch ("open notes in the notch").
    public func show(_ bundleID: String) {
        guard !(isOpen && overlay.selectedIdentity?.bundleIdentifier == bundleID) else { return }
        overlay.openApp(bundleID)
    }

    public func close() {
        if isOpen { overlay.close() }
    }

    public func apply(_ options: NotchAppsOptions) {
        preferences.update { options.apply(to: &$0) }
        overlay.favoriteKeys = options.favoriteKeys
        overlay.dockingPreferencesChanged()
        overlay.pinnedAppChanged()
    }

    // MARK: Putting windows back

    /// Windows not in their own place right now, apart from the one in the notch.
    public var windowsWaiting: Int {
        max(journal.entries.count - (isOpen ? 1 : 0), 0)
    }

    /// The button in settings: puts back everything that can be, including a move that was cut off halfway (which
    /// is never undone by itself, since the window may have been moved by hand after that).
    public func putWindowsBack() {
        close()
        for entry in journal.entries where entry.applicationConfirmed == false {
            guard let current = try? WindowPlacer.state(of: entry.identity) else { continue }
            var confirmed = entry
            confirmed.applied = current
            confirmed.applicationConfirmed = true
            try? journal.upsert(confirmed)
        }
        recovery.recoverAll()
        overlay.journalChanged()
    }

    // MARK: For probes

    /// The overlay's state by name, and the window it holds.
    public var stateForProbe: (state: String, windowID: UInt32?, panel: CGRect?) {
        (overlay.state.diagnosticName, overlay.selectedIdentity?.windowID, overlay.panel?.frame)
    }
}
