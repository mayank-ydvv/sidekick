import AppKit
import AVFoundation
import EventKit
import SwiftUI
import UniformTypeIdentifiers

/// The panels of the notch hub. Left of the camera: home, chat, notes. Right: clipboard, tray and a small gear.
/// The timer opens from its card on home; the camera mirror from the gear page.
enum HubTab: String, CaseIterable, Identifiable {
    case home, chat, notes, timer, snippets, tray, settings
    var id: String { rawValue }
    var title: String { self == .snippets ? "clipboard" : rawValue }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .chat: "bubble.left.fill"
        case .notes: "note.text"
        case .timer: "clock.fill"
        case .snippets: "doc.on.doc.fill"
        case .tray: "tray.fill"
        case .settings: "gearshape.fill"
        }
    }
    static let left: [HubTab] = [.home, .chat, .notes]
    static let right: [HubTab] = [.snippets, .tray]
    /// Pages opened from inside another tab; the tab bar shows their parent as selected.
    var parent: HubTab { switch self { case .timer: .home; default: self } }
}

enum HubStyle {
    static let card = Color.white.opacity(0.075)
    static let cardHi = Color.white.opacity(0.12)
    static let stroke = Color.white.opacity(0.06)
    static let radius: CGFloat = Theme.Radius.card
    static let size = CGSize(width: 760, height: 200)   // below the notch band
}

/// Tab bar in the notch band: tabs left and right of the camera, nothing under it.
struct HubTabBar: View {
    @Bindable var ui: NotchUIState
    let controller: NotchController

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) { ForEach(HubTab.left) { tab($0) } }
                .padding(.leading, 20)
            Spacer(minLength: ui.notch.width + 16)
            HStack(spacing: 6) {
                ForEach(HubTab.right) { tab($0) }
                gearButton
            }
            .padding(.trailing, 20)
        }
        .frame(height: ui.notch.height)
    }

    private func tab(_ t: HubTab) -> some View {
        let selected = ui.hubTab.parent == t
        return Button { controller.select(t) } label: {
            HStack(spacing: 5) {
                Image(systemName: t.symbol).font(.system(size: 12, weight: .semibold))
                if selected { Text(t.title).font(.ui(.small, weight: .semibold)).lineLimit(1) }
            }
            .padding(.horizontal, selected ? 11 : 9)
            .frame(height: 24)
            .background(Capsule().fill(selected ? Color.white.opacity(0.18) : Color.white.opacity(0.07)))
            .foregroundStyle(selected ? .white : .white.opacity(0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(t.title)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selected)
    }

    /// Settings page: icon only, a little apart from the tabs.
    private var gearButton: some View {
        let selected = ui.hubTab == .settings
        return Button { controller.select(.settings) } label: {
            Image(systemName: "gearshape.fill").font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 24)
                .foregroundStyle(.white.opacity(selected ? 1 : 0.6))
                .background(Circle().fill(selected ? Color.white.opacity(0.18) : .clear))
        }
        .buttonStyle(.plain).help("notch settings").padding(.leading, 4)
    }
}

/// Body of the hub for the selected tab.
struct HubContent: View {
    @Bindable var ui: NotchUIState
    let controller: NotchController
    let services: HubServices

    var body: some View {
        Group {
            switch ui.hubTab {
            case .home, .chat: HomeTab(ui: ui, services: services, controller: controller)
            case .notes: NotesTab(notes: services.notes, controller: controller)
            case .timer: TimerTab(store: ui.island!.timers) { controller.select(.home) }
            case .snippets: SnippetsTab(snippets: services.snippets, clipboard: services.clipboard, controller: controller)
            case .tray: TrayTab(shelf: ui.island!.shelf, dropping: ui.island?.dragActive ?? false)
            case .settings: HubSettingsTab(ui: ui, controller: controller)
            }
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 14)
        .frame(width: HubStyle.size.width, height: HubStyle.size.height, alignment: .top)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // Switching tabs: a soft crossfade with a hint of scale.
        .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.98, anchor: .top)),
                                removal: .opacity))
        .id(ui.hubTab)
    }
}

