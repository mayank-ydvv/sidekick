import AppKit
import DropyCore

/// Full App interaction: the chosen app's real window moves into the overlay and its
/// app comes to the front, so the person uses it exactly as usual. A cover with the
/// app's icon hides the window's place while it moves in, and a picture of the window
/// while it moves out (`WindowPicture`). Nothing else is captured. Closing puts a pinned app's window on the
/// Stage, ready for the next opening from any desktop, and any other window back
/// where it was.
@MainActor
final class NativeSession: NSObject {
    private unowned let host: OverlaySessionHost
    /// The window Dropy manages; Live mode shares it.
    let dock: WindowDock
    /// Where the docked window and the overlay's body are, in screen coordinates.
    private var dockLayout: DockLayout?
    private var monitors: [EventMonitor] = []
    private var session: UUID?
    private var permissionWatch: RepeatingTimer?
    private let picture = WindowPicture()

    init(host: OverlaySessionHost, journal: PlacementJournal, stage: Stage?) {
        self.host = host
        dock = WindowDock(journal: journal, stage: stage)
        super.init()
        dock.onEvent = { [weak self] event in self?.handleDockEvent(event) }
    }

    /// Called when a docked window's restore could not finish yet.
    var onDeferredRestore: ((WindowIdentity) -> Void)? {
        get { dock.onDeferredRestore }
        set { dock.onDeferredRestore = newValue }
    }

    /// The window Dropy is docking or has docked, if any.
    var dockedIdentity: WindowIdentity? { dock.current?.identity }

