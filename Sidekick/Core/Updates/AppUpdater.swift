import AppKit
import Sparkle

/// Automatic updates (Sparkle). Checks the latest GitHub release once a day; every update must be signed with the
/// project's private key (its public half is SUPublicEDKey in Info.plist), so nobody else can push one.
/// Sidekick lives in the menu bar, so a found update first shows up in the notch ("update" button) instead of a
/// window popping up over your work.
final class AppUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController!
    /// Called on the main thread with the new version ("0.18.0") when a scheduled check finds an update.
    var onUpdateReady: ((String) -> Void)?

    /// Off for unit tests and the hidden probe/snapshot runs.
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && !CommandLine.arguments.contains(where: { $0.hasSuffix("Probe") || $0 == "-snapshotUI" || $0 == "-uiTest" })
            || LaunchFlags.string("updateFeed") != nil
    }

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: Self.enabled, updaterDelegate: self, userDriverDelegate: self)
    }

    var updater: SPUUpdater { controller.updater }

    /// "check for updates…": shows Sparkle's window (found / up to date / couldn't check).
    func checkNow() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var automaticallyChecks: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { updater.automaticallyChecksForUpdates = newValue }
    }

    var lastChecked: Date? { updater.lastUpdateCheckDate }

    static var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    // MARK: SPUUpdaterDelegate

    /// `-updateFeed <url>` points a probe at a local test feed.
    func feedURLString(for updater: SPUUpdater) -> String? { LaunchFlags.string("updateFeed") }

    /// Probe: reports what a background check finds, without installing.
    var onProbeResult: ((String) -> Void)?

    func probe() { updater.checkForUpdateInformation() }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        onProbeResult?("found \(item.displayVersionString) (\(item.versionString)) size=\(item.contentLength) url=\(item.fileURL?.lastPathComponent ?? "-")")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        onProbeResult?("no update: \((error as NSError).localizedDescription)")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        onProbeResult?("aborted: \((error as NSError).localizedDescription)")
    }

    // MARK: SPUStandardUserDriverDelegate (gentle reminders for a menu bar app)

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Only interrupt with Sparkle's window when the user is already looking at Sidekick.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate, !state.userInitiated else { return }
        let version = update.displayVersionString
        DispatchQueue.main.async { [weak self] in self?.onUpdateReady?(version) }
    }
}
