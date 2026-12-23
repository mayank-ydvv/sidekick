import AppKit
import Observation
import SwiftUI

/// UI state shared by the notch panel and its SwiftUI content.
@MainActor
@Observable
final class NotchUIState {
    enum Size: Equatable { case closed, peek, compact, expanded }

    /// What Sidekick is doing, shown in the closed notch like a live activity.
    enum Activity: Equatable {
        case none, listening, thinking, speaking, dictating, working
        case message(String)

        var label: String {
            switch self {
            case .none: ""
            case .listening: "listening"
            case .thinking: "thinking"
            case .speaking: "speaking"
            case .dictating: "dictating"
            case .working: "working"
            case .message(let m): m
            }
        }

        var tint: Color {
            switch self {
            case .listening, .dictating: Color(red: 0x66 / 255, green: 0xF1 / 255, blue: 0xFE / 255)
            case .thinking: Color(red: 0xCB / 255, green: 0x65 / 255, blue: 0xB7 / 255)
            case .speaking: Color(red: 1.0, green: 0.62, blue: 0.27)
            case .working: Color(red: 0.96, green: 0.65, blue: 0.55)
            case .message: Color(white: 0.6)
            case .none: .clear
            }
        }
    }

    var activity: Activity = .none
    /// Mic level for the listening bars (0…1).
    var activityLevel: Float = 0
    static let activityWidth: CGFloat = 352
    /// Messages ("didn't catch that") are shown on a strip *below* the camera notch, so nothing hides behind it.
    static let messageWidth: CGFloat = 420
    /// One line for short messages, two for long ones (≈ 48 characters fit on a line).
    var messageStrip: CGFloat {
        if case .message(let m) = activity, m.count > 46 { return 64 }
        return 44
    }

    var isMessage: Bool { if case .message = activity { true } else { false } }
    /// Flared "ears" where the shape meets the top edge of the screen.
    static let ear: CGFloat = 7

    var size: Size = .closed
    /// Drives the content fade-in, set ~80 ms after the morph starts.
    var contentVisible = false
    var pinned = false
    var poppedOut = false
    var sidebarVisible = true
    var inputFocused = false
    var menuOpen = false
    var userScrolledUp = false
    var unread = 0
    /// Opened by the keyboard shortcut / a click: go straight to the focused text field.
    var wantsTyping = false
    /// A notes-wiki page shown in place of the chat.
    var viewingNote: String?
    var notch = CGSize(width: 180, height: 32)
    var expandedSize: CGSize = {
        let w = UserDefaults.standard.double(forKey: "notch.expanded.w"), h = UserDefaults.standard.double(forKey: "notch.expanded.h")
        return w > 0 ? CGSize(width: w, height: h) : CGSize(width: 900, height: 640)
    }() {
        didSet {
            UserDefaults.standard.set(expandedSize.width, forKey: "notch.expanded.w")
            UserDefaults.standard.set(expandedSize.height, forKey: "notch.expanded.h")
        }
    }

    static let peekSize = CGSize(width: 450, height: 198)
    /// When the panel last opened. Island controls ignore clicks right after it appears (a click that was on its way
    /// to the page underneath — e.g. a browser tab — must not pause the audio).
    static var lastOpened = Date.distantPast
    static func controlsArmed(now: Date = Date()) -> Bool { now.timeIntervalSince(lastOpened) > 0.8 }
    static let compactSize = CGSize(width: 907, height: 626)
    static let minSize = CGSize(width: 520, height: 360)

    var isOpen: Bool { size != .closed }

    var targetSize: CGSize {
        switch size {
        case .closed: closedSize
        case .peek: peekSize
        case .compact: Self.compactSize
        case .expanded: expandedSize
        }
    }

    var cornerRadius: CGFloat { size == .closed ? (closedSize.height > notch.height ? 14 : 10) : 22 }

    /// Dynamic Island content (music, timers, alerts…) shown when Sidekick itself is idle.
    var island: IslandHub?
    /// What the closed island currently shows. Lags behind the hub on purpose so it can animate: the shape grows
    /// first and the content fades in; on the way out the content fades first and then the shape shrinks.
    var islandLayout: IslandLayout?
    var islandAlert: IslandAlert?
    var islandItem: IslandLive?
    var islandContentVisible = false
    /// Hub (Perch-style panel) state.
    var hubTab: HubTab = .home
    var hubCamera = false
    var hubServices: HubServices?