    private var mainDisplayHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }

    var minimumDockWidth: CGFloat {
        DockGeometry.minimumBodyWidth(notch: host.notchSize ?? (host.position == .notch ? CGSize(width: 180, height: 32) : nil))
    }

    /// The body around where the window really is, at this opening's position.
    func layout(around window: CGRect, on screen: NSScreen) -> DockLayout {
        DockGeometry.layout(around: window, screen: screen.frame, minimumBodyWidth: minimumDockWidth,
                            position: host.position, clearance: clearance(on: screen), visible: host.visibleFrame(of: screen))
    }

    /// A window of `size` placed at this opening's position.
    func layout(windowSize size: CGSize, on screen: NSScreen) -> DockLayout {
        DockGeometry.layout(windowSize: size, screen: screen.frame, clearance: clearance(on: screen),
                            minimumBodyWidth: minimumDockWidth, position: host.position, visible: host.visibleFrame(of: screen))
    }

    /// The space a window may take: the screen, minus the Dock away from the notch.
    private func room(on screen: NSScreen) -> CGRect {
        host.position.room(screen: screen.frame, visible: host.visibleFrame(of: screen))
    }

    private func clearance(on screen: NSScreen) -> CGFloat {
        DockGeometry.clearance(notch: host.notchSize, menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY,
                               position: host.position)
    }

    private func isCurrent(_ request: UUID) -> Bool { request == host.generation && host.state.isDocking }

    /// Where the docked window should go for the current size preference.
    func targetLayout(for docked: WindowDock.Docked, on screen: NSScreen) -> DockLayout {
        targetLayout(windowSize: dock.originalSize ?? docked.frame.size, on: screen, bundleID: docked.identity.bundleIdentifier)
    }

    /// The same, for a window of `current` size that Dropy has not moved yet.
    func targetLayout(windowSize current: CGSize, on screen: NSScreen, bundleID: String? = nil) -> DockLayout {
        let bundleID = bundleID ?? host.selectedIdentity?.bundleIdentifier ?? host.preferences.value.openTargetBundleIdentifier
        let size = wantedSize(current: current, on: screen, bundleID: bundleID)
        return layout(windowSize: bundleID.flatMap { WindowSizes.real(for: $0, asked: size) } ?? size, on: screen)
    }

    /// The size to ask for by the size setting, whether the app accepts it or not.
    private func wantedSize(current: CGSize, on screen: NSScreen, bundleID: String?) -> CGSize {
        let preferences = host.preferences.value.presentation(for: bundleID)
        return DockGeometry.windowSize(preset: preferences.sizePreset,
                                       adaptsToWindow: preferences.automaticWindowSize,
                                       current: current, screen: room(on: screen), clearance: clearance(on: screen))
    }

    /// The layout an opening of `bundleID` will end at, worked out before the window
    /// list loads, so the overlay can open straight to its final size instead of
    /// opening at the preset's size and morphing again (the late jump people saw on a
    /// first opening). Uses the window Dropy already manages for that app, or the app's
    /// main window. Nil when the app has no window to measure.
    func predictedLayout(for bundleID: String, on screen: NSScreen) -> (layout: DockLayout, windowID: UInt32?, size: CGSize)? {
        if let docked = dock.current, docked.identity.bundleIdentifier == bundleID,
           docked.identity == host.preferences.value.rememberedWindow(for: bundleID) {
            return (targetLayout(for: docked, on: screen), docked.identity.windowID, docked.frame.size)
        }
        guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { !$0.isTerminated }),
              let remembered = host.preferences.value.rememberedWindow(for: bundleID),
              remembered.processID == application.processIdentifier, remembered.processLaunchDate == application.launchDate,
              // From the window server: asking the app itself would hold the opening up when it's busy.
              let size = WindowPlacer.windowServerInfo(remembered.windowID)?.bounds.size, size.width > 0 else { return nil }
        return (targetLayout(windowSize: size, on: screen, bundleID: bundleID), remembered.windowID, size)
    }

    /// Covers the window's place with the icon of the app with `processID`, for an
    /// opening laid out before the window list arrives.
    func showCover(processID: pid_t) {
        host.workspace?.coversWindow = true
        setCover(processID, radius: dock.current?.cornerRadius ?? DockGeometry.defaultCornerRadius)
    }

    // MARK: Opening

    /// Native and Live share one ownership token and the same operation queue.
    func adopt(_ identity: WindowIdentity, request: UUID) -> Task<Void, Error> {
        session = request
        return dock.adopt(identity, session: request)
    }

    /// Stops owning the source before preview begins. Cleanup is reserved now, not
    /// when the task awaiting it eventually runs.
    func restoreForPreview() -> Task<Void, Never> {
        guard let session else { return Task {} }
        self.session = nil
        let generation = host.generation
        return dock.finishSession(session, didRestore: { [weak self] source, _ in
            guard let self, self.host.generation == generation, let source else { return }
            self.host.relinquishSourceFocus(processID: source)
        })
    }

    /// The person chose a window: bring the real one in.
    func start(_ selected: CapturableWindow, request: UUID) {
        start(selected.identity, applicationName: selected.applicationName, request: request)
    }

    /// Brings in the window with `identity`. Docking needs Accessibility only, not the
    /// window list, so an opening that already knows its window starts here at once.
    func start(_ identity: WindowIdentity, applicationName: String, request: UUID) {
        removeWatchers()
        host.backdrop?.hole = nil
        host.panel?.ignoresMouseEvents = false
        host.workspace?.coversWindow = true
        setCover(identity.processID)
        host.setState(.docking(applicationName: applicationName))
        let adoption = adopt(identity, request: request)
        Task {
            // The Stage is not awaited here: only a window on another desktop needs it,
            // and `adopt` waits for it then. Waiting for it on every first opening held
            // the overlay up while the Stage was still starting after launch.
            do {
                try await adoption.value
            } catch {
                guard isCurrent(request) else { return }
                if !WindowDock.isOnActiveSpace(identity.windowID) {
                    // Accessibility may not reach a window on another desktop at all.
                    if host.offerStageAnyway(for: identity, applicationName: applicationName) { return }
                    host.setState(.dockedElsewhere(applicationName: applicationName))
                    return
                }
                NSLog("notch apps: dock: cannot dock (%@); showing the preview", String(describing: error))
                host.showPreviewInstead(of: identity, request: request,
                                        note: "view only · this app won't let its window be moved")
                return
            }
            guard isCurrent(request), let docked = dock.current, let screen = host.overlayScreen else { return }
            // On the hidden screen counts as here: it was brought over a moment ago, and `place` takes it from there. (Its
            // desktop may not be listed yet when that screen is new.)
            guard dock.onActiveSpace || dock.isStaged else {
                showElsewhere(docked)
                return
            }
            setCover(docked.identity.processID, radius: docked.cornerRadius)
            let target = targetLayout(for: docked, on: screen)
            host.applyLayout(body: target.body, preview: target.windowInBody, animated: true)
            await finish(request: request, target: target, on: screen)
        }
    }

    /// Places the window once the outline covers its place, brings its app forward and
    /// reveals it.
    private func finish(request: UUID, target: DockLayout, on screen: NSScreen) async {
        // The window moves in only once the outline has grown over its place, so no
        // part of it shows outside the overlay. That is before the spring settles: the
        // placing and activation below overlap the rest of its travel.
        let wait = host.coversAt.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard isCurrent(request) else { return }
        let placed: CGRect
        do {
            placed = try await dock.place(at: DockGeometry.globalRect(fromAppKit: target.window,
                                                                    mainDisplayHeight: mainDisplayHeight), session: request)
        } catch {
            guard isCurrent(request), let identity = host.selectedIdentity else { return }
            NSLog("notch apps: dock: cannot place (%@); showing the preview", String(describing: error))
            host.showPreviewInstead(of: identity, request: request, note: "view only · this app won't let its window be moved")
            return
        }
        // Closed meanwhile: the close puts the window back after this placement.
        guard isCurrent(request) else { return }
        let actual = PlacementGeometry.appKitRect(fromGlobal: placed, mainDisplayHeight: mainDisplayHeight)
        let layout = layout(around: actual, on: screen)
        if layout != target { host.applyLayout(body: layout.body, preview: layout.windowInBody, animated: false) }
        // The app wants another size: next time the outline opens to that at once, instead of jumping at the end.
        if let docked = dock.current, let id = docked.identity.bundleIdentifier, !WindowMover.same(placed.size, target.window.size) {
            WindowSizes.remember(placed.size, for: id, asked: wantedSize(current: dock.originalSize ?? docked.frame.size, on: screen, bundleID: id))
        }
        dockLayout = layout
        await dock.activate(session: request)
        // A frame for the window server to draw the window where it now is, and the
        // outline at rest: its cut-out does not show through a morph still playing.
        let settle = max(0.034, host.backdrop?.morphRemaining ?? 0)
        try? await Task.sleep(for: .seconds(settle))
        guard isCurrent(request) else { return }
        reveal()
    }

    /// Cuts the overlay open over the real window and hands it the pointer.
    private func reveal() {
        guard host.workspace != nil, let dockLayout else { return }
        host.setState(.docked)
        updateHole()
        installWatchers()
        uncover()
        if let id = dock.current?.identity.windowID { picture.prepare(id) }
        NSLog("notch apps: dock: live body=%.0fx%.0f", dockLayout.body.width, dockLayout.body.height)
    }

    /// The cover fades away over the real window (or, in Live mode, its mirror).
    func uncover() {
        guard let workspace = host.workspace else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = OverlayMotion.reduced ? 0 : Self.coverFade
            workspace.previewShell.animator().alphaValue = 0
        }, completionHandler: { [weak workspace] in
            MainActor.assumeIsolated {
                workspace?.coversWindow = false
                workspace?.previewShell.alphaValue = 1
            }
        })
    }

    /// The cut-out in the outline, exactly over the docked window.
    func updateHole() {
        guard let workspace = host.workspace, let docked = dock.current else {
            host.backdrop?.hole = nil
            return
        }
        host.backdrop?.hole = (workspace.previewRect.offsetBy(dx: workspace.frame.minX, dy: workspace.frame.minY),
                               docked.cornerRadius)
    }

    /// How long the cover takes to fade away after an opening, or in before a closing.
    static let coverFade: TimeInterval = 0.15
    /// Closing has to wait for the cover before the window can leave, so it's quicker.
    static let closingFade: TimeInterval = 0.08
    /// The window simply stays in view until its picture is there, so this is how much later the closing may start.
    static let pictureLimit: TimeInterval = 0.12

    private func setCover(_ processID: pid_t?, radius: CGFloat = DockGeometry.defaultCornerRadius) {
        guard let workspace = host.workspace else { return }
        workspace.cover.show(processID: processID)
        workspace.previewShell.layer?.cornerRadius = radius
    }

    /// The window is on another desktop or behind a full-screen app: offer to go there.
    private func showElsewhere(_ docked: WindowDock.Docked) {
        host.workspace?.coversWindow = false
        if host.offerStageAnyway(for: docked.identity, applicationName: host.selectedApplicationName) { return }
        host.setState(.dockedElsewhere(applicationName: host.selectedApplicationName))
        host.workspace?.coversWindow = false
    }

    @objc func goToDockedDesktop() {
        guard let pid = dock.current?.identity.processID ?? host.selectedIdentity?.processID else { return }
        host.close(returnsFocus: false, putsBack: false)
        let restoration = dock.release()
        Task {
            // Back where the person had it, then macOS switches to its desktop.
            await restoration.value
            WindowDock.activateApplication(pid)
        }
    }

    // MARK: Closing

    /// The ordinary windows in front of the docked one, and the first one of the app that is just coming forward
    /// (macOS says so a moment before its window is there).
    private func framesInFront(of docked: WindowDock.Docked, comingForward: pid_t? = nil) -> [CGRect] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let index = rows.firstIndex(where: { $0[kCGWindowNumber as String] as? UInt32 == docked.identity.windowID }) else { return [] }
        func ordinary(_ row: [String: Any]) -> Bool {
            row[kCGWindowLayer as String] as? Int == 0 && row[kCGWindowAlpha as String] as? Double ?? 1 > 0.99
                && row[kCGWindowOwnerPID as String] as? pid_t != getpid()
        }
        let coming = comingForward.flatMap { pid in rows.first { $0[kCGWindowOwnerPID as String] as? pid_t == pid && ordinary($0) } }
        return (rows[..<index].filter(ordinary) + [coming].compactMap { $0 }).compactMap {
            ($0[kCGWindowBounds as String] as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:))
        }
    }

    /// The overlay closed or switched away from docking: stop watching the pointer.
    func end() {
        removeWatchers()
        dockLayout = nil
    }

    /// Finishes closing an overlay that was docking: the cover fades in over the
    /// window's place, the window goes to the Stage (a pinned app) or back where it was
    /// (unless the person already took it), the outline collapses, and focus returns to
    /// the previous app only while the person is still in the docked app or in Dropy.
    /// - Returns: false when no adoption belongs to this session.
    func close(panel: OverlayPanel, backdrop: MorphBackdropView?, content: NSView?, workspace: OverlayWorkspaceView?,
               wasDocked: Bool, putsBack: Bool, returnsFocus: Bool, previous: NSRunningApplication?, hidden: Bool) -> Bool {
        guard let session else { return false }
        self.session = nil
        panel.ignoresMouseEvents = true
        let dropyActive = NSApplication.shared.isActive
        let preferences = host.preferences
        let closeStarted = CACurrentMediaTime()
        let closingGeneration = host.generation
        let fades = wasDocked && !hidden && !OverlayMotion.reduced
        let scale = panel.backingScaleFactor
        let stillClosed: @MainActor () -> Bool = { [weak self] in self?.host.generation == closingGeneration }
        /// Whether the app from before may take the keyboard back: only while the person is still in the docked app or here.
        func mayReturnFocus(_ source: pid_t?) -> Bool {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            return dropyActive || front == source || front == getpid()
        }
        var broughtBack = false
        if hidden { host.morphClosed(panel, backdrop: backdrop, content: content, sharp: true, keepsHole: true) }
        _ = dock.finishSession(session, putsBack: putsBack, keepsOnStage: { identity in
            let value = preferences.value
            guard value.interaction == .fullApp, value.keepsPinnedAppReady else { return false }
            return value.favoriteApps.contains { $0.id == identity.bundleIdentifier }
        }, willRestore: { [weak self] docked in
            guard let self, let workspace, !hidden else { return }
            let shown = workspace.coversWindow
            var image: CGImage?
            if !shown, fades, self.host.allowsPicture {
                image = await self.picture.take(docked.identity.windowID, size: docked.frame.size, scale: scale, limit: Self.pictureLimit)
            }
            self.picture.forget()
            NSLog("notch apps: timing: cover=%@ after %.1fms", image == nil ? "black" : "picture", (CACurrentMediaTime() - closeStarted) * 1000)
            workspace.previewShell.layer?.cornerRadius = docked.cornerRadius
            // Without a picture plain black, like the outline it goes away with: an icon popping up looked like a glitch.
            if let image { workspace.cover.show(picture: image) } else if !shown { workspace.cover.show(processID: nil) }
            workspace.coversWindow = true
            workspace.layoutSubtreeIfNeeded()
            if !shown, fades, image == nil {
                // On the layer itself: a view shown a moment ago doesn't fade through its animator, it just appears.
                let appear = CABasicAnimation(keyPath: "opacity")
                appear.fromValue = 0
                appear.toValue = 1
                appear.duration = Self.closingFade
                appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
                workspace.previewShell.layer?.add(appear, forKey: "cover")
            }
            CATransaction.flush()
            // The window leaves while the last of the black fades in; a picture only has to be on screen.
            if !shown, fades { try? await Task.sleep(for: .seconds(image == nil ? Self.closingFade * 0.75 : 0.01)) }
            // The app from before comes forward first, under the cover. Otherwise the window shows up at its own place in
            // front of that app and drops behind it a moment later.
            guard returnsFocus, stillClosed(), let previous, !previous.isTerminated,
                  previous.processIdentifier != docked.identity.processID, mayReturnFocus(docked.identity.processID) else { return }
            broughtBack = true
            Task { await WindowDock.bringForward(previous.processIdentifier, while: stillClosed) }
            // A window that goes back to another desktop can't show up here.
            if !self.dock.goesToAnotherDesktop { await WindowDock.waitUntilInFront(previous.processIdentifier, of: docked.identity.windowID) }
        }, didLeave: { [weak self] in
            guard let self, !hidden else { return }
            if putsBack { NSLog("notch apps: timing: folds after %.1fms", (CACurrentMediaTime() - closeStarted) * 1000) }
            backdrop?.hole = nil
            self.host.morphClosed(panel, backdrop: backdrop, content: content, sharp: true, keepsHole: false)
            // On its way before anything else keeps the main thread busy.
            CATransaction.flush()
        }, didRestore: { [weak self] source, stages in
            guard let self else { return }
            if putsBack {
                NSLog("notch apps: timing: closed home=%.1fms staged=%@ hidden=%@", (CACurrentMediaTime() - closeStarted) * 1000,
                      stages ? "yes" : "no", hidden ? "yes" : "no")
            }
            // A reopened overlay owns focus now, even if its source is the same app.
            guard !broughtBack, self.host.generation == closingGeneration else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard returnsFocus || (stages && front == source), mayReturnFocus(source) else { return }
            var next: pid_t?
            if let previous, !previous.isTerminated, previous.processIdentifier != source {
                next = previous.processIdentifier
            } else if stages {
                next = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
            }
            if let next {
                Task { await WindowDock.bringForward(next, while: stillClosed) }
            }
        })
        return true
    }

    /// Puts a docked or staged window back where the person had it, for quitting.
    func releaseForSystemChange() { dock.releaseAll() }

    func releaseNow() {
        dock.releaseNow()
        dock.returnAllNow()
    }

    /// The person switched desktops: windows waiting for that desktop go back to it.
    func activeSpaceChanged() {
        dock.activeSpaceChanged()
    }

    /// The pinned app or the keep-ready choice changed: a staged window that should no
    /// longer wait goes back where it was.
    func pinnedAppChanged() {
        let preferences = host.preferences.value
        guard dock.isStaged, !host.state.isDocking,
              !preferences.keepsPinnedAppReady || !preferences.favoriteApps.contains(where: { $0.id == dock.current?.identity.bundleIdentifier })
        else { return }
        _ = dock.release()
    }

    /// The Stage ended (the window server stopped it): macOS has moved its windows to a
    /// real display already, so a staged window is no longer Dropy's to move.
    func stageLost() {
        dock.forgetReturning()
        guard dock.isStaged else { return }
        dock.detach()
        if host.state.isDocking { host.close(returnsFocus: false, putsBack: false) }
    }

    // MARK: While docked

    private func installWatchers() {
        host.removeSessionWatchers()
        removeWatchers()
        permissionWatch = RepeatingTimer(interval: 1) { [weak self] in
            guard let self, !WindowPlacer.isTrusted else { return }
            self.host.close(returnsFocus: false, putsBack: true)
            self.releaseForSystemChange()
        }
        host.panel?.ignoresMouseEvents = true
        // The overlay takes the pointer only over its own outline (the band with the
        // controls and the border); everywhere over the window it lets clicks through.
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let monitor = EventMonitor.global(matching: kinds, handler: { [weak self] _ in
            self?.updatePointer()
        }) { monitors.append(monitor) }
        if let monitor = EventMonitor.local(matching: kinds, handler: { [weak self] event in
            self?.updatePointer()
            return event
        }) { monitors.append(monitor) }
        if let monitor = EventMonitor.global(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                           handler: { [weak self] _ in self?.clickedElsewhere() }) {
            monitors.append(monitor)
        }
        updatePointer()
    }

    private func removeWatchers() {
        permissionWatch = nil
        monitors = []
    }

    private func updatePointer() {
        guard host.state == .docked, let panel = host.panel, let dockLayout else { return }
        let point = NSEvent.mouseLocation
        let overOutline = dockLayout.body.contains(point) && !dockLayout.window.contains(point)
        if panel.ignoresMouseEvents == overOutline { panel.ignoresMouseEvents = !overOutline }
    }

    /// A click somewhere other than Dropy. Inside the docked app (its window, menus,
    /// sheets, the menu bar, an open panel) it is the person using the app.
    private func clickedElsewhere() {
        guard host.state == .docked, let dockLayout, let docked = dock.current,
              host.preferences.value.dismissBehavior != .manual else { return }
        let location = NSEvent.mouseLocation
        let point = CGPoint(x: location.x, y: mainDisplayHeight - location.y)
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows: [DockPolicy.WindowAtPoint] = rows.compactMap { row in
            guard let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = (row[kCGWindowBounds as String] as? NSDictionary)
                      .flatMap(CGRect.init(dictionaryRepresentation:)),
                  bounds.contains(point) else { return nil }
            return DockPolicy.WindowAtPoint(processID: pid, bounds: bounds,
                                            layer: row[kCGWindowLayer as String] as? Int ?? 0,
                                            bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        }
        let body = DockGeometry.globalRect(fromAppKit: dockLayout.body, mainDisplayHeight: mainDisplayHeight)
        guard !DockPolicy.clickIsInside(point: point, body: body, windows: windows, ownProcessID: getpid(),
                                        sourceProcessID: docked.identity.processID) else { return }
        NSLog("notch apps: dismiss: click outside the docked app")
        // The clicked window comes forward by itself.
        let clicked = windows.first { $0.layer == 0 && $0.processID != getpid() }.map { [$0.bounds] } ?? []
        host.close(returnsFocus: false, putsBack: true, hidden: DockPolicy.isHidden(docked.frame, inFront: framesInFront(of: docked) + clicked))
    }

    /// Another app came to the front: its windows would rise over the docked one, so
    /// the overlay closes and the window goes back.
    func applicationActivated(pid: pid_t, bundleIdentifier: String?) {
        if host.state == .closed { dock.applicationActivated(pid: pid) }
        // Over a full-screen app both apps are in use: the overlay stays open while the
        // person works in the app underneath.
        guard let docked = dock.current, host.state.isDocking, host.state != .live,
              DockPolicy.activationCloses(processID: pid, bundleIdentifier: bundleIdentifier,
                                          sourceProcessID: docked.identity.processID,
                                          ownProcessID: getpid()) else { return }
        NSLog("notch apps: dismiss: switched to another app")
        host.close(returnsFocus: false, putsBack: true, hidden: DockPolicy.isHidden(docked.frame, inFront: framesInFront(of: docked, comingForward: pid)))
    }

    /// An app quit. Returns true when it was the docked one: its window went with it,
    /// so there is nothing to put back.
    func applicationTerminated(pid: pid_t) -> Bool {
        guard let docked = dock.current, docked.identity.processID == pid else { return false }
        dock.detach()
        if host.state.isDocking { host.close(returnsFocus: false, putsBack: false) }
        return true
    }

    private func handleDockEvent(_ event: WindowDock.Event) {
        switch event {
        case .resized(let frame):
            guard host.state == .docked, let screen = host.overlayScreen else { return }
            let actual = PlacementGeometry.appKitRect(fromGlobal: frame, mainDisplayHeight: mainDisplayHeight)
            let layout = layout(around: actual, on: screen)
            dockLayout = layout
            host.applyLayout(body: layout.body, preview: layout.windowInBody, animated: false)
            updateHole()
        case .detached, .closed:
            NSLog("notch apps: dock: the person took the window (%@)", String(describing: event))
            dock.detach()
            if host.state.isDocking { host.close(returnsFocus: false, putsBack: false) }
        case .minimized, .appHidden:
            // It returns where the person had it when they bring it back.
            dock.putBackKeepingState()
            if host.state.isDocking { host.close(returnsFocus: false, putsBack: false) }
        }
    }

    /// Switching to Preview only puts a docked window back.
    func preferencesChanged() {
        guard dock.current != nil, host.preferences.value.interaction == .previewOnly else { return }
        if host.state.isDocking { host.close(returnsFocus: false, putsBack: true) }
        _ = dock.release()
    }

    /// The placement journal was settled elsewhere (recovery restored the window).
    func journalChanged() {
        if dock.journalChanged(), host.state.isDocking { host.close(returnsFocus: false, putsBack: false) }
    }
}
