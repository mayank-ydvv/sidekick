import AppKit
import ApplicationServices
import DropyCore

/// Puts an app's real window inside the overlay, brings its app to the front, and
/// puts it back where it was when the overlay closes. Nothing is forwarded: the
/// person uses the real window, so every key, shortcut, input method, menu and drag
/// works as usual.
///
/// Every move is journaled first (`PlacementMode.docked`, with the window's original
/// frame), so a crash or quit puts the window back where the person had it.
/// Operations run one at a time in the order asked, so a close during an opening
/// puts the window back only after it has been placed.
@MainActor
final class WindowDock {
    enum DockError: Error, CustomStringConvertible {
        case accessibilityNotTrusted
        case nothingDocked
        case windowUnreachable(String)
        case journal(Error)

        var description: String {
            switch self {
            case .accessibilityNotTrusted: "accessibilityNotTrusted"
            case .nothingDocked: "nothingDocked"
            case .windowUnreachable(let reason): "windowUnreachable(\(reason))"
            case .journal(let error): "journal(\(error))"
            }
        }
    }

    /// Something the person did to the docked window or its app.
    enum Event {
        /// Resized in place; the overlay follows. Global top-left frame.
        case resized(CGRect)
        /// Dragged away or made full screen: theirs now.
        case detached
        case closed
        case minimized
        /// Hidden with Command-H.
        case appHidden
    }

    struct Docked {
        let identity: WindowIdentity
        var element: AXUIElement
        /// Where the window is, global top-left, as last placed or followed.
        var frame: CGRect
        var cornerRadius: CGFloat
        /// Waiting on the Stage between openings (a pinned app's window).
        var isStaged = false
        /// The desktop the window was on before Dropy first moved it, so it can go back
        /// to that desktop and not only to that position.
        var homeSpace: UInt64?
    }

    /// Windows that went back to a desktop the person is not on: they wait on the
    /// Stage until the person switches to that desktop, then return to their exact
    /// place there. macOS offers no public way to move a window to a desktop that is
    /// not showing, but a move between displays lands on the destination's current
    /// desktop, so the move happens the moment the home desktop is current.
    private var returning: [Docked] = []

    private let journal: PlacementJournal
    private weak var stage: Stage?
    private(set) var current: Docked?
    var onEvent: ((Event) -> Void)?
    /// Called when a release could not finish yet, so recovery can retry it.
    var onDeferredRestore: ((WindowIdentity) -> Void)?
    private var observer: AccessibilityObservation?
    /// The window being moved in, and the one being moved back, while `WindowMover` works. Quitting looks here.
    private var placing: WindowIdentity?
    private var goingHome: WindowIdentity?
    private let operations = WindowSessionQueue()

    init(journal: PlacementJournal, stage: Stage?) {
        self.journal = journal
        self.stage = stage
    }

    /// Whether the managed window is waiting on the Stage.
    var isStaged: Bool { current?.isStaged ?? false }
    /// A window is on the Stage, or waits there for its own desktop to come back.
    var holdsWindows: Bool { isStaged || !returning.isEmpty }

    // MARK: Choosing a window

