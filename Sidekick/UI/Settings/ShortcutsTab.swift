import AppKit
import SwiftUI

/// Settings → shortcuts: record new hotkeys (modifier-only holds, a triple-tap key, and the Home chord).
struct ShortcutsTab: View {
    let env: AppEnvironment
    @State private var recording: HotkeyValidator.Role?
    @State private var held: ModifierSet = []
    @State private var peak: ModifierSet = []
    @State private var error: String?
    @State private var monitor: Any?
    /// The AI command whose key is being recorded.
    @State private var recordingCommand: String?
    @State private var commandError: String?
    @State private var expanded: String?

    var body: some View {
        let d = env.settings.data
        Form {
            Section {
                row(.talk, "hold to ask", d.pushToTalk.symbols)
                row(.dictate, "hold to dictate · double-tap for hands-free", d.dictateKeys.symbols)
                row(.alwaysOn, "triple-tap for always-on listening", d.alwaysOnKey.symbols)
                row(.home, "open the notch chat", d.homeChord.symbols)
                if let error { Text(error).font(.caption).foregroundStyle(Theme.warning) }
                ForEach(HotkeyValidator.warnings(d.pushToTalk, role: .talk, voiceOverOn: NSWorkspace.shared.isVoiceOverEnabled)
                        + HotkeyValidator.warnings(d.dictateKeys, role: .dictate, voiceOverOn: false), id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("esc always stops sidekick while it's busy. changes apply right away.").font(.caption).foregroundStyle(.secondary)
            }
            commandsSection
            Section {
                Button("reset to defaults") {
                    env.settings.data.pushToTalk = [.control, .option]
                    env.settings.data.dictateKeys = [.fn, .control]
                    env.settings.data.alwaysOnKey = [.control]
                    env.settings.data.homeChord = .home
                    env.applyHotkeys()
                    error = nil
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: stopRecording)
        // Closing the window doesn't remove this view, and recording keeps every Sidekick key switched off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stopRecording() }
    }

    private func row(_ role: HotkeyValidator.Role, _ caption: String, _ current: String) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(role.rawValue)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if recording == role {
                Text(held.isEmpty ? (role == .home ? "press the shortcut…" : "press and release keys…") : held.symbols)
                    .font(.system(.body, design: .monospaced)).foregroundStyle(Color.accentColor)
                Button("cancel") { stopRecording() }
            } else {
                Text(current).font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                Button("change") { startRecording(role) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: AI commands

    private var commandsSection: some View {
        Section {
            ForEach(env.settings.data.aiCommands) { c in commandRow(c) }
            if let commandError { Text(commandError).font(.caption).foregroundStyle(Theme.warning) }
            HStack {
                Button("add command") {
                    let c = AICommand.custom()
                    env.settings.data.aiCommands.append(c)
                    expanded = c.id
                }
                Spacer()
                Button("restore starter commands") {
                    var list = env.settings.data.aiCommands.filter { c in !AICommand.defaults.contains { $0.id == c.id } }
                    list = AICommand.defaults.map { d in
                        var d = d
                        if let ch = d.chord, list.contains(where: { $0.chord == ch }) { d.chord = nil }
                        return d
                    } + list
                    env.settings.data.aiCommands = list
                    env.applyHotkeys()
                }
            }
        } header: {
            Text("ai commands")
        } footer: {
            Text("select text in any app and press the keys. \"rewrite\" commands replace your selection (⌘Z undoes it); the others answer in a card under the notch. with nothing selected, they use your clipboard.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func commandRow(_ c: AICommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("", isOn: commandBinding(c.id, \.enabled)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .accessibilityLabel("\(c.name) on")
                Button {
                    expanded = expanded == c.id ? nil : c.id
                } label: {
                    VStack(alignment: .leading) {
                        Text(c.name)
                        Text(c.output == .replace ? "rewrites your selection" : "answers in a card")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if recordingCommand == c.id {
                    Text(held.isEmpty ? "press the shortcut…" : held.symbols)
                        .font(.system(.body, design: .monospaced)).foregroundStyle(Color.accentColor)
                    Button("cancel") { stopRecording() }
                } else {
                    Text(c.chord?.symbols ?? "no key").font(.system(.body, design: .monospaced))
                        .foregroundStyle(c.chord == nil ? .secondary : .primary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                    Button(c.chord == nil ? "set" : "change") { startRecordingCommand(c.id) }
                    if c.chord != nil {
                        Button("clear") { setChord(nil, for: c.id) }
                    }
                }
            }
            if expanded == c.id {
                TextField("name", text: commandBinding(c.id, \.name))
                TextField("what should it do? e.g. \"turn this into a polite email\"", text: commandBinding(c.id, \.instruction), axis: .vertical)
                    .lineLimit(2...5)
                Picker("result", selection: commandBinding(c.id, \.output)) {
                    Text("rewrite my selection").tag(AICommand.Output.replace)
                    Text("show the answer in a card").tag(AICommand.Output.show)
                }
                Button("delete command", role: .destructive) {
                    env.settings.data.aiCommands.removeAll { $0.id == c.id }
                    env.applyHotkeys()
                }
            }
        }
    }

    private func commandBinding<V>(_ id: String, _ kp: WritableKeyPath<AICommand, V>) -> Binding<V> {
        Binding(
            get: { env.settings.data.aiCommands.first { $0.id == id }?[keyPath: kp] ?? AICommand.custom()[keyPath: kp] },
            set: { v in
                guard let i = env.settings.data.aiCommands.firstIndex(where: { $0.id == id }) else { return }
                env.settings.data.aiCommands[i][keyPath: kp] = v
                env.applyHotkeys()
            })
    }

    private func setChord(_ chord: KeyChord?, for id: String) {
        guard let i = env.settings.data.aiCommands.firstIndex(where: { $0.id == id }) else { return }
        env.settings.data.aiCommands[i].chord = chord
        env.applyHotkeys()
    }

    private func startRecordingCommand(_ id: String) {
        startRecording(nil)
        recordingCommand = id
    }

    private func startRecording(_ role: HotkeyValidator.Role?) {
        stopRecording()
        recording = role
        commandError = nil
        error = nil
        held = []; peak = []
        env.hotkeys.paused = true   // so pressing the old combo doesn't trigger sidekick
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { e in
            MainActor.assumeIsolated { handle(e, role: recording) }
            return nil   // swallow while recording
        }
    }

    private func handle(_ e: NSEvent, role: HotkeyValidator.Role?) {
        let mods = ModifierSet(cgFlags: CGEventFlags(rawValue: UInt64(e.modifierFlags.rawValue)))
        if let id = recordingCommand {
            held = mods
            guard e.type == .keyDown else { return }
            if e.keyCode == 53 { return stopRecording() }   // esc cancels
            let chord = KeyChord(keyCode: Int(e.keyCode), modifiers: mods)
            if let p = AICommands.chordProblem(chord, for: id, commands: env.settings.data.aiCommands,
                                               home: env.settings.data.homeChord, apps: env.settings.data.apps.chords) {
                commandError = p; return
            }
            setChord(chord, for: id)
            return stopRecording()
        }
        guard let role else { return }
        if e.type == .keyDown {
            if e.keyCode == 53 { return stopRecording() }   // esc cancels
            guard role == .home else { return }
            let chord = KeyChord(keyCode: Int(e.keyCode), modifiers: mods)
            if let p = HotkeyValidator.chordProblem(chord) { error = p; return }
            if let c = env.settings.data.aiCommands.first(where: { $0.chord == chord }) { error = "already used for \(c.name)"; return }
            if env.settings.data.apps.chords.contains(chord) { error = "already opens an app in the notch"; return }
            env.settings.data.homeChord = chord
            return finish()
        }
        guard role != .home else { held = mods; return }
        held = mods
        if mods.isSuperset(of: peak) { peak = mods }
        guard mods.isEmpty, !peak.isEmpty else { return }   // all keys released → commit the peak
        let d = env.settings.data
        let others: [HotkeyValidator.Role: ModifierSet] = [.talk: d.pushToTalk, .dictate: d.dictateKeys, .alwaysOn: d.alwaysOnKey]
        if let p = HotkeyValidator.problem(peak, role: role, others: others) {
            error = p
            peak = []
            return
        }
        switch role {
        case .talk: env.settings.data.pushToTalk = peak
        case .dictate: env.settings.data.dictateKeys = peak
        case .alwaysOn: env.settings.data.alwaysOnKey = peak
        case .home: break
        }
        finish()
    }

    private func finish() {
        env.applyHotkeys()
        stopRecording()
    }

    private func stopRecording() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        recording = nil
        recordingCommand = nil
        held = []
        env.hotkeys.paused = false
    }
}