// MARK: - Home

private struct HomeTab: View {
    @Bindable var ui: NotchUIState
    let services: HubServices
    let controller: NotchController

    var body: some View {
        HStack(spacing: 10) {
            MusicCard(np: ui.island!.nowPlaying)
            Group {
                if ui.hubCamera { CameraCard(camera: services.camera) { ui.hubCamera = false } }
                else if let live = liveItem { LiveCard(item: live, hub: ui.island!) }
                else {
                    VStack(spacing: 8) {
                        WeatherCard(weather: services.weather)
                        TimerCard(store: ui.island!.timers) { controller.select(.timer) }
                    }
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            CalendarCard(meeting: ui.island?.meeting)
        }
        .onAppear { services.weather.start() }
    }

    /// A call or screen recording takes the middle card while it lasts.
    private var liveItem: IslandLive? {
        ui.island?.live.first { item in
            switch item { case .call, .recording, .notes: true; default: false }
        }
    }
}

private struct MusicCard: View {
    let np: NowPlayingService

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                MediaArt(track: np.track, size: 46, radius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(np.track?.artist.isEmpty == false ? np.track!.artist : (np.track == nil ? "nothing playing" : " "))
                        .font(.ui(.caption)).foregroundStyle(.black.opacity(0.5)).lineLimit(1)
                    Text(np.track?.title ?? "play music or a video")
                        .font(.ui(.small, weight: .semibold)).foregroundStyle(.black).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(.white))
            .contentShape(Rectangle())
            .onTapGesture { if NotchUIState.controlsArmed() { np.openSource() } }
            .help(np.track == nil ? "" : "go to what's playing")
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    pill("backward.fill") { np.send(.previous) }
                    pill("forward.fill") { np.send(.next) }
                }
                .background(Capsule().fill(HubStyle.cardHi))
                pill(np.track?.playing == true ? "pause.fill" : "play.fill") { np.togglePlayPause() }
                    .background(Capsule().fill(HubStyle.cardHi))
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 40)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
        .disabled(np.track == nil)
    }

    private func pill(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: { if NotchUIState.controlsArmed() { action() } }) {
            Image(systemName: symbol).font(.system(size: 14, weight: .bold)).frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WeatherCard: View {
    let weather: WeatherService

    var body: some View {
        HStack(spacing: 10) {
            if let n = weather.now {
                let d = WeatherService.describe(n.code)
                Image(systemName: d.symbol).symbolRenderingMode(.multicolor).font(.system(size: 26))
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(Int(n.temp.rounded()))°").font(.ui(.large, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(n.city.isEmpty ? d.label : "\(d.label) · \(n.city.lowercased())")
                        .font(.ui(.caption)).foregroundStyle(Theme.dimText).lineLimit(1)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("↑\(Int(n.high.rounded()))°").font(.ui(.caption, weight: .medium))
                    Text("↓\(Int(n.low.rounded()))°").font(.ui(.caption)).foregroundStyle(Theme.dimText)
                }
                .monospacedDigit()
            } else {
                Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 22))
                Text(weather.status).font(.ui(.caption)).foregroundStyle(Theme.dimText).lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
    }
}

/// Home's timer card: the countdown (or stopwatch) at a glance with play/pause; tap it for presets and the stopwatch.
private struct TimerCard: View {
    let store: TimerStore
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: store.timer == nil && store.stopwatch != nil ? "stopwatch.fill" : "timer")
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(running ? IslandColor.orange : .white)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(clock).font(.ui(.large, weight: .bold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(running ? IslandColor.orange : .white)
                        }
                        Text(caption).font(.ui(.caption)).foregroundStyle(Theme.dimText).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("open the timer")
            Button(action: playPause) {
                Image(systemName: running ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .bold))
                    .frame(width: 34, height: 34).background(Circle().fill(HubStyle.cardHi))
            }
            .buttonStyle(.plain).help(running ? "pause" : "start a 10 minute timer")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
    }

    private var running: Bool { store.timer?.running ?? store.stopwatch?.running ?? false }

    private var clock: String {
        if let t = store.timer { return TimerStore.clock(t.remaining()) }
        if let w = store.stopwatch { return TimerStore.clock(w.elapsed()) }
        return TimerStore.clock(600)
    }

    private var caption: String {
        if let t = store.timer { return t.running ? "timer running" : "timer paused" }
        if let w = store.stopwatch { return w.running ? "stopwatch running" : "stopwatch paused" }
        return "tap for presets"
    }

    private func playPause() {
        if let t = store.timer { t.running ? store.pauseTimer() : store.resumeTimer(); return }
        if let w = store.stopwatch { w.running ? store.stopwatchPause() : store.stopwatchStart(); return }
        store.startTimer(seconds: 600)
    }
}