    /// Makes the window with `identity` the docked window. A different one docked before goes back to
    /// where the person had it. The window is not moved yet.
    func adopt(_ identity: WindowIdentity, session: UUID) -> Task<Void, Error> {
        operations.adopt(session) { [self] in
            if current?.identity == identity {
                // Adopted already but left on another desktop (the Stage was kept away
                // for a video, then the person chose Bring It Anyway): bring it now.
                if !onActiveSpace, let stage, await stage.start() { try await moveToStageNow() }
                return
            }
            // Opened again while waiting to go home: it is on the Stage already.
            if let index = returning.firstIndex(where: { $0.identity == identity }) {
                let docked = returning.remove(at: index)
                if current != nil { await sendHomeNow() }
                current = docked
                startObserving(docked)
                return
            }
            if current != nil { await sendHomeNow() }
            guard WindowPlacer.isTrusted else { throw DockError.accessibilityNotTrusted }
            let application = NSRunningApplication(processIdentifier: identity.processID)
            // An earlier failed restore still owns this window's original state.
            // Resolve it before adopting again rather than overwriting its evidence.
            guard !journal.entries.contains(where: { $0.identity == identity }) else {
                throw DockError.windowUnreachable("pendingRecovery")
            }
            let element = try await findElement(identity)
            guard let original = await WindowMover.state(of: element, identity: identity) else { throw DockError.windowUnreachable("noAnswer") }
            let spaces = Spaces.of(identity.windowID) ?? []
            current = Docked(identity: identity, element: element, frame: original.frame,
                             cornerRadius: DockGeometry.defaultCornerRadius,
                             homeSpace: spaces.count == 1 ? spaces[0] : nil)
            // Unhiding and unminimizing are source mutations too. Save the original
            // state first, including those flags, before asking macOS to change it.
            var entry = PlacementEntry(identity: identity, mode: .docked, original: original,
                                       applied: WindowPlacementState(frame: original.frame, isMinimized: false, isAppHidden: false),
                                       createdAt: Date(), applicationConfirmed: false)
            do { try journal.upsert(entry) } catch { current = nil; throw DockError.journal(error) }
            if original.isAppHidden { application?.unhide() }
            if original.isMinimized {
                try WindowPlacer.setMinimized(false, window: element)
                try? await Task.sleep(for: .milliseconds(350))
            }
            // Nothing was touched, so nothing has to be read again.
            if original.isAppHidden || original.isMinimized { entry.applied = try WindowPlacer.readState(element, identity: identity) }
            entry.applicationConfirmed = true
            do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
            // A window on another desktop is pulled over through the Stage: a move to
            // another display lands on that display's current desktop, and from the
            // Stage it lands on the person's (spike S2).
            if !onActiveSpace, let stage, await stage.start() {
                try await moveToStageNow()
                NSLog("notch apps: dock: brought window=%u from another desktop through the Stage", identity.windowID)
            }
        }
    }

