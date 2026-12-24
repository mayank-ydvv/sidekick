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
    /// Brings windows over from other desktops, through a hidden screen that exists only while it's needed.
    public var otherDesktops: Bool
    /// Keeps a favorite's window on the hidden screen between openings, so it opens faster and anywhere.
    public var keepsReady: Bool
    /// Lets an app be used over another one's full screen: its window is shown live and the mouse is handed to it.
    /// Needs `otherDesktops`.
    public var overFullScreen: Bool
    /// How the number keys look in the window menu ("⌃⌘").
    public var favoriteKeys: String

    public init(favorites: [String] = [], opensLastApp: Bool = false, size: Size = .medium,
                closing: Closing = .clickOutside, otherDesktops: Bool = true, keepsReady: Bool = false,
                overFullScreen: Bool = true, favoriteKeys: String = "⌃⌘") {
        self.favorites = favorites
        self.opensLastApp = opensLastApp
        self.size = size
        self.closing = closing
        self.otherDesktops = otherDesktops
        self.keepsReady = keepsReady
        self.overFullScreen = overFullScreen
        self.favoriteKeys = favoriteKeys
    }

    /// The hidden screen stays between openings only for favorites kept ready.
    var keepsHiddenScreen: Bool { otherDesktops && keepsReady && !favorites.isEmpty }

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
        value.keepsPinnedAppReady = keepsHiddenScreen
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
    /// The hidden screen; nil when it's switched off or this macOS can't make one.
    private let stage: Stage?
    private var stageCheck: RepeatingTimer?
    private var stageIdleSince: Date?
    private var running = false
    /// What it was started with, or changed to since.
    public private(set) var options: NotchAppsOptions

    /// The overlay opened / started closing.
    public var onOpen: (() -> Void)?
    public var onClose: (() -> Void)?

    public init(options: NotchAppsOptions) {
        preferences = PreferenceStore()
        preferences.update { options.apply(to: &$0) }
        journal = PlacementJournal()
        recovery = PlacementRecovery(journal: journal)
        self.options = options
        stage = options.otherDesktops && Stage.isSupported ? Stage() : nil
        overlay = OverlayController(preferences: preferences, journal: journal, stage: stage)
        stage?.onLost = { [weak self] in self?.overlay.stageLost() }
        stage?.mayStart = { [weak self] in self?.overlay.allowsStage ?? false }
        videoActivity.onPlaybackStarted = { [weak self] in self?.videoStarted() }
        overlay.videoActivity = videoActivity
        overlay.favoriteKeys = options.favoriteKeys
        overlay.allowsLive = options.overFullScreen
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
    public static func forgetHistory() { [PreferenceStore.key, WindowSizes.key].forEach(Storage.defaults.removeObject) }

    /// Puts back what an earlier run left behind, then keeps watching for it to become possible.
    public func start() {
        guard !running else { return }
        running = true
        // Compiled now and in the background, so the first opening doesn't wait for it.
        Task.detached(priority: .utility) { _ = FrameDrawing.shared }
        videoActivity.start()
        recovery.start()
        if stage != nil {
            stageCheck = RepeatingTimer(interval: 2) { [weak self] in self?.retireStageIfIdle() }
        }
        keepStageIfWanted()
    }

    /// Closes, puts every window back and lets go of everything. Also what quitting calls.
    public func stop() {
        guard running else { return }
        running = false
        stageCheck = nil
        videoActivity.stop()
        overlay.shutdown()
        recovery.stop()
        // What can't be put back now (an app that isn't answering) stays on record for the next start.
        journal.restoreAll()
        // Last: the windows that were on it have been moved back by now; wait for the moves to land.
        if let stage, stage.isReady {
            stage.waitUntilEmpty()
            stage.stop()
        }
    }

    // MARK: The hidden screen

    /// Whether "displays have separate spaces" is off in System Settings, which leaves the hidden screen no desktop.
    public static var desktopsAreShared: Bool { Spaces.displaysShareSpaces }

    private func keepStageIfWanted() {
        guard running, let stage, options.keepsHiddenScreen, WindowPlacer.isTrusted else { return }
        Task { await stage.start() }
    }

    /// macOS treats it as a real screen (a full-screen screenshot saves a black picture of it too), so it's made when
    /// an opening needs it and removed a few seconds after nothing uses it.
    private func retireStageIfIdle() {
        guard let stage, stage.isReady, !options.keepsHiddenScreen, !overlay.needsStage, !stage.isOccupied else {
            stageIdleSince = nil
            return
        }
        let since = stageIdleSince ?? Date()
        stageIdleSince = since
        guard Date().timeIntervalSince(since) >= 6 else { return }
        stageIdleSince = nil
        NSLog("notch apps: stage: removed after being unused")
        stage.stop()
    }

    /// Protected video (Netflix, Prime Video…) refuses to play while a screen without copy protection is connected,
    /// and this is one. So when a video starts it goes, after putting back any window that waits on it.
    private func videoStarted() {
        guard let stage, stage.isReady, overlay.state == .closed else { return }
        overlay.releaseStagedWindows()
        stage.waitUntilEmpty()
        NSLog("notch apps: stage: removed, a video started playing")
        stage.stop()
    }

    // MARK: Opening

    public var isOpen: Bool { overlay.state != .closed }

    /// Whether macOS lets Sidekick move windows.
    public static var canMoveWindows: Bool { WindowPlacer.isTrusted }

    /// The main shortcut: opens the list (or the last app), or puts the open app back.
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

    /// Switching the hidden screen on or off needs a fresh start: `stop()` and make a new one.
    public func needsRestart(for new: NotchAppsOptions) -> Bool { new.otherDesktops != options.otherDesktops }

    public func apply(_ options: NotchAppsOptions) {
        self.options = options
        preferences.update { options.apply(to: &$0) }
        overlay.favoriteKeys = options.favoriteKeys
        overlay.allowsLive = options.overFullScreen
        overlay.dockingPreferencesChanged()
        overlay.pinnedAppChanged()
        keepStageIfWanted()
    }

    /// Lets animations close the open app before they play on the notch.
    public func connect(_ animations: NotchAnimations) {
        animations.makeRoom = { [weak self] in
            guard let self, self.isOpen else { return 0 }
            self.close()
            return OverlayMotion.wall(OverlayMotion.morph.close.duration) + 0.1
        }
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

    /// The list of windows with made-up ones, to look at without opening it.
    public static func listForSnapshot(rows: Int, message: String = "favorites first, then recently used.") -> NSView {
        OverlayWorkspaceView.sample(rows: rows, message: message)
    }

    /// The overlay's state by name, and the window it holds.
    public var hiddenScreenForProbe: (ready: Bool, occupied: Bool) { (stage?.isReady ?? false, stage?.isOccupied ?? false) }

    /// Where a window streamed over a full-screen app is seen, global top-left.
    public var liveForProbe: CGRect? { overlay.liveCast }

    public var stateForProbe: (state: String, windowID: UInt32?, panel: CGRect?) {
        (overlay.state.diagnosticName, overlay.selectedIdentity?.windowID, overlay.panel?.frame)
    }
}
