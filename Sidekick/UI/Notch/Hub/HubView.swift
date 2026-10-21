import AppKit
import AVFoundation
import EventKit
import SwiftUI
import UniformTypeIdentifiers

/// The panels of the notch hub (Perch-style). Left of the camera: Home, Chat, Notes, Timer. Right: Snippets, Tray,
/// Camera, Settings.
enum HubTab: String, CaseIterable, Identifiable {
    case home, chat, notes, timer, snippets, tray, settings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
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
    static let left: [HubTab] = [.home, .chat, .notes, .timer]
    static let right: [HubTab] = [.snippets, .tray, .settings]
}

enum HubStyle {
    static let card = Color.white.opacity(0.075)
    static let cardHi = Color.white.opacity(0.12)
    static let stroke = Color.white.opacity(0.06)
    static let radius: CGFloat = 18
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
                cameraButton
                ForEach(HubTab.right) { tab($0) }
            }
            .padding(.trailing, 20)
        }
        .frame(height: ui.notch.height)
    }

    private func tab(_ t: HubTab) -> some View {
        let selected = ui.hubTab == t
        return Button { controller.select(t) } label: {
            HStack(spacing: 5) {
                Image(systemName: t.symbol).font(.system(size: 11.5, weight: .semibold))
                if selected { Text(label(t)).font(.system(size: 11.5, weight: .semibold)).lineLimit(1) }
            }
            .padding(.horizontal, selected ? 10 : 8)
            .frame(height: 24)
            .background(Capsule().fill(selected ? Color.white.opacity(0.18) : Color.white.opacity(0.07)))
            .foregroundStyle(selected ? .white : .white.opacity(0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(t.title)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selected)
    }

    /// Timer tab shows the live countdown while a timer runs.
    private func label(_ t: HubTab) -> String {
        if t == .timer, let timer = ui.island?.timers.timer { return TimerStore.clock(timer.remaining()) }
        return t.title
    }

    private var cameraButton: some View {
        Button {
            if ui.hubTab != .home { controller.select(.home) }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { ui.hubCamera.toggle() }
        } label: {
            Image(systemName: "camera.fill").font(.system(size: 11.5, weight: .semibold))
                .frame(width: 30, height: 24)
                .background(Capsule().fill(ui.hubCamera ? Color.white.opacity(0.18) : Color.white.opacity(0.07)))
                .foregroundStyle(.white.opacity(ui.hubCamera ? 1 : 0.75))
        }
        .buttonStyle(.plain).help("Camera mirror")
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
            case .home, .chat: HomeTab(ui: ui, services: services)
            case .notes: NotesTab(notes: services.notes, controller: controller)
            case .timer: TimerTab(store: ui.island!.timers)
            case .snippets: SnippetsTab(snippets: services.snippets, clipboard: services.clipboard, controller: controller)
            case .tray: TrayTab(shelf: ui.island!.shelf, dropping: ui.island?.dragActive ?? false)
            case .settings: HubSettingsTab(controller: controller)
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

    var body: some View {
        HStack(spacing: 10) {
            MusicCard(np: ui.island!.nowPlaying)
            Group {
                if ui.hubCamera { CameraCard(camera: services.camera) { ui.hubCamera = false } }
                else if let live = liveItem { LiveCard(item: live, hub: ui.island!) }
                else { WeatherCard(weather: services.weather) }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            CalendarCard(meeting: ui.island?.meeting)
        }
        .onAppear { services.weather.start() }
    }

    /// A call or screen recording takes the middle card while it lasts.
    private var liveItem: IslandLive? {
        ui.island?.live.first { item in
            switch item { case .call, .recording: true; default: false }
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
                    Text(np.track?.artist.isEmpty == false ? np.track!.artist : (np.track == nil ? "Nothing playing" : " "))
                        .font(.system(size: 10.5)).foregroundStyle(.black.opacity(0.5)).lineLimit(1)
                    Text(np.track?.title ?? "Play music or a video")
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.black).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { np.openSourceApp() }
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
        VStack(alignment: .leading, spacing: 4) {
            if let n = weather.now {
                let d = WeatherService.describe(n.code)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Int(n.temp.rounded()))°C").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("↓\(Int(n.low.rounded()))°  ↑\(Int(n.high.rounded()))°").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: d.symbol).symbolRenderingMode(.multicolor).font(.system(size: 34))
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if !n.city.isEmpty { chip("location.fill", n.city) }
                    chip(d.symbol, d.label)
                }
            } else {
                Spacer()
                Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 28))
                Text(weather.status).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5))
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(HubStyle.cardHi))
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
                .buttonStyle(.plain).help("Open Calendar")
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
                        Text({ df.dateFormat = "MMM, EEE"; return df.string(from: d) }()).font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.black.opacity(0.55))
                        Text("\(cal.component(.day, from: d))").font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(.black)
                    }
                    .frame(width: 64, height: 62)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
                } else {
                    Text("\(cal.component(.day, from: d))").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.25)))
    }

    @ViewBuilder private var eventPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar").font(.system(size: 11))
            VStack(alignment: .leading, spacing: 0) {
                Text(meeting?.title ?? next?.title ?? "No more events today").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                if let m = meeting {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        Text("in \(max(1, Int(ceil(m.start.timeIntervalSince(ctx.date) / 60)))) min").font(.system(size: 9.5)).foregroundStyle(.secondary)
                    }
                } else if let t = next?.time {
                    Text(t).font(.system(size: 9.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let url = meeting?.joinURL {
                Button("Join") { NSWorkspace.shared.open(url) }.buttonStyle(IslandPillButton(color: IslandColor.green))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(HubStyle.cardHi))
    }

    private func loadNext() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let store = EKEventStore(), now = Date()
        let end = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400)
        let e = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
            .filter { $0.endDate > now }.sorted { $0.startDate < $1.startDate }.first
        guard let e else { next = nil; return }
        let tf = DateFormatter(); tf.timeStyle = .short
        next = (e.title ?? "Event", e.isAllDay ? "All-day" : tf.string(from: e.startDate))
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
                Text("\(app) call").font(.system(size: 14, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(TimerStore.clock(ctx.date.timeIntervalSince(since))).font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(IslandColor.green)
                }
            case .recording:
                Image(systemName: "record.circle").font(.system(size: 22)).foregroundStyle(IslandColor.red)
                Text("Screen recording").font(.system(size: 14, weight: .semibold))
                Button("Stop recording") { Task { await TextInserter.keystroke(53, [.maskCommand, .maskControl]) } }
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
            CameraPreview(session: camera.session)
                .clipShape(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous))
            HStack(spacing: 10) {
                Button { camera.snap() } label: {
                    Image(systemName: saved ? "checkmark" : "camera.fill").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 30)
                        .background(Circle().fill(.ultraThinMaterial))
                }.buttonStyle(.plain).help("Take a photo (saved to Pictures › Sidekick)")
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
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        // Mirror like a real mirror.
        layer.connection?.automaticallyAdjustsVideoMirroring = false
        layer.connection?.isVideoMirrored = true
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
                            Text(search.isEmpty ? "No notes yet — press + to write one" : "No notes match “\(search)”")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(list) { n in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text.fill").font(.system(size: 11))
                                    Text(n.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Menu {
                                        Button("Delete", role: .destructive) { notes.remove(n) }
                                    } label: { Image(systemName: "ellipsis") }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                }
                                Text(n.body.isEmpty ? "Empty note" : n.body).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .frame(height: 70, alignment: .top)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HubStyle.card))
                            .contentShape(Rectangle())
                            .onTapGesture { editing = n }
                        }
                    }
                    .padding(.bottom, 46)
                }
                HStack(spacing: 2) {
                    if searching {
                        TextField("Search notes", text: $search).textFieldStyle(.plain).font(.system(size: 12)).frame(width: 140)
                            .padding(.leading, 10)
                            .onAppear { controller.makeKeyForTyping() }
                    }
                    barButton("magnifyingglass") { searching.toggle(); if !searching { search = "" } }
                    barButton(newestFirst ? "clock.arrow.circlepath" : "textformat") { newestFirst.toggle() }
                        .help(newestFirst ? "Sorted by date" : "Sorted by title")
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
                TextField("Title", text: $note.title).textFieldStyle(.plain).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(role: .destructive) { notes.remove(note); done() } label: {
                    Image(systemName: "trash").font(.system(size: 12)).frame(width: 28, height: 26)
                        .background(Capsule().fill(HubStyle.cardHi))
                }.buttonStyle(.plain)
            }
            TextEditor(text: $note.body)
                .font(.system(size: 12.5)).scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(HubStyle.card))
        }
        .onAppear { controller.makeKeyForTyping() }
        .onChange(of: note) { _, n in notes.update(n) }
        .onDisappear(perform: save)
    }

    private func save() {
        if note.title.trimmingCharacters(in: .whitespaces).isEmpty, note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes.remove(note)
        } else { notes.update(note) }
    }
}