    private func findElement(_ identity: WindowIdentity) async throws -> AXUIElement {
        for attempt in 0..<10 {
            switch try await WindowMover.find(identity) {
            case .found(let element): return element
            case .missing(let diagnosis):
                if !diagnosis.mayBecomeReachable || attempt == 9 {
                    throw DockError.windowUnreachable(diagnosis.description)
                }
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw DockError.windowUnreachable("timeout")
    }

    /// Whether the docked window is on the desktop the person is looking at. A window
    /// on another desktop, or behind another app's full-screen space, cannot be
    /// brought here: macOS has no public way to move another app's window between desktops.
    var onActiveSpace: Bool {
        current.map { Self.isOnActiveSpace($0.identity.windowID) } ?? true
    }

    /// True when unknown: the desktop facts come from private calls that may be missing.
    static func isOnActiveSpace(_ windowID: UInt32) -> Bool {
        guard let spaces = Spaces.of(windowID), !spaces.isEmpty, let active = Spaces.current() else { return true }
        return !Set(spaces).isDisjoint(with: active)
    }

    // MARK: Showing it

    /// Shows the window at `frame` (global top-left) and returns where it really went:
    /// apps can refuse a size and macOS keeps windows below the menu bar.
    @discardableResult
    func place(at frame: CGRect, session: UUID) async throws -> CGRect {
        try await operations.perform(session) { [self] in
            guard var docked = current else { throw DockError.nothingDocked }
            let identity = docked.identity
            let original = try existingEntry(identity)?.original
                ?? WindowPlacer.readState(docked.element, identity: identity)
            var entry = PlacementEntry(identity: identity, mode: .docked, original: original,
                                       applied: WindowPlacementState(frame: frame, isMinimized: false, isAppHidden: false),
                                       createdAt: existingEntry(identity)?.createdAt ?? Date(), applicationConfirmed: false)
            do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
            placing = identity
            _ = await WindowMover.move(docked.element, to: frame)
            let after = await WindowMover.state(of: docked.element, identity: identity)
            // Quitting meanwhile put the window back: it's no longer ours, and nothing may be written about it.
            guard placing == identity else { throw CancellationError() }
            placing = nil
            guard let observed = after else { throw DockError.windowUnreachable("noAnswer") }
            entry.applied = observed
            entry.applicationConfirmed = true
            do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
            docked.frame = observed.frame
            docked.isStaged = false
            current = docked
            startObserving(docked)
            NSLog("notch apps: dock: placed window=%u asked=%.0fx%.0f got=%.0fx%.0f at %.0f,%.0f", identity.windowID,
                  frame.width, frame.height, observed.frame.width, observed.frame.height,
                  observed.frame.minX, observed.frame.minY)
            return observed.frame
        }
    }

    /// Brings the docked window's app to the front with that window key. Returns
    /// whether the app is frontmost afterwards.
    @discardableResult
    func activate(session: UUID) async -> Bool {
        (try? await operations.perform(session) { [self] in
            guard let docked = current else { return false }
            let pid = docked.identity.processID
            await WindowMover.raise(docked.element, frontmost: pid)
            if await waitForFrontmost(pid) {
                await WindowMover.raise(docked.element)
                return true
            }
            guard let application = NSRunningApplication(processIdentifier: pid) else { return false }
            NSApp.yieldActivation(to: application)
            application.activate()
            let front = await waitForFrontmost(pid)
            await WindowMover.raise(docked.element)
            NSLog("notch apps: dock: activation fallback frontmost=%@", front ? "yes" : "no")
            return front
        }) ?? false
    }

    private func waitForFrontmost(_ pid: pid_t) async -> Bool {
        for _ in 0..<16 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// Brings another app to the front, e.g. the one the person was in before.
    /// The same without waiting for the app on the main thread: a busy one held up the closing animation's first frames.
    static func bringForward(_ pid: pid_t, while stillWanted: @escaping @MainActor () -> Bool) async {
        guard stillWanted() else { return }
        await WindowMover.makeFrontmost(pid)
        if stillWanted(), NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }

    /// Until a window of the app is in front of the window, or a moment has passed. At once when it has none on screen.
    static func waitUntilInFront(_ pid: pid_t, of windowID: UInt32) async {
        for _ in 0..<20 {
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let mine = rows.firstIndex { $0[kCGWindowNumber as String] as? UInt32 == windowID }
            let theirs = rows.firstIndex { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            guard let mine, let theirs, mine < theirs else { return }
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    static func activateApplication(_ pid: pid_t) {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString,
                                     kCFBooleanTrue)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }

    // MARK: Waiting on the Stage

    private func moveToStageNow(_ departure: Departure? = nil) async throws {
        guard var docked = current else { throw DockError.nothingDocked }
        guard let stage, stage.isReady, let slot = stage.slot(for: docked.frame.size) else {
            throw DockError.windowUnreachable("noStage")
        }
        let identity = docked.identity
        let original = try existingEntry(identity)?.original ?? WindowPlacer.readState(docked.element, identity: identity)
        var entry = PlacementEntry(identity: identity, mode: .staged, original: original,
                                   applied: WindowPlacementState(frame: CGRect(origin: slot, size: docked.frame.size),
                                                                 isMinimized: false, isAppHidden: false),
                                   createdAt: existingEntry(identity)?.createdAt ?? Date(), applicationConfirmed: false)
        do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
        // Marked first: the observer ignores Dropy's own moves of a staged window.
        docked.isStaged = true
        current = docked
        let shown = docked.frame.origin
        try WindowPlacer.setPosition(slot, of: docked.element)
        if let departure {
            await WindowMover.left(shown, windowID: identity.windowID)
            departure.left()
        }
        try? await Task.sleep(for: .milliseconds(30))
        let observed = try WindowPlacer.readState(docked.element, identity: identity)
        entry.applied = observed
        entry.applicationConfirmed = true
        do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
        docked.frame = observed.frame
        current = docked
        if observer == nil { startObserving(docked) }
        stage.setCovered(true)
        NSLog("notch apps: dock: staged window=%u at %.0f,%.0f", identity.windowID, observed.frame.minX, observed.frame.minY)
    }

    /// Live mode: the window goes to `frame` on the Stage (global top-left; the spot
    /// that mirrors where the person sees it) and the Stage is uncovered, so the window
    /// draws at full rate for streaming. Returns its frame there.
    func prepareLive(frame: CGRect, session: UUID) async throws -> CGRect {
        try await operations.perform(session) { [self] in
            if current?.isStaged != true { try await moveToStageNow() }
            guard var docked = current, let stage, stage.bounds?.contains(frame.origin) == true else {
                throw DockError.windowUnreachable("noStage")
            }
            guard var entry = existingEntry(docked.identity) else { throw DockError.nothingDocked }
            entry.applied.frame = frame
            entry.applicationConfirmed = false
            do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
            placing = docked.identity
            _ = await WindowMover.move(docked.element, to: frame)
            let after = await WindowMover.state(of: docked.element, identity: docked.identity)
            guard placing == docked.identity else { throw CancellationError() }
            placing = nil
            guard let observed = after else { throw DockError.windowUnreachable("noAnswer") }
            entry.applied = observed
            entry.applicationConfirmed = true
            do { try journal.upsert(entry) } catch { throw DockError.journal(error) }
            docked.frame = observed.frame
            current = docked
            stage.setCovered(false)
            NSLog("notch apps: dock: live on the Stage window=%u %.0fx%.0f", docked.identity.windowID,
                  observed.frame.width, observed.frame.height)
            return observed.frame
        }
    }

    // MARK: Letting it go

    /// Puts the window back where the person had it, on its own desktop, and forgets
    /// it. This is what closing the overlay does. If its desktop is not the one showing,
    /// it waits on the Stage until it is (`returning`).
    func release() -> Task<Void, Never> {
        let restore = operations.enqueue { [self] in await sendHomeNow() }
        return Task { _ = try? await restore.value }
    }

    /// System transitions release every owned window after any in-flight adoption,
    /// placement and closing have settled. Returning windows must not be stranded on
    /// a Stage whose coordinate system has just changed.
    func releaseAll() {
        _ = operations.enqueue { [self] in
            releaseNow()
            returnAllNow()
        }
    }

    /// Covering and restoration are one queued operation belonging to the closing
    /// session. Reserving it before suspension also closes an in-flight adoption.
    /// `willRestore` returns once its cover hides the window.
    ///
    /// `didLeave` comes as soon as the window is out from under the overlay (or won't be moved at all), always before
    /// `didRestore`: its size, the check and the records follow while the outline already folds.
    func finishSession(_ session: UUID, putsBack: Bool = true,
                       keepsOnStage: @escaping @MainActor (WindowIdentity) -> Bool = { _ in false },
                       willRestore: @escaping @MainActor (Docked) async -> Void = { _ in },
                       didLeave: @escaping @MainActor () -> Void = {},
                       didRestore: @escaping @MainActor (pid_t?, Bool) -> Void = { _, _ in }) -> Task<Void, Never> {
        operations.finish(session, ifUnowned: { didLeave(); didRestore(nil, false) }) { [self] in
            guard let docked = current else { didLeave(); didRestore(nil, false); return }
            var stages = false
            if putsBack {
                await willRestore(docked)
                let departure = Departure(didLeave)
                // Read now: pinning may have changed while the cover came.
                stages = stage?.isReady == true && keepsOnStage(docked.identity)
                if stages {
                    do { try await moveToStageNow(departure) }
                    catch { await sendHomeNow(departure) }
                } else {
                    await sendHomeNow(departure)
                }
                departure.left()
            } else {
                didLeave()
            }
            didRestore(docked.identity.processID, stages && current?.isStaged == true)
        }
    }

    /// Who hears that a closing overlay's window is gone.
    @MainActor
    private final class Departure {
        private var onLeave: (@MainActor () -> Void)?

        init(_ onLeave: @escaping @MainActor () -> Void) { self.onLeave = onLeave }

        /// The first call counts.
        func left() {
            onLeave?()
            onLeave = nil
        }
    }

    /// The docked window's own desktop isn't the one showing, so it waits on the Stage for it.
    var goesToAnotherDesktop: Bool {
        guard let home = current?.homeSpace, stage?.isReady == true else { return false }
        return Self.isElsewhere(home)
    }

    private func sendHomeNow(_ departure: Departure? = nil) async {
        guard let docked = current else { return }
        guard goesToAnotherDesktop else {
            await release(docked, departure)
            return
        }
        do {
            try await moveToStageNow(departure)
        } catch {
            await release(docked, departure)
            return
        }
        guard let waiting = current else { return }
        stopObserving()
        current = nil
        returning.append(waiting)
        NSLog("notch apps: dock: window=%u waits on the Stage for its desktop", waiting.identity.windowID)
    }

    /// Whether `space` still exists but is not showing on any display.
    private static func isElsewhere(_ space: UInt64) -> Bool {
        guard let showing = Spaces.current(), !showing.contains(space), let all = Spaces.all() else { return false }
        return all.contains(space)
    }

    /// The person switched desktops: windows whose desktop is now showing go back to
    /// their place there (and any whose desktop was removed go back here).
    func activeSpaceChanged() {
        for waiting in returning {
            guard let home = waiting.homeSpace, !Self.isElsewhere(home) else { continue }
            returnHome(waiting, reason: "desktop showing")
        }
    }

    /// The person brought an app forward (Command-Tab, the Dock): a window of it that is
    /// waiting on the Stage would be invisible, so it comes back now, on this desktop.
    func applicationActivated(pid: pid_t) {
        for waiting in returning where waiting.identity.processID == pid {
            returnHome(waiting, reason: "app brought forward")
        }
    }

    /// Every waiting window goes back now, wherever the person is (quitting).
    func returnAllNow() {
        for waiting in returning { returnHome(waiting, reason: "quitting") }
    }

    /// The Stage ended: macOS has moved its windows to a real display already.
    func forgetReturning() { returning = [] }

    private func returnHome(_ waiting: Docked, reason: String) {
        returning.removeAll { $0.identity == waiting.identity }
        guard let entry = existingEntry(waiting.identity) else { return }
        let outcome = WindowPlacer.restore(entry, journal: journal)
        NSLog("notch apps: dock: window=%u went home (%@) outcome=%@", waiting.identity.windowID, reason,
              PlacementJournal.name(outcome))
        if outcome.retriesAutomatically { onDeferredRestore?(waiting.identity) }
    }

    /// Puts the window back without holding up the main thread. The rules are `WindowPlacer.restore`'s, and anything
    /// but a plain move back (hidden, minimized, moved by the person, no answer) is left to it.
    private func release(_ docked: Docked, _ departure: Departure? = nil) async {
        stopObserving()
        current = nil
        guard let entry = existingEntry(docked.identity) else { return }
        goingHome = docked.identity
        let started = CACurrentMediaTime()
        var outcome: RestoreOutcome?
        if let now = await WindowMover.state(of: docked.element, identity: docked.identity), goingHome == docked.identity,
           case .restore(let decision, unhide: false, unminimize: false, frame: let frame?, resize: true)
            = RestorePlan.make(for: entry, read: .state(now), displays: WindowPlacer.displayBounds()),
           !entry.original.isMinimized, !entry.original.isAppHidden {
            // On record as unconfirmed first, so a crash halfway isn't taken for a move by the person.
            var moving = entry
            moving.applicationConfirmed = false
            if (try? journal.upsert(moving)) != nil {
                let leaving = departure.map { departure in
                    WindowMover.Leaving(windowID: docked.identity.windowID, origin: docked.frame.origin) { departure.left() }
                }
                let landed = await WindowMover.move(docked.element, to: frame, leaving: leaving)
                guard goingHome == docked.identity else { return }
                if let landed, abs(landed.minX - frame.minX) <= 2, abs(landed.minY - frame.minY) <= 2 {
                    if (try? journal.remove(docked.identity)) != nil { outcome = .decided(decision) }
                } else if let landed {
                    // Not there: judge it from where it is now.
                    moving.applied.frame = landed
                    moving.applicationConfirmed = true
                    try? journal.upsert(moving)
                }
            }
        }
        // Quitting took over.
        guard goingHome == docked.identity else { return }
        goingHome = nil
        let final = outcome ?? existingEntry(docked.identity).map { WindowPlacer.restore($0, journal: journal) }
        guard let final else { return }
        NSLog("notch apps: dock: released window=%u outcome=%@ ms=%.0f", docked.identity.windowID, PlacementJournal.name(final),
              (CACurrentMediaTime() - started) * 1000)
        if final.retriesAutomatically { onDeferredRestore?(docked.identity) }
    }

    /// Takes over from a move that is under way: waits until it has landed and records where, so the restore that
    /// follows recognizes the window.
    private func settleMoves() {
        guard let identity = placing ?? goingHome else { return }
        WindowMover.finish()
        placing = nil
        goingHome = nil
        guard var entry = existingEntry(identity), let now = try? WindowPlacer.state(of: identity) else { return }
        entry.applied = now
        entry.applicationConfirmed = true
        try? journal.upsert(entry)
        if current?.identity != identity {
            let outcome = WindowPlacer.restore(entry, journal: journal)
            if outcome.retriesAutomatically { onDeferredRestore?(identity) }
        }
    }

    /// The synchronous release, for quitting.
    func releaseNow() {
        settleMoves()
        guard let docked = current else { return }
        stopObserving()
        current = nil
        guard let entry = existingEntry(docked.identity) else { return }
        let outcome = WindowPlacer.restore(entry, journal: journal)
        NSLog("notch apps: dock: released window=%u outcome=%@", docked.identity.windowID, PlacementJournal.name(outcome))
        if outcome.retriesAutomatically { onDeferredRestore?(docked.identity) }
    }

    /// The person took the window (moved it away, made it full screen), or it closed:
    /// stop tracking it and leave it where it is.
    func detach() {
        guard let docked = current else { return }
        stopObserving()
        current = nil
        try? journal.remove(docked.identity)
        NSLog("notch apps: dock: detached window=%u", docked.identity.windowID)
    }

    /// The person minimized or hid the docked window: it goes back to its original
    /// frame and stays minimized or hidden, so it reappears where they had it.
    func putBackKeepingState() {
        guard let docked = current else { return }
        stopObserving()
        current = nil
        guard var entry = existingEntry(docked.identity) else { return }
        do {
            let current = try WindowPlacer.readState(docked.element, identity: docked.identity)
            var target = entry.original
            target.isMinimized = current.isMinimized
            target.isAppHidden = current.isAppHidden
            entry = PlacementEntry(identity: entry.identity, mode: entry.mode, original: target,
                                   applied: current, createdAt: entry.createdAt, applicationConfirmed: true)
            try journal.upsert(entry)
            let outcome = WindowPlacer.restore(entry, journal: journal)
            if outcome.retriesAutomatically { onDeferredRestore?(docked.identity) }
        } catch {
            onDeferredRestore?(docked.identity)
        }
        NSLog("notch apps: dock: put back (minimized or hidden) window=%u", docked.identity.windowID)
    }

    /// Whether the docked window's journal entry was settled elsewhere (recovery
    /// restored it); the window is then no longer Dropy's.
    func journalChanged() -> Bool {
        guard let docked = current, existingEntry(docked.identity) == nil, observer != nil else { return false }
        stopObserving()
        current = nil
        return true
    }

    /// The docked window's size before Dropy first moved it.
    var originalSize: CGSize? {
        current.flatMap { existingEntry($0.identity)?.original.frame.size }
    }

    private func existingEntry(_ identity: WindowIdentity) -> PlacementEntry? {
        journal.entries.first { $0.identity == identity && ($0.mode == .docked || $0.mode == .staged) }
    }

    // MARK: Watching the window

    private func startObserving(_ docked: Docked) {
        stopObserving()
        var notifications = [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification,
                             kAXWindowMiniaturizedNotification].map { (element: docked.element, name: $0) }
        notifications.append((AXUIElementCreateApplication(docked.identity.processID), kAXApplicationHiddenNotification))
        observer = AccessibilityObservation(processID: docked.identity.processID, notifications: notifications) { [weak self] name in
            self?.handle(name)
        }
    }

    private func stopObserving() { observer = nil }

    private func handle(_ notification: String) {
        guard var docked = current else { return }
        if notification == kAXUIElementDestroyedNotification {
            onEvent?(.closed)
            return
        }
        // A staged window only moves when Dropy moves it.
        guard !docked.isStaged else { return }
        switch notification {
        case kAXWindowMiniaturizedNotification:
            onEvent?(.minimized)
        case kAXApplicationHiddenNotification:
            onEvent?(.appHidden)
        case kAXMovedNotification, kAXResizedNotification:
            // Our own move, still under way.
            guard placing == nil else { return }
            guard let state = try? WindowPlacer.readState(docked.element, identity: docked.identity) else { return }
            var fullScreen: CFTypeRef?
            AXUIElementCopyAttributeValue(docked.element, "AXFullScreen" as CFString, &fullScreen)
            switch DockPolicy.change(expected: docked.frame, observed: state.frame,
                                     isFullScreen: fullScreen as? Bool == true) {
            case .unchanged:
                break
            case .resizedInPlace:
                docked.frame = state.frame
                current = docked
                if var entry = existingEntry(docked.identity) {
                    entry.applied = state
                    try? journal.upsert(entry)
                }
                onEvent?(.resized(state.frame))
            case .detached:
                onEvent?(.detached)
            }
        default:
            break
        }
    }
}