private struct CalendarCard: View {
    let meeting: (title: String, start: Date, joinURL: URL?)?
    @State private var next: (title: String, time: String)?

    var body: some View {
        VStack(spacing: 8) {
            weekStrip
            HStack(spacing: 8) {
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 14, weight: .bold)).frame(width: 40, height: 40)
                        .background(Capsule().fill(HubStyle.cardHi))
                }
                .buttonStyle(.plain).help("open calendar")
                eventPill
            }
            .frame(height: 40)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
        .onAppear(perform: loadNext)
    }

    private var weekStrip: some View {
        let cal = Calendar.current, today = Date()
        let days = (-3...3).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
        let df = DateFormatter()
        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { d in
                if cal.isDateInToday(d) {
                    VStack(spacing: 0) {
                        Text({ df.dateFormat = "MMM, EEE"; return df.string(from: d).lowercased() }()).font(.ui(.caption, weight: .medium))
                            .foregroundStyle(.black.opacity(0.55))
                        Text("\(cal.component(.day, from: d))").font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(.black)
                    }
                    .frame(width: 64, height: 62)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(.white))
                } else {
                    Text("\(cal.component(.day, from: d))").font(.ui(.small, weight: .medium)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(Color.black.opacity(0.25)))
    }

    @ViewBuilder private var eventPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar").font(.system(size: 11))
            VStack(alignment: .leading, spacing: 0) {
                Text(meeting?.title ?? next?.title ?? "no more events today").font(.ui(.caption, weight: .semibold)).lineLimit(1)
                if let m = meeting {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        Text("in \(max(1, Int(ceil(m.start.timeIntervalSince(ctx.date) / 60)))) min").font(.ui(.caption)).foregroundStyle(.secondary)
                    }
                } else if let t = next?.time {
                    Text(t).font(.ui(.caption)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let url = meeting?.joinURL {
                Button("join") { NSWorkspace.shared.open(url) }.buttonStyle(IslandPillButton(color: IslandColor.green))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(HubStyle.cardHi))
    }

    private func loadNext() {
        if DemoMode.active { next = ("design review", "3:30 pm"); return }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        // Off the main thread: asking the calendar takes a moment, just when the notch is opening.
        Task {
            next = await Task.detached(priority: .userInitiated) { () -> (title: String, time: String)? in
                let store = AppleTools.store, now = Date()
                let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now
                let e = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
                    .filter { $0.endDate > now }.sorted { $0.startDate < $1.startDate }.first
                guard let e else { return nil }
                let tf = DateFormatter(); tf.timeStyle = .short
                return (e.title ?? "event", e.isAllDay ? "all-day" : tf.string(from: e.startDate))
            }.value
        }
    }
}

private struct LiveCard: View {
    let item: IslandLive
    let hub: IslandHub

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch item {
            case .call(let app, let since):
                Image(systemName: "phone.fill").font(.system(size: 22)).foregroundStyle(IslandColor.green)
                Text("\(app) call").font(.ui(.title, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(TimerStore.clock(ctx.date.timeIntervalSince(since))).font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(IslandColor.green)
                }
                if hub.notesSince == nil {
                    Button("take notes") { hub.onNotes?(true) }.buttonStyle(IslandPillButton(color: IslandColor.purple))
                }
            case .notes(let since):
                Image(systemName: "note.text").font(.system(size: 22)).foregroundStyle(IslandColor.red)
                Text("taking notes").font(.ui(.title, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(TimerStore.clock(ctx.date.timeIntervalSince(since))).font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(IslandColor.red)
                }
                Button("stop & write notes") { hub.onNotes?(false) }.buttonStyle(IslandPillButton(color: IslandColor.red))
            case .recording:
                Image(systemName: "record.circle").font(.system(size: 22)).foregroundStyle(IslandColor.red)
                Text("screen recording").font(.ui(.title, weight: .semibold))
                Button("stop recording") { Task { await TextInserter.keystroke(53, [.maskCommand, .maskControl]) } }
                    .buttonStyle(IslandPillButton(color: IslandColor.red))
            default: EmptyView()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
    }
}

private struct CameraCard: View {
    let camera: CameraMirror
    let close: () -> Void
    @State private var saved = false

    var body: some View {
        ZStack(alignment: .bottom) {
            CameraPreview(camera: camera)
                .clipShape(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous))
            HStack(spacing: 10) {
                Button { camera.snap() } label: {
                    Image(systemName: saved ? "checkmark" : "camera.fill").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 30)
                        .background(Circle().fill(.ultraThinMaterial))
                }.buttonStyle(.plain).help("take a photo (saved to pictures › sidekick)")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 30)
                        .background(Circle().fill(.ultraThinMaterial))
                }.buttonStyle(.plain)
            }
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            camera.onSaved = { _ in saved = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { saved = false } }
            camera.start()
        }
        .onDisappear { camera.stop() }
    }
}