    /// The closed shape: plain notch, Sidekick's own activity, or island content (sides / strip below).
    var closedSize: CGSize {
        if activity != .none {
            return isMessage ? CGSize(width: Self.messageWidth, height: notch.height + messageStrip)
                             : CGSize(width: Self.activityWidth, height: notch.height)
        }
        switch islandLayout {
        case .sides: return CGSize(width: Self.activityWidth, height: notch.height)
        case .strip(let h): return CGSize(width: Self.messageWidth, height: notch.height + h)
        case nil: return CGSize(width: notch.width + Self.ear * 2, height: notch.height)
        }
    }

    /// Hover: island cards when something's live, otherwise the chat preview.
    /// Hover opens the hub panel (tabs beside the camera, cards below).
    var peekSize: CGSize {
        hubServices != nil ? CGSize(width: HubStyle.size.width, height: notch.height + HubStyle.size.height) : Self.peekSize
    }

    /// Size the content is laid out at. Set instantly (no animation) when opening, so the chat
    /// never re-lays out during the morph — only the mask/shape animates.
    var contentSize: CGSize = NotchUIState.compactSize
    /// Content stays mounted after the first open (no rebuild per open).
    var contentMounted = false
}

/// The AI living in the notch: an invisible-looking black shape over the real notch that
/// morphs into a chat panel on hover (120 ms dwell) and folds back when the pointer leaves (350 ms grace).
@MainActor
final class NotchController {
    let ui = NotchUIState()
    private(set) var panel: NotchPanel
    private var geometry: NotchGeometry
    private var screen: NSScreen
    private var monitors: [Any] = []
    private var dwell: DispatchWorkItem?
    private var leave: DispatchWorkItem?
    private var shrinkWork: DispatchWorkItem?
    private var foldWork: DispatchWorkItem?
    private var keyMonitor: Any?
    private(set) var popoutWindow: NSWindow?
    private var popoutCloseObserver: NSObjectProtocol?
    private let makeContent: (NotchController) -> AnyView
    var isStreaming: () -> Bool = { false }
    var hoverEnabled: () -> Bool = { true }
    var onOpen: (() -> Void)?
    var settings: AppSettings?
    /// Opens the Settings window, optionally on a tab ("ai", …).
    var openSettings: ((String?) -> Void)?

    static let dwellTime: TimeInterval = 0.4
    static let graceTime: TimeInterval = 0.06

    init(content: @escaping (NotchController) -> AnyView) {
        makeContent = content
        screen = NotchController.preferredScreen()
        geometry = NotchGeometry.forScreen(screen)
        panel = NotchPanel()
        ui.notch = geometry.rect.size
        panel.contentView = NSHostingView(rootView: NotchRootView(ui: ui, controller: self))
        panel.setFrame(frame(for: closedFrameSize), display: false)
        panel.orderFrontRegardless()
    }

    /// The closed panel is wide enough for the live-activity pill (transparent beyond the shape).
    private var closedFrameSize: CGSize {
        let c = ui.closedSize
        return CGSize(width: max(NotchUIState.activityWidth, c.width), height: max(geometry.rect.height, c.height))
    }

    private var lastClosedFrame: CGSize = .zero

    /// Island content changed while closed: grow the (transparent) panel before the shape grows, shrink it after
    /// the shape has shrunk, so the panel never blocks clicks below the notch longer than needed.
    // MARK: Island animation

    static let islandGrow = Animation.spring(response: 0.7, dampingFraction: 0.82)
    static let islandShrink = Animation.spring(response: 0.6, dampingFraction: 0.92)
    private var islandHideWork: DispatchWorkItem?