// MARK: - Timer

private struct TimerTab: View {
    let store: TimerStore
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
                HStack(spacing: 0) {
                    segment("timer", "Countdown", !stopwatchMode) { stopwatchMode = false }
                    segment("stopwatch", "Stopwatch", stopwatchMode) { stopwatchMode = true }
                }
                .padding(3)
                .background(Capsule().fill(HubStyle.card))
                if stopwatchMode {
                    Text("The stopwatch keeps running in the notch while you work.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HubStyle.card))
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(Self.presets, id: \.self) { p in
                            Button { chosen = p; store.startTimer(seconds: p) } label: {
                                Text(TimerStore.clock(p)).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit()
                                    .frame(maxWidth: .infinity).frame(height: 48)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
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
            Label(t, systemImage: s).font(.system(size: 12, weight: .semibold))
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
                    }.buttonStyle(.plain).help("New snippet")
                }
            }
            .frame(width: 430)
            history
        }
        .overlay(alignment: .top) {
            if let copied {
                Label(copied, systemImage: "checkmark.circle.fill").font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(.white)).foregroundStyle(.black)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var grid: some View {
        ScrollView(showsIndicators: false) {
            if snippets.items.isEmpty {
                Text("Save text you paste often — your address, links, IDs — and copy it with one click.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 40).padding(.horizontal, 30)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(snippets.items) { s in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: s.symbol).font(.system(size: 11))
                            Text(s.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                            Menu { Button("Delete", role: .destructive) { snippets.remove(s) } } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                        Text(s.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HubStyle.card))
                    .contentShape(Rectangle())
                    .onTapGesture { snippets.copy(s); flash("Copied \(s.title)") }
                }
            }
            .padding(.bottom, 40)
        }
    }

    private var addForm: some View {
        VStack(spacing: 8) {
            TextField("Name (e.g. Home address)", text: $newTitle).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
                .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(HubStyle.card))
            TextField("Text to copy", text: $newText, axis: .vertical).textFieldStyle(.plain).font(.system(size: 12)).lineLimit(3...4)
                .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(HubStyle.card))
            HStack {
                Button("Cancel") { adding = false; newTitle = ""; newText = "" }.buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                Button("Save") { snippets.add(title: newTitle, text: newText); adding = false; newTitle = ""; newText = "" }
                    .buttonStyle(IslandPillButton(color: .white)).disabled(newText.isEmpty)
            }
        }
        .onAppear { controller.makeKeyForTyping() }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Clipboard", systemImage: "list.clipboard").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if !clipboard.items.isEmpty {
                    Button("Clear") { clipboard.clear() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            ScrollView(showsIndicators: false) {
                if clipboard.items.isEmpty {
                    Text("Things you copy show up here (cleared when Sidekick quits; passwords are never kept).")
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 20)
                }
                VStack(spacing: 6) {
                    ForEach(clipboard.items) { item in
                        Text(item.text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 11.5)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(HubStyle.card))
                            .contentShape(Rectangle())
                            .onTapGesture { clipboard.copy(item); flash("Copied") }
                            .contextMenu {
                                Button("Save as snippet") { snippets.add(title: "", text: item.text) }
                                Button("Remove", role: .destructive) { clipboard.remove(item) }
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
                    Text("AirDrop").font(.system(size: 13, weight: .semibold))
                    Text(shelf.items.isEmpty ? "Add files first" : "Send \(shelf.items.count) file\(shelf.items.count == 1 ? "" : "s")")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .frame(width: 170).frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: HubStyle.radius, style: .continuous).fill(HubStyle.card))
            }
            .buttonStyle(.plain).disabled(shelf.items.isEmpty)