private struct CameraPreview: NSViewRepresentable {
    let camera: CameraMirror
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: camera.session)
        layer.videoGravity = .resizeAspectFill
        camera.mirrorPreview()
        v.layer = layer
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

// MARK: - Notes

private struct NotesTab: View {
    let notes: QuickNotes
    let controller: NotchController
    @State private var search = ""
    @State private var newestFirst = true
    @State private var editing: QuickNotes.Note?
    @State private var searching = false

    var body: some View {
        if let n = editing {
            NoteEditor(note: n, notes: notes, controller: controller) { editing = nil }
        } else {
            ZStack(alignment: .bottom) {
                ScrollView(showsIndicators: false) {
                    let list = notes.sorted(search: search, newestFirst: newestFirst)
                    if list.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "note.text").font(.system(size: 26)).foregroundStyle(.secondary)
                            Text(search.isEmpty ? "no notes yet — press + to write one" : "no notes match “\(search)”")
                                .font(.ui(.small)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(list) { n in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text.fill").font(.system(size: 11))
                                    Text(n.title).font(.ui(.small, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Menu {
                                        Button("delete", role: .destructive) { notes.remove(n) }
                                    } label: { Image(systemName: "ellipsis") }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                }
                                Text(n.body.isEmpty ? "empty note" : n.body).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .frame(height: 70, alignment: .top)
                            .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.card))
                            .contentShape(Rectangle())
                            .onTapGesture { editing = n }
                        }
                    }
                    .padding(.bottom, 46)
                }
                HStack(spacing: 2) {
                    if searching {
                        TextField("search notes", text: $search).textFieldStyle(.plain).font(.ui(.small)).frame(width: 140)
                            .padding(.leading, 10)
                            .onAppear { controller.makeKeyForTyping() }
                    }
                    barButton("magnifyingglass") { searching.toggle(); if !searching { search = "" } }
                    barButton(newestFirst ? "clock.arrow.circlepath" : "textformat") { newestFirst.toggle() }
                        .help(newestFirst ? "sorted by date" : "sorted by title")
                    barButton("plus") { editing = notes.create() }
                }
                .padding(4)
                .background(Capsule().fill(Color(white: 0.16)).shadow(color: .black.opacity(0.4), radius: 8, y: 2))
            }
        }
    }

    private func barButton(_ s: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: s).font(.system(size: 12.5, weight: .semibold)).frame(width: 34, height: 28)
                .background(Capsule().fill(HubStyle.cardHi))
        }.buttonStyle(.plain)
    }
}

