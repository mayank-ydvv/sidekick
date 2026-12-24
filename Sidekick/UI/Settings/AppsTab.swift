import AppKit
import NotchApps
import SwiftUI

/// Settings → apps in the notch.
struct AppsTab: View {
    let env: AppEnvironment
    @State private var waiting = 0
    @State private var trusted = NotchApps.canMoveWindows
    @State private var installed: [(id: String, name: String)] = []

    var body: some View {
        @Bindable var s = env.settings
        Form {
            Section {
                Toggle(isOn: $s.data.apps.on) {
                    Text("open apps in the notch")
                    Text("an app's real window drops down from the notch, you use it, and it goes back to where it was.")
                }
                if !trusted {
                    Label("sidekick needs accessibility permission to move windows (privacy & security).", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
                if waiting > 0 {
                    HStack {
                        Text(waiting == 1 ? "1 window is still away from its place" : "\(waiting) windows are still away from their places")
                        Spacer()
                        Button("put back") { env.apps.putWindowsBack(); refresh() }
                    }
                }
            } footer: {
                Text("or say “open notes in the notch”.").font(.caption).foregroundStyle(.secondary)
            }
            if s.data.apps.on {
                Section("opening") {
                    LabeledContent("shortcut") {
                        ChordField(env: env, chord: s.data.apps.chord,
                                   problem: { env.settings.data.apps.chordProblem($0, home: env.settings.data.homeChord, commands: env.settings.data.aiCommands) },
                                   set: { env.settings.data.apps.chord = $0 })
                    }
                    Picker("it opens", selection: $s.data.apps.reopensLastApp) {
                        Text("a list of my windows").tag(false)
                        Text("the app i used last").tag(true)
                    }
                    Picker("it closes", selection: $s.data.apps.closing) {
                        Text("when i click somewhere else").tag(NotchAppsOptions.Closing.clickOutside)
                        Text("when the pointer leaves").tag(NotchAppsOptions.Closing.pointerLeaves)
                        Text("only with the shortcut").tag(NotchAppsOptions.Closing.onlyMe)
                    }
                    Picker("size", selection: $s.data.apps.size) {
                        Text("small").tag(NotchAppsOptions.Size.small)
                        Text("medium").tag(NotchAppsOptions.Size.medium)
                        Text("large").tag(NotchAppsOptions.Size.large)
                        Text("the window's own").tag(NotchAppsOptions.Size.window)
                    }
                }
                favorites
                AppAnimations(animations: env.apps.animations)
                Section {
                    Toggle(isOn: $s.data.apps.otherDesktops) {
                        Text("open apps from other desktops")
                        Text("uses a hidden screen while it's needed. netflix and other protected video won't play next to one, so sidekick removes it when a video starts and doesn't make one while you're watching.")
                    }
                    Toggle(isOn: $s.data.apps.overFullScreen) {
                        Text("use apps over a full-screen app")
                        Text("shows the window live there and hands it your mouse. macos shows that the screen is being recorded meanwhile; nothing is saved or sent.")
                    }
                    .disabled(!s.data.apps.otherDesktops)
                    Toggle(isOn: $s.data.apps.keepsReady) {
                        Text("keep favorites ready")
                        Text("the favorite you used last waits on the hidden screen, so it opens faster. a screenshot of all screens then also saves a black picture.")
                    }
                    .disabled(!s.data.apps.otherDesktops || s.data.apps.favorites.isEmpty)
                } header: {
                    Text("other desktops and full screen")
                } footer: {
                    if s.data.apps.otherDesktops, NotchApps.desktopsAreShared {
                        Label("this needs “displays have separate spaces” (system settings → desktop & dock).", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        // Reads every app's bundle, so once and off the main thread.
        .task { if installed.isEmpty { installed = await Task.detached { Self.choices() }.value } }
        .onChange(of: s.data.apps) { _, _ in env.applyHotkeys(); refresh() }
    }

    private var favorites: some View {
        Section {
            let list = env.settings.data.apps.favorites
            ForEach(Array(list.enumerated()), id: \.element) { i, id in
                HStack {
                    AppLabel(bundleID: id)
                    Spacer()
                    if i < AppsInNotchSettings.numberKeys.count {
                        Text(AppsInNotchSettings.favoriteModifiers.symbols + "\(i + 1)").font(.system(.body, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                    }
                    Button { env.settings.data.apps.favorites.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }
                        .buttonStyle(.borderless).disabled(i == 0).accessibilityLabel("move up")
                    Button { env.settings.data.apps.favorites.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("remove favorite")
                }
            }
            Menu("add an app") {
                ForEach(installed.filter { !list.contains($0.id) }, id: \.id) { app in
                    Button(app.name.lowercased()) { env.settings.data.apps.favorites.append(app.id) }
                }
            }
            .fixedSize()
        } header: {
            Text("favorites")
        } footer: {
            Text("press the keys again to put the app back.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func refresh() {
        waiting = env.apps.windowsWaiting
        trusted = NotchApps.canMoveWindows
    }

    /// Installed apps by name, without Sidekick itself.
    nonisolated static func choices() -> [(id: String, name: String)] {
        QuickCommand.installedApps().compactMap { name, url in
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return nil }
            return (id, name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// How the window opens: the built-in styles, your own animations and examples to start from.
private struct AppAnimations: View {
    @ObservedObject var animations: NotchAnimations

    var body: some View {
        Section {
            NotchAnimationPreview(animations).frame(height: 170)
            HStack(spacing: 8) {
                ForEach(animations.builtIn) { a in
                    let on = animations.isUsed(builtIn: a.id)
                    Button { animations.use(builtIn: a.id) } label: {
                        VStack(spacing: 4) {
                            NotchAnimationCurve(a).frame(height: 30)
                            Text(a.name).font(.callout)
                        }
                        .padding(8).frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(a.detail.lowercased()).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if let p = animations.problem {
                Label(p, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warning)
            }
            ForEach(animations.mine) { a in mine(a) }
            HStack {
                Button("play on the notch") { animations.playCurrent() }
                Button("make your own…") { animations.new() }
                Menu("more") {
                    Menu("start from an example") {
                        ForEach(animations.examples) { e in Button(e.name) { animations.add(example: e.id) } }
                    }
                    Menu("play an example") {
                        ForEach(animations.examples) { e in Button(e.name) { animations.play(example: e.id) } }
                    }
                    Button("surprise me") { animations.surprise() }
                    Button("paste a share code") { animations.pasteCode() }
                    Divider()
                    Button("copy a prompt for an ai") { animations.copyPrompt() }
                    Button("copy the terminal command") { animations.copyCommand() }
                    Button("show the folder") { animations.showInFinder() }
                }
                .fixedSize()
            }
        } header: {
            Text("animation")
        } footer: {
            if let m = animations.message { Text(m).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func mine(_ a: NotchAnimations.Item) -> some View {
        HStack(spacing: 10) {
            NotchAnimationCurve(a).frame(width: 52, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.name.lowercased())
                Text(a.detail).font(.caption).foregroundStyle(a.broken ? Theme.warning : .secondary).lineLimit(2)
            }
            Spacer()
            if animations.isUsed(file: a.id) {
                Text("in use").font(.caption).foregroundStyle(.secondary)
            } else if !a.broken {
                Button("use") { animations.use(file: a.id) }
            }
            Button(a.broken ? "fix" : "edit") { animations.edit(a.id) }
            Menu {
                if !a.broken {
                    Button("play on the notch") { animations.play(file: a.id) }
                    Button("copy share code") { animations.copyCode(a.id) }
                    Button("duplicate") { animations.duplicate(a.id) }
                }
                Button("show in finder") { animations.showInFinder(a.id) }
                Divider()
                Button("move to trash") { animations.delete(a.id) }
            } label: { Image(systemName: "ellipsis") }
            .menuIndicator(.hidden).fixedSize().accessibilityLabel("more")
        }
    }
}

private struct AppLabel: View {
    let bundleID: String

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        Label {
            Text(url.map { $0.deletingPathExtension().lastPathComponent.lowercased() } ?? "\(bundleID) (not installed)")
        } icon: {
            if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20) }
            else { Image(systemName: "questionmark.app") }
        }
    }
}

/// Shows a shortcut and records a new one.
struct ChordField: View {
    let env: AppEnvironment
    let chord: KeyChord
    /// Why a shortcut can't be used (nil = fine).
    let problem: (KeyChord) -> String?
    let set: (KeyChord) -> Void
    @State private var monitor: Any?
    @State private var held: ModifierSet = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                if monitor != nil {
                    Text(held.isEmpty ? "press the shortcut…" : held.symbols)
                        .font(.system(.body, design: .monospaced)).foregroundStyle(Color.accentColor)
                    Button("cancel", action: stop)
                } else {
                    Text(chord.symbols).font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                    Button("change", action: start)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warning) }
        }
        .onDisappear(perform: stop)
        // Closing the window doesn't remove this view, and recording keeps every Sidekick key switched off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func start() {
        error = nil
        held = []
        env.hotkeys.paused = true   // so pressing the old keys doesn't trigger them
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { e in
            MainActor.assumeIsolated { handle(e) }
            return nil
        }
    }

    private func handle(_ e: NSEvent) {
        held = ModifierSet(cgFlags: CGEventFlags(rawValue: UInt64(e.modifierFlags.rawValue)))
        guard e.type == .keyDown else { return }
        if e.keyCode == 53, held.isEmpty { return stop() }
        let c = KeyChord(keyCode: Int(e.keyCode), modifiers: held)
        if let p = problem(c) { error = p; return }
        set(c)
        error = nil
        stop()
    }

    private func stop() {
        guard let m = monitor else { return }
        NSEvent.removeMonitor(m)
        monitor = nil
        env.hotkeys.paused = false
    }
}