            Group {
                if shelf.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.fill").font(.system(size: 20))
                        Text("Files Tray").font(.system(size: 13, weight: .semibold))
                        HStack(spacing: 3) {
                            Text("Drag and drop files or").foregroundStyle(.secondary)
                            Button("Upload") { pick() }.buttonStyle(.plain).underline().foregroundStyle(IslandColor.blue)
                        }.font(.system(size: 11))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(shelf.items, id: \.self) { url in
                                VStack(spacing: 4) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 48, height: 48)
                                    Text(url.lastPathComponent).font(.system(size: 10)).lineLimit(2).multilineTextAlignment(.center).frame(width: 74)
                                }
                                .help(url.path)
                                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                                .contextMenu {
                                    Button("Open") { NSWorkspace.shared.open(url) }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                    Button("Remove from tray") { shelf.remove(url) }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 6) {
                            Button { pick() } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Add files")
                            Button { shelf.clear() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("Clear tray")
                        }
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).padding(10)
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
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK { shelf.add(p.urls) }
    }
}

// MARK: - Settings (quick)

private struct HubSettingsTab: View {
    let controller: NotchController

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 8) {
                toggle("music.note", "Now playing & media keys", bind(\.islandMedia))
                toggle("timer", "Timers & meetings", bind(\.islandTimers))
                toggle("bolt.fill", "Battery, calls & recording", bind(\.islandSystem))
            }
            VStack(spacing: 8) {
                toggle("tray.fill", "File tray", bind(\.islandShelf))
                toggle("cursorarrow.rays", "Open on hover", bind(\.peekOnHover))
                HStack(spacing: 8) {
                    settingsButton("sparkles", "AI & free keys", tab: "ai")
                    settingsButton("gearshape.fill", "All settings…", tab: nil)
                }
            }
        }
    }

    private func settingsButton(_ symbol: String, _ title: String, tab: String?) -> some View {
        Button { controller.openSettings?(tab) } label: {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HubStyle.cardHi))
        }.buttonStyle(.plain)
    }

    private func bind(_ kp: WritableKeyPath<SettingsData, Bool>) -> Binding<Bool>? {
        guard let s = controller.settings else { return nil }
        return Binding(get: { s.data[keyPath: kp] }, set: { s.data[keyPath: kp] = $0 })
    }

    private func toggle(_ symbol: String, _ title: String, _ binding: Binding<Bool>?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 18)
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer()
            if let binding { Toggle("", isOn: binding).toggleStyle(.switch).controlSize(.small).labelsHidden() }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HubStyle.card))
    }
}