private struct NoteEditor: View {
    @State var note: QuickNotes.Note
    let notes: QuickNotes
    let controller: NotchController
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { save(); done() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)).frame(width: 28, height: 26)
                        .background(Capsule().fill(HubStyle.cardHi))
                }.buttonStyle(.plain)
                TextField("title", text: $note.title).textFieldStyle(.plain).font(.ui(.title, weight: .semibold))
                Spacer()
                Button(role: .destructive) { notes.remove(note); done() } label: {
                    Image(systemName: "trash").font(.system(size: 12)).frame(width: 28, height: 26)
                        .background(Capsule().fill(HubStyle.cardHi))
                }.buttonStyle(.plain)
            }
            TextEditor(text: $note.body)
                .font(.ui(.small)).scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.card))
        }
        .onAppear { controller.makeKeyForTyping() }
        .onChange(of: note) { _, n in notes.update(n) }
        .onDisappear(perform: save)
    }

    private func save() {
        if note.title.trimmingCharacters(in: .whitespaces).isEmpty, note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes.remove(note)
        } else if notes.notes.first(where: { $0.id == note.id }).map({ $0.title != note.title || $0.body != note.body }) == true {
            notes.update(note)   // only when something changed: just reading a note doesn't move it to the top
        }
    }
}

// MARK: - Timer

private struct TimerTab: View {
    let store: TimerStore
    let back: () -> Void
    @State private var stopwatchMode = false
    @State private var chosen: TimeInterval = 600
    static let presets: [TimeInterval] = [120, 600, 900, 1800, 3600, 7200]

    var body: some View {
        HStack(spacing: 10) {
            VStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: stopwatchMode ? 0.1 : 1)) { _ in
                    Text(display).font(.system(size: 50, weight: .bold, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .foregroundStyle(running ? IslandColor.orange : .white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 8) {
                    big(running ? "pause.fill" : "play.fill", action: playPause)
                    big(stopwatchMode ? "arrow.counterclockwise" : (store.timer == nil ? "plus" : "xmark"), action: secondary)
                }
                .frame(height: 44)
            }
            .padding(8)
            .frame(width: 330)
            .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: back) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)).frame(width: 36, height: 36)
                            .background(Circle().fill(HubStyle.card))
                    }
                    .buttonStyle(.plain).help("back to home")
                    HStack(spacing: 0) {
                        segment("timer", "countdown", !stopwatchMode) { stopwatchMode = false }
                        segment("stopwatch", "stopwatch", stopwatchMode) { stopwatchMode = true }
                    }
                    .padding(3)
                    .background(Capsule().fill(HubStyle.card))
                }
                if stopwatchMode {
                    Text("the stopwatch keeps running in the notch while you work.")
                        .font(.ui(.small)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.card))
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(Self.presets, id: \.self) { p in
                            Button { chosen = p; store.startTimer(seconds: p) } label: {
                                Text(TimerStore.clock(p)).font(.ui(.title, weight: .bold, design: .rounded)).monospacedDigit()
                                    .frame(maxWidth: .infinity).frame(height: 48)
                                    .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
                                        .fill(chosen == p && store.timer != nil ? HubStyle.cardHi : HubStyle.card))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var running: Bool { stopwatchMode ? (store.stopwatch?.running ?? false) : (store.timer?.running ?? false) }

    private var display: String {
        if stopwatchMode {
            let e = store.stopwatch?.elapsed() ?? 0
            let t = Int(e)
            return String(format: "%d:%02d.%d", t / 60, t % 60, Int((e - Double(t)) * 10))
        }
        return TimerStore.clock(store.timer?.remaining() ?? chosen)
    }

    private func playPause() {
        if stopwatchMode { running ? store.stopwatchPause() : store.stopwatchStart(); return }
        if let t = store.timer { t.running ? store.pauseTimer() : store.resumeTimer() } else { store.startTimer(seconds: chosen) }
    }

    private func secondary() {
        if stopwatchMode { store.stopwatchReset(); return }
        if store.timer == nil { chosen += 60 } else { store.cancelTimer() }
    }

    private func big(_ s: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: s).font(.system(size: 16, weight: .bold)).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Capsule().fill(HubStyle.cardHi))
        }.buttonStyle(.plain)
    }

    private func segment(_ s: String, _ t: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(t, systemImage: s).font(.ui(.small, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(Capsule().fill(on ? HubStyle.cardHi : .clear))
                .foregroundStyle(on ? .white : .secondary)
        }.buttonStyle(.plain)
    }
}