    /// Moves the closed island toward what the hub wants to show, with iPhone-like timing.
    func refreshIsland() {
        guard let hub = ui.island else { return }
        defer { applyPresence() }   // full screen: a volume/brightness alert shows the notch for a moment
        let layout = hub.closedLayout
        if let layout {
            islandHideWork?.cancel(); islandHideWork = nil
            let appearing = ui.islandLayout == nil || !ui.islandContentVisible
            if appearing {
                ui.islandAlert = hub.alert
                ui.islandItem = hub.closedItem
                if ui.islandLayout == nil { ui.islandContentVisible = false }
                withAnimation(Self.islandGrow) { ui.islandLayout = layout }
                refreshClosed()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                    guard let self, self.ui.islandLayout != nil else { return }
                    withAnimation(.easeOut(duration: 0.5)) { self.ui.islandContentVisible = true }
                }
            } else {
                // Switching content (music → timer, alert → music): crossfade, and morph the shape if needed.
                withAnimation(.easeInOut(duration: 0.3)) {
                    ui.islandAlert = hub.alert
                    ui.islandItem = hub.closedItem
                }
                if layout != ui.islandLayout {
                    withAnimation(Self.islandGrow) { ui.islandLayout = layout }
                    refreshClosed()
                }
            }
        } else if ui.islandLayout != nil, islandHideWork == nil {
            // Fade the content out first, then fold the shape back into the notch.
            withAnimation(.easeIn(duration: 0.35)) { ui.islandContentVisible = false }
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.islandHideWork = nil
                guard self.ui.island?.closedLayout == nil else { self.refreshIsland(); return }
                withAnimation(Self.islandShrink) { self.ui.islandLayout = nil }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                    guard let self, self.ui.islandLayout == nil else { return }
                    self.ui.islandAlert = nil
                    self.ui.islandItem = nil
                    self.refreshClosed()
                }
            }
            islandHideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        }
    }

    func refreshClosed() {
        guard !ui.isOpen else { return }
        let target = closedFrameSize
        guard target != lastClosedFrame else { return }
        if target.height >= lastClosedFrame.height {
            resizePanel(frame(for: target))
            lastClosedFrame = target
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                guard let self, !self.ui.isOpen else { return }
                let now = self.closedFrameSize
                self.resizePanel(self.frame(for: now))
                self.lastClosedFrame = now
            }
        }
    }

    /// Shows / clears the live activity in the closed notch.
    func setActivity(_ a: NotchUIState.Activity) {
        guard a != ui.activity else { return }
        withAnimation(Motion.smooth) { ui.activity = a }
        refreshClosed()
        applyPresence()
    }

    // MARK: Full screen

    /// A video is playing full screen on the notch screen: the notch gets out of the way.
    /// (Any other full-screen app, like a chat app, a browser or an editor, keeps the notch.)
    private(set) var fullscreen = false
    private var fullscreenVotes = 0
    private var panelHidden = false
    private var presenceTimer: Timer?
    private var hoverPoll: Timer?
    /// The app playing a video or song right now (its bundle ID, a browser for a tab), and whether it's playing.
    var media: () -> (app: String, playing: Bool)? = { nil }

    private func watchFullscreen() {
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFullscreen() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        presenceTimer = t
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFullscreen() }
        }
    }

    /// Two readings in a row must agree, so the Space-switch animation can't make the notch flicker.
    private func checkFullscreen() {
        ensurePanelOnScreen()
        let space = FullscreenDetector.isFullscreen(on: screen)
        fullscreenSpace = space
        updateHoverPolling()
        let m = media()
        let now = Self.hidesForVideo(fullscreenSpace: space, frontApp: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                     mediaApp: m?.app, playing: m?.playing ?? false, hiddenNow: fullscreen)
        guard now != fullscreen else { fullscreenVotes = 0; return }
        fullscreenVotes += 1
        guard fullscreenVotes >= 2 else { return }
        fullscreenVotes = 0
        fullscreen = now
        Log.app.notice("full-screen video \(now ? "on" : "off", privacy: .public) on the notch screen")
        applyPresence()
    }

    /// The notch hides only for a full-screen video: the notch screen shows a full-screen Space, and the app in
    /// front is the one playing media. Pausing keeps it hidden; a full-screen app that isn't playing keeps the notch.
    nonisolated static func hidesForVideo(fullscreenSpace: Bool, frontApp: String?, mediaApp: String?,
                                          playing: Bool, hiddenNow: Bool) -> Bool {
        guard fullscreenSpace, let front = frontApp?.lowercased(), !front.isEmpty,
              let app = mediaApp?.lowercased(), app == front || app.hasPrefix(front + ".") else { return false }
        return playing || hiddenNow
    }

    private var fullscreenSpace = false

    /// Mouse-moved events aren't always delivered near the top edge: not while the pointer is over Sidekick's own
    /// notch window, and not always in a full-screen Space. So while the pointer is near the top (or a full-screen
    /// app is showing), hover is also checked by reading the pointer position 20 times a second.
    private func updateHoverPolling() {
        let nearTop = NSScreen.pointer.y >= screen.frame.maxY - 80
        setHoverPolling(fullscreenSpace || nearTop)
    }

    private func setHoverPolling(_ on: Bool) {
        guard on != (hoverPoll != nil) else { return }
        if on {
            // Only for opening: closing stays on real mouse moves, so ⌃⌘A or a reply opening the panel
            // with the pointer elsewhere isn't closed by the poll.
            let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.updateHoverPolling()
                    guard !self.ui.isOpen else { return }
                    self.mouseMoved()
                }
            }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)
            hoverPoll = t
        } else {
            hoverPoll?.invalidate()
            hoverPoll = nil
        }
    }

    /// Another app's window is under the notch. Sidekick's own notch stays out of its way: hovering doesn't open it.
    /// Only what it's doing right now (listening, an alert) still shows.
    private(set) var appInNotch = false
    private var appClosed: DispatchWorkItem?

    func stepAside(_ on: Bool) {
        appClosed?.cancel(); appClosed = nil
        if on {
            dwell?.cancel(); dwell = nil
            close()
            appInNotch = true
            applyPresence()
        } else {
            // The app's outline is still folding into the notch.
            let w = DispatchWorkItem { [weak self] in
                self?.appInNotch = false
                self?.applyPresence()
            }
            appClosed = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: w)
        }
    }

    /// Hidden during a full-screen video, unless Sidekick is busy (listening, thinking, speaking…), an alert like the volume
    /// level is showing, or the panel is open (hovering the notch or ⌃⌘A still opens it there).
    func applyPresence() {
        // During a full-screen video only what you'd otherwise miss shows: volume, brightness, timers… (not music or the idle notch).
        let show = !(fullscreen || appInNotch) || ui.isOpen || ui.activity != .none || ui.island?.alert != nil
        if show, !panel.isVisible { panel.orderFrontRegardless() }
        guard show == panelHidden else { return }
        panelHidden = !show
        Log.app.notice("notch \(show ? "shown" : "hidden", privacy: .public)")
        // The window is never taken off screen: hidden means transparent, which lets clicks through too. Ordering it out
        // and back in during a full-screen switch can pin it to a single Space, where it then "opens" out of sight.
        // (Never set ignoresMouseEvents, not even to false: from then on the clear parts beside the notch take clicks
        // meant for the menu bar, for as long as the window lives.)
        if !show { dwell?.cancel(); dwell = nil }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = show ? 0.2 : 0.25
            panel.animator().alphaValue = show ? 1 : 0
        }
    }

    // MARK: Self-check

    private var offScreenTicks = 0
    private var nextRepair = Date.distantPast
    private var repairBackoff: TimeInterval = 2

    /// Every half second: is the notch window really on the Space you're looking at? If macOS dropped it (or it got
    /// pinned to another Space), it's rebuilt, so the notch can never stay dead until a restart.
    private func ensurePanelOnScreen() {
        guard !ui.poppedOut else { return }
        if panel.isVisible && panel.isOnActiveSpace {
            offScreenTicks = 0
            repairBackoff = 2
            return
        }
        offScreenTicks += 1
        guard offScreenTicks >= 2, Date() >= nextRepair else { return }   // ignore the Space-switch animation
        offScreenTicks = 0
        nextRepair = Date().addingTimeInterval(repairBackoff)
        repairBackoff = min(repairBackoff * 2, 60)
        Log.app.error("notch window wasn't on the current Space (visible: \(self.panel.isVisible, privacy: .public)); rebuilt it")
        rebuildPanel()
    }

    /// A fresh window with the same content, frame and state; the old one is removed.
    private func rebuildPanel() {
        let old = panel
        let fresh = NotchPanel()
        let view = old.contentView
        old.contentView = NSView()
        fresh.contentView = view
        fresh.setFrame(old.frame, display: false)
        fresh.alphaValue = panelHidden ? 0 : 1
        fresh.orderFrontRegardless()
        old.orderOut(nil)
        panel = fresh
    }

    func content() -> AnyView { makeContent(self) }

    static func preferredScreen() -> NSScreen {
        NSScreen.notched
    }

    func start() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.mouseMoved() }
            return e
        }) { monitors.append(l) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel, e.keyCode == 53 else { return e }   // Esc closes
            MainActor.assumeIsolated { self.close() }
            return nil
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        watchFullscreen()
    }

    private var layout = NSScreen.realLayout

    private func screensChanged() {
        let now = NSScreen.realLayout
        guard now != layout else { return }   // only the hidden display came or went
        layout = now
        screen = Self.preferredScreen()
        geometry = NotchGeometry.forScreen(screen)
        ui.notch = geometry.rect.size
        resizePanel(frame(for: ui.isOpen ? ui.targetSize : closedFrameSize))
    }

    // MARK: Hover

    private func mouseMoved() {
        if hoverPoll == nil { updateHoverPolling() }
        guard !ui.poppedOut else { return }
        let p = NSScreen.pointer
        if !ui.isOpen {
            // Also during a full-screen video: the resting notch is hidden there, but hovering it still opens the panel.
            if hoverEnabled(), !appInNotch, geometry.isHotspot(p, screenTop: screen.frame.maxY) {
                if dwell == nil {
                    let w = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.dwell = nil
                        if self.geometry.isHotspot(NSScreen.pointer, screenTop: self.screen.frame.maxY) {
                            Log.app.notice("notch opened by hover\(self.fullscreen ? " (full-screen video)" : "", privacy: .public), on this Space: \(self.panel.isOnActiveSpace, privacy: .public)")
                            if self.ui.hubTab == .chat { self.ui.hubTab = .home }
                            self.open(.peek)
                        }
                    }
                    dwell = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.dwellTime, execute: w)
                }
            } else {
                dwell?.cancel(); dwell = nil
            }
            return
        }
        // Open: close after the pointer has been outside for the grace period.
        let inside = panel.frame.insetBy(dx: -8, dy: -8).contains(p)
        if inside {
            leave?.cancel(); leave = nil
        } else if leave == nil, shouldAutoClose {
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.leave = nil
                if !self.panel.frame.insetBy(dx: -8, dy: -8).contains(NSScreen.pointer), self.shouldAutoClose { self.close() }
            }
            leave = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.graceTime, execute: w)
        }
    }

    var shouldAutoClose: Bool {
        !(ui.pinned || isTyping || ui.menuOpen || (isStreaming() && ui.userScrolledUp))
    }

    /// True while the panel is key and a text view (field editor) has focus — never stale.
    var isTyping: Bool {
        panel.isKeyWindow && panel.firstResponder is NSTextView
    }

    // MARK: Open / close / resize

    func toggle() {
        if ui.isOpen { close(); return }
        ui.hubTab = .chat
        open(.compact, focus: true)
    }

    /// Switch hub tabs: Chat grows into the full chat panel; every other tab uses the hub size.
    func select(_ tab: HubTab) {
        guard tab != ui.hubTab || (tab == .chat) != (ui.size == .compact || ui.size == .expanded) else { return }
        if tab != .home { ui.hubCamera = false }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) { ui.hubTab = tab }
        if tab == .chat {
            if ui.size == .peek || !ui.isOpen { open(.compact, focus: true) }
        } else if ui.size != .peek {
            open(.peek)
        }
    }

    /// Text fields in the hub (notes, snippets, search) need the panel to take keyboard focus.
    func makeKeyForTyping() { panel.makeKey() }

    func open(_ size: NotchUIState.Size, focus: Bool = false) {
        guard !ui.poppedOut else { popoutWindow?.makeKeyAndOrderFront(nil); return }
        shrinkWork?.cancel()
        foldWork?.cancel(); foldWork = nil   // opened again while it was closing
        onOpen?()
        defer { applyPresence() }
        let target = size == .compact && ui.size == .expanded ? .expanded : size
        let from = ui.targetSize
        let to: CGSize = {
            switch target {
            case .peek: ui.peekSize
            case .compact: NotchUIState.compactSize
            case .expanded: ui.expandedSize
            case .closed: closedFrameSize
            }
        }()
        // Window grows first (max of both sizes), the shape springs inside it.
        resizePanel(frame(for: CGSize(width: max(from.width, to.width), height: max(from.height, to.height))))
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            ui.contentSize = to
            ui.contentMounted = true
        }
        let opening = !ui.isOpen
        if opening { NotchUIState.lastOpened = Date() }
        // Opening from the notch: grow the shape first, then ease the content in. Switching sizes while open
        // (hub ↔ chat) just morphs the shape; the content stays visible.
        withAnimation(opening ? Motion.notchOpen : Motion.smooth) { ui.size = target }
        if opening || !ui.contentVisible {
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.notchContentDelay) { [weak self] in
                guard let self, self.ui.isOpen else { return }
                withAnimation(Motion.notchContentIn) { self.ui.contentVisible = true }
            }
        }
        scheduleShrink(to: to, after: opening ? 0.75 : 0.5)
        // (Never in demo mode: the README capture runs offscreen while you work, and must not take your typing.)
        if focus || target != .peek, !DemoMode.active {
            panel.makeKey()
        }
        if focus, target != .peek { ui.wantsTyping = true }
    }

    func close() {
        guard ui.isOpen else { return }
        leave?.cancel(); leave = nil
        // Content fades out first, then the shape folds back into the notch.
        withAnimation(Motion.notchContentOut) { ui.contentVisible = false }
        foldWork?.cancel()
        let fold = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.foldWork = nil
            withAnimation(Motion.notchClose) { self.ui.size = .closed }
            self.scheduleShrink(to: self.closedFrameSize, after: 0.65)
            self.lastClosedFrame = self.closedFrameSize
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.applyPresence() }
        }
        foldWork = fold
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: fold)
        ui.inputFocused = false
        ui.wantsTyping = false
        panel.resignKey()
    }

    /// After the spring settles, trim the window to the visible shape so nothing else is covered.
    private func scheduleShrink(to size: CGSize, after delay: Double = 0.5) {
        shrinkWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.resizePanel(self.frame(for: size))
        }
        shrinkWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// Edge-drag resizing (switches to the remembered "expanded" size).
    func resize(by delta: CGSize, from start: CGSize) {
        let vf = screen.visibleFrame
        let w = min(max(start.width + delta.width, NotchUIState.minSize.width), vf.width - 40)
        let h = min(max(start.height + delta.height, NotchUIState.minSize.height), vf.height - 20)
        ui.expandedSize = CGSize(width: w, height: h)
        ui.contentSize = ui.expandedSize
        ui.size = .expanded
        shrinkWork?.cancel()
        resizePanel(frame(for: ui.expandedSize))
    }

    func resetSize() {
        ui.expandedSize = CGSize(width: 900, height: 640)
        open(.compact)
    }

    /// Resizes the (transparent) panel without a visible jump. The panel grows on both sides of the notch, so its
    /// left edge moves; if a frame were drawn before SwiftUI re-centres the content, everything would flash from the
    /// left. So: hold screen updates, resize, lay out synchronously, then draw once.
    private func resizePanel(_ rect: CGRect) {
        guard panel.frame != rect else { return }
        panel.disableScreenUpdatesUntilFlush()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(rect, display: false)
        panel.contentView?.needsLayout = true
        panel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
        panel.displayIfNeeded()
    }

    private func frame(for size: CGSize) -> CGRect {
        CGRect(x: geometry.rect.midX - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
    }

    // MARK: Pop-out

    func popOut() {
        guard !ui.poppedOut else { return }
        close()
        ui.poppedOut = true
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 600),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "sidekick"
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NotchUIState.minSize
        w.contentView = NSHostingView(rootView: content().environment(\.notchPoppedOut, true))
        w.setFrameAutosaveName("SidekickPopout")
        if w.frame.origin == .zero { w.center() }
        popoutCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tuckBack(closing: true) }
        }
        popoutWindow = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        UserDefaults.standard.set(true, forKey: "notch.poppedOut")
    }

    func tuckBack(closing: Bool = false) {
        guard ui.poppedOut else { return }
        ui.poppedOut = false
        UserDefaults.standard.set(false, forKey: "notch.poppedOut")
        if let popoutCloseObserver { NotificationCenter.default.removeObserver(popoutCloseObserver) }
        popoutCloseObserver = nil
        if !closing { popoutWindow?.close() }
        popoutWindow = nil
        open(.compact)
    }

    func restorePopOutIfNeeded() {
        if UserDefaults.standard.bool(forKey: "notch.poppedOut") { popOut() }
    }
}

/// Non-activating, borderless panel above the menu bar. Becomes key only for typing.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct PoppedOutKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var notchPoppedOut: Bool {
        get { self[PoppedOutKey.self] }
        set { self[PoppedOutKey.self] = newValue }
    }
}