// MARK: - Snippets & clipboard

private struct SnippetsTab: View {
    let snippets: SnippetStore
    let clipboard: ClipboardHistory
    let controller: NotchController
    @State private var copied: String?
    @State private var adding = false
    @State private var newTitle = ""
    @State private var newText = ""

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottom) {
                if adding { addForm } else { grid }
                if !adding {
                    Button { adding = true } label: {
                        Image(systemName: "plus").font(.system(size: 14, weight: .bold)).frame(width: 40, height: 30)
                            .background(Capsule().fill(Color(white: 0.2)).shadow(color: .black.opacity(0.4), radius: 6, y: 2))
                    }.buttonStyle(.plain).help("new snippet")
                }
            }
            .frame(width: 430)
            history
        }
        .overlay(alignment: .top) {
            if let copied {
                Label(copied, systemImage: "checkmark.circle.fill").font(.ui(.small, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(.white)).foregroundStyle(.black)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var grid: some View {
        ScrollView(showsIndicators: false) {
            if snippets.items.isEmpty {
                Text("save text you paste often — your address, links, ids — and copy it with one click.")
                    .font(.ui(.small)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 40).padding(.horizontal, 30)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(snippets.items) { s in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: s.symbol).font(.system(size: 11))
                            Text(s.title).font(.ui(.small, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                            Menu { Button("delete", role: .destructive) { snippets.remove(s) } } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                        Text(s.text).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.card))
                    .contentShape(Rectangle())
                    .onTapGesture { snippets.copy(s); flash("copied \(s.title)") }
                }
            }
            .padding(.bottom, 40)
        }
    }

    private var addForm: some View {
        VStack(spacing: 8) {
            TextField("name (e.g. home address)", text: $newTitle).textFieldStyle(.plain).font(.ui(.body, weight: .semibold))
                .padding(8).background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(HubStyle.card))
            TextField("text to copy", text: $newText, axis: .vertical).textFieldStyle(.plain).font(.ui(.small)).lineLimit(3...4)
                .padding(8).background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(HubStyle.card))
            HStack {
                Button("cancel") { adding = false; newTitle = ""; newText = "" }.buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                Button("save") { snippets.add(title: newTitle, text: newText); adding = false; newTitle = ""; newText = "" }
                    .buttonStyle(IslandPillButton(color: .white)).disabled(newText.isEmpty)
            }
        }
        .onAppear { controller.makeKeyForTyping() }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("clipboard", systemImage: "list.clipboard").font(.ui(.small, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if !clipboard.items.isEmpty {
                    Button("clear") { clipboard.clear() }.buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.secondary)
                }
            }
            ScrollView(showsIndicators: false) {
                if clipboard.items.isEmpty {
                    Text("things you copy show up here (cleared when sidekick quits; passwords are never kept).")
                        .font(.ui(.caption)).foregroundStyle(.secondary).padding(.top, 20)
                }
                VStack(spacing: 6) {
                    ForEach(clipboard.items) { item in
                        Text(item.text.replacingOccurrences(of: "\n", with: " ")).font(.ui(.small)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous).fill(HubStyle.card))
                            .contentShape(Rectangle())
                            .onTapGesture { clipboard.copy(item); flash("copied") }
                            .contextMenu {
                                Button("save as snippet") { snippets.add(title: "", text: item.text) }
                                Button("remove", role: .destructive) { clipboard.remove(item) }
                            }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card.opacity(0.6)))
    }

    private func flash(_ text: String) {
        withAnimation(.spring(response: 0.3)) { copied = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation(.easeOut) { copied = nil } }
    }
}

// MARK: - Tray

private struct TrayTab: View {
    let shelf: FileShelf
    let dropping: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { shelf.airDrop() } label: {
                VStack(spacing: 8) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 58, height: 58)
                        .background(Circle().fill(LinearGradient(colors: [Color(red: 0.2, green: 0.6, blue: 1), Color(red: 0.0, green: 0.4, blue: 0.95)],
                                                                 startPoint: .top, endPoint: .bottom)))
                    Text("airdrop").font(.ui(.body, weight: .semibold))
                    Text(shelf.items.isEmpty ? "add files first" : "send \(shelf.items.count) file\(shelf.items.count == 1 ? "" : "s")")
                        .font(.ui(.caption)).foregroundStyle(.secondary)
                }
                .frame(width: 170).frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
            }
            .buttonStyle(.plain).disabled(shelf.items.isEmpty)

            Group {
                if shelf.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.fill").font(.system(size: 20))
                        Text("files tray").font(.ui(.body, weight: .semibold))
                        HStack(spacing: 3) {
                            Text("drag and drop files or").foregroundStyle(.secondary)
                            Button("upload") { pick() }.buttonStyle(.plain).underline().foregroundStyle(IslandColor.blue)
                        }.font(.ui(.caption))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(shelf.items, id: \.self) { url in
                                VStack(spacing: 4) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 48, height: 48)
                                    Text(url.lastPathComponent).font(.ui(.caption)).lineLimit(2).multilineTextAlignment(.center).frame(width: 74)
                                }
                                .help(url.path)
                                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                                .contextMenu {
                                    Button("open") { NSWorkspace.shared.open(url) }
                                    Button("show in finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                    Button("remove from tray") { shelf.remove(url) }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 6) {
                            Button { pick() } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("add files")
                            Button { shelf.clear() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("clear tray")
                        }
                        .font(.ui(.caption, weight: .bold)).foregroundStyle(.secondary).padding(10)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card)
                    .overlay(RoundedRectangle(cornerRadius: HubStyle.radius - 4, style: .continuous)
                        .strokeBorder(Color.white.opacity(dropping ? 0.7 : 0.18), lineWidth: dropping ? 2 : 1.2).padding(6))
            )
        }
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        let urls = FilePicker.run(p)
        if !urls.isEmpty { shelf.add(urls) }
    }
}

// MARK: - Settings (quick)

private struct HubSettingsTab: View {
    @Bindable var ui: NotchUIState
    let controller: NotchController

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 8) {
                toggle("music.note", "now playing & media keys", bind(\.islandMedia))
                toggle("timer", "timers & meetings", bind(\.islandTimers))
                toggle("bolt.fill", "battery, calls & recording", bind(\.islandSystem))
            }
            VStack(spacing: 8) {
                toggle("tray.fill", "file tray", bind(\.islandShelf))
                toggle("cursorarrow.rays", "open on hover", bind(\.peekOnHover))
                HStack(spacing: 8) {
                    Button {
                        controller.select(.home)
                        withAnimation(Motion.snappy) { ui.hubCamera = true }
                    } label: {
                        Label("camera mirror", systemImage: "camera.fill").font(.ui(.small, weight: .semibold)).lineLimit(1)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.cardHi))
                    }.buttonStyle(.plain)
                    settingsButton("gearshape.fill", "all settings…", tab: nil)
                }
            }
        }
    }

    private func settingsButton(_ symbol: String, _ title: String, tab: String?) -> some View {
        Button { controller.openSettings?(tab) } label: {
            Label(title, systemImage: symbol).font(.ui(.small, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.cardHi))
        }.buttonStyle(.plain)
    }

    private func bind(_ kp: WritableKeyPath<SettingsData, Bool>) -> Binding<Bool>? {
        guard let s = controller.settings else { return nil }
        return Binding(get: { s.data[keyPath: kp] }, set: { s.data[keyPath: kp] = $0 })
    }

    private func toggle(_ symbol: String, _ title: String, _ binding: Binding<Bool>?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 18)
            Text(title).font(.ui(.small, weight: .medium))
            Spacer()
            if let binding { Toggle("", isOn: binding).toggleStyle(.switch).controlSize(.small).labelsHidden() }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(HubStyle.card))
    }
}
