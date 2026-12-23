import SwiftUI
import AVFoundation
import Charts

struct SettingsView: View {
    let env: AppEnvironment

    /// The sections in the sidebar: (tag, title, symbol, icon colour).
    static let panes: [(String, String, String, Color)] = [
        ("general", "general", "gearshape.fill", Color(white: 0.55)),
        ("guide", "guide", "play.rectangle.fill", Color(red: 0.1, green: 0.68, blue: 0.75)),
        ("cursor", "cursor", "cursorarrow.rays", Color(red: 1.0, green: 0.62, blue: 0.1)),
        ("apps", "apps in the notch", "macwindow", Color(red: 0.36, green: 0.42, blue: 0.9)),
        ("voice", "voice & shortcuts", "waveform", Color(red: 1.0, green: 0.45, blue: 0.25)),
        ("ai", "ai & usage", "sparkles", Color(red: 0.55, green: 0.4, blue: 0.95)),
        ("memory", "memory & words", "brain.head.profile", Color(red: 0.95, green: 0.35, blue: 0.55)),
        ("buddies", "buddies & skills", "person.2.fill", Color(red: 0.2, green: 0.55, blue: 1.0)),
        ("connections", "connections", "point.3.connected.trianglepath.dotted", Color(red: 0.2, green: 0.72, blue: 0.45)),
    ]

    /// Sections with two pages show a switch at the top: (page tag, title). Old tags ("usage", "shortcuts"…)
    /// still open the right page.
    static let pages: [String: [(String, String)]] = [
        "voice": [("voice", "voice"), ("shortcuts", "shortcuts")],
        "ai": [("ai", "keys & models"), ("usage", "usage")],
        "memory": [("memory", "memory"), ("dictionary", "dictionary")],
        "buddies": [("buddies", "buddies"), ("skills", "skills")],
    ]

    /// Every page tag (for snapshots).
    static var allPages: [String] { panes.flatMap { p in pages[p.0]?.map(\.0) ?? [p.0] } }

    static func section(of tag: String) -> String {
        if panes.contains(where: { $0.0 == tag }) { return tag }
        return pages.first { $0.value.contains { $0.0 == tag } }?.key ?? "general"
    }

    var body: some View {
        @Bindable var state = env.state
        HStack(spacing: 0) {
            List(selection: Binding(get: { Optional(Self.section(of: state.settingsTab)) },
                                    set: { if let t = $0, t != Self.section(of: state.settingsTab) { state.settingsTab = t } })) {
                ForEach(Self.panes, id: \.0) { p in
                    Label {
                        Text(p.1)
                    } icon: {
                        Image(systemName: p.2).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(p.3.gradient))
                    }
                    .padding(.vertical, 2)
                    .tag(p.0)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                if let pages = Self.pages[Self.section(of: state.settingsTab)] {
                    Picker("", selection: $state.settingsTab) {
                        ForEach(pages, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .padding(.top, 16).padding(.bottom, 2)
                }
                pane(state.settingsTab)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 780, height: 580)
    }

    @ViewBuilder private func pane(_ tag: String) -> some View {
        switch tag {
        case "shortcuts": ShortcutsTab(env: env)
        case "voice": VoiceTab(env: env)
        case "ai": AITab(env: env)
        case "memory": MemoryTab(env: env)
        case "dictionary": DictionaryTab(env: env)
        case "skills": SkillsTab(env: env)
        case "buddies": BuddiesTab(env: env)
        case "connections": ConnectionsTab(env: env)
        case "usage": UsageTab(env: env)
        case "cursor": CursorTab(env: env)
        case "apps": AppsTab(env: env)
        case "guide": GuideTab(env: env)
        default: GeneralTab(env: env)
        }
    }
}

private struct GeneralTab: View {
    let env: AppEnvironment
    var body: some View {
        @Bindable var s = env.settings
        Form {
            Section("talking") {
                LabeledContent("push to talk") { Text("hold \(s.data.pushToTalk.symbols) · change in voice & shortcuts") }
                LabeledContent("dictation") { Text("hold \(s.data.dictateKeys.symbols) · double-tap for hands-free · circle something while holding to write about it") }
                LabeledContent("hotkeys") {
                    Text(env.state.hotkeyInstalled ? "active" : "need accessibility permission")
                        .foregroundStyle(env.state.hotkeyInstalled ? .green : .orange)
                }
                Toggle(isOn: $s.data.smartDictation) {
                    Text("smart dictation")
                    Text("casual in chats, literal in terminals. say “scratch that” to undo, or “make that shorter” to rewrite your selection or what you just said.")
                }
                Toggle("polish dictation with ai (uses the cheap model)", isOn: $s.data.polishDictation)
                Toggle("read the browser url for context", isOn: $s.data.readBrowserURL)
                Toggle("quiet mode on calls, screen sharing and focus", isOn: $s.data.quietMode)
            }
            Section("buddy") {
                Toggle("show buddy next to the cursor", isOn: $s.data.showBuddy)
                    .onChange(of: s.data.showBuddy) { _, _ in env.coordinator.overlay.settingsChanged() }
                Toggle("dock buddy in the notch", isOn: $s.data.dockBuddy)
                    .onChange(of: s.data.dockBuddy) { _, _ in env.coordinator.overlay.settingsChanged() }
                Toggle("show the reply as text next to the cursor", isOn: $s.data.showCursorBubble)
            }
            Section("notch") {
                Toggle("quick peek when hovering the notch", isOn: $s.data.peekOnHover)
                Toggle("now playing, volume, brightness & Bluetooth", isOn: $s.data.islandMedia)
                    .onChange(of: s.data.islandMedia) { _, on in on ? env.island.nowPlaying.start() : env.island.nowPlaying.stop() }
                Toggle("volume & brightness keys show in the notch (instead of the system pop-up)", isOn: $s.data.islandKeys)
                Toggle("timers, stopwatch & upcoming meetings", isOn: $s.data.islandTimers)
                Toggle("charging, battery, calls, mic & camera, screen recording", isOn: $s.data.islandSystem)
                Toggle("file shelf (drag files onto the notch)", isOn: $s.data.islandShelf)
                if !SystemWatchers.focusReadable {
                    Text("focus mode changes need full disk access for sidekick (privacy & security).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("tasks & suggestions") {
                Toggle("let tasks run without asking (risky commands still ask)", isOn: $s.data.autoApprove)
                CalendarAccessRow()
                Toggle("morning suggestions (reads calendar & connections, opt-in)", isOn: $s.data.proactiveSuggestions)
                if s.data.proactiveSuggestions {
                    Toggle("also in the afternoon", isOn: $s.data.afternoonSuggestions)
                }
            }
            Section("folders agents may use") {
                Text("agents always save into ~/Sidekick/Buddies. add other folders they may read and write:")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(s.data.agentFolders, id: \.self) { f in
                    HStack {
                        Text(f).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { s.data.agentFolders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("remove folder")
                    }
                }
                Button("add folder…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true
                    p.canChooseFiles = false
                    if let u = FilePicker.run(p).first, !s.data.agentFolders.contains(u.path) { s.data.agentFolders.append(u.path) }
                }
            }
            Section("app") {
                Toggle("launch at login", isOn: $s.data.launchAtLogin)
                    .onChange(of: s.data.launchAtLogin) { _, _ in env.applyLaunchAtLogin() }
                Button("open setup again") { env.showOnboarding() }
            }
            UpdatesSection(updater: env.updater)
            Section("privacy") {
                Text("screenshots are never saved. chats, memory and the dictionary stay on this mac; what you ask is sent to the ai service that answers it.")
                    .font(.caption).foregroundStyle(.secondary)
                DeleteAllButton(env: env)
            }
        }
        .formStyle(.grouped)
    }
}

private struct UpdatesSection: View {
    let updater: AppUpdater
    @State private var auto = true

    var body: some View {
        Section("updates") {
            Toggle("check for updates automatically", isOn: $auto)
                .onChange(of: auto) { _, v in updater.automaticallyChecks = v }
            HStack {
                VStack(alignment: .leading) {
                    Text("version \(AppUpdater.version)")
                    if let d = updater.lastChecked {
                        Text("last checked \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("check now") { updater.checkNow() }
            }
        }
        .onAppear { auto = updater.automaticallyChecks }
    }
}

private struct VoiceTab: View {
    let env: AppEnvironment
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        @Bindable var s = env.settings
        Form {
            Section("listening") {
                Toggle(isOn: $s.data.cloudListening) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("listen with groq (most accurate)")
                        Text(env.state.freeProviderKeys.contains(.groq)
                             ? "your voice clips are sent to groq to be turned into text. the on-device model takes over if groq is unavailable."
                             : "needs a groq key (settings → ai & usage). until then the on-device model listens.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $s.data.useMacMic) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("use the mac's microphone with bluetooth headphones")
                        Text("airpods and other headphones cut off the start of what you say while they switch to call mode. you still hear sidekick in them.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("on-device speech model", selection: $s.data.whisperModel) {
                    ForEach(WhisperModel.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: s.data.whisperModel) { _, m in env.loadWhisper(m) }
                WhisperStatusView(state: env.state.whisper)
                TextField("language (blank = auto, e.g. en, hi)", text: $s.data.language)
            }
            Section("speaking") {
                if NeuralTTS.isInstalled {
                    Toggle("natural voice (offline, soft & human-like)", isOn: $s.data.naturalVoice)
                }
                if NeuralTTS.isInstalled, s.data.naturalVoice {
                    Picker("voice", selection: $s.data.naturalVoiceName) {
                        ForEach(NeuralTTS.voices) { Text($0.label).tag($0.name) }
                    }
                    if NeuralTTS.hindiInstalled {
                        LabeledContent("hindi replies") { Text("priyamvada (soft, indian)") }
                    }
                } else {
                    Picker("voice", selection: $s.data.ttsVoiceID) {
                        Text("system default").tag(String?.none)
                        ForEach(voices, id: \.identifier) { v in
                            Text(v.name + (v.quality == .premium ? " ★★" : v.quality == .enhanced ? " ★" : "") + "  (\(v.language))")
                                .tag(Optional(v.identifier))
                        }
                    }
                    Slider(value: $s.data.ttsPitch, in: 0.7...1.4) { Text("pitch") }
                }
                Slider(value: $s.data.ttsRate, in: 0.35...0.65) { Text("speed") }
                Slider(value: $s.data.ttsVolume, in: 0...1) { Text("volume") }
                Toggle("show text only (no voice)", isOn: $s.data.textOnly)
                Button("hear a sample") { env.coordinator.previewVoice() }
            }
        }
        .formStyle(.grouped)
        .onAppear { if voices.isEmpty { voices = SystemTTS.installedVoices() } }
    }
}

private struct AITab: View {
    let env: AppEnvironment
    @State private var showAdvanced = false

    var body: some View {
        @Bindable var s = env.settings
        Form {
            Section {
                Toggle("use free providers before gemini", isOn: $s.data.useFreeProviders)
                ProviderKeyRow(env: env, kind: .groq, model: $s.data.groqModel)
                ProviderKeyRow(env: env, kind: .openrouter, model: $s.data.openRouterModel)
            } header: {
                Text("free ai")
            } footer: {
                Text("voice and chat try groq first, then openrouter, then gemini. tasks and web search use gemini.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                GeminiKeyRow(env: env)
            } header: {
                Text("gemini")
            } footer: {
                Text("needed for tasks and web search, and used when the free providers are busy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("apple on-device ai") {
                    Label(env.state.onDevice.line, systemImage: env.state.onDevice == .ready ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(env.state.onDevice == .ready ? Theme.success : .secondary)
                }
                if env.state.onDevice == .off {
                    Button("open apple intelligence settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                    }
                }
            } header: {
                Text("no key needed")
            } footer: {
                Text("free, private and works offline. answers when you have no key or every service is down. it reads text only — no screen vision, tasks or web search.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("gemini models & prices", isExpanded: $showAdvanced) {
                    Picker("which model answers", selection: $s.data.modelTier) {
                        Text("auto (fast, smart when needed)").tag(ModelTier.auto)
                        Text("always fast").tag(ModelTier.fast)
                        Text("always smart").tag(ModelTier.smart)
                    }
                    TextField("fast model", text: $s.data.fastModel)
                    TextField("smart model", text: $s.data.smartModel)
                    TextField("cheap model", text: $s.data.cheapModel)
                    Picker("thinking level (fast)", selection: $s.data.thinkingLevel) {
                        ForEach(["off", "minimal", "low", "medium", "high"], id: \.self) { Text($0).tag($0) }
                    }
                    Picker("thinking level (smart)", selection: $s.data.smartThinkingLevel) {
                        ForEach(["off", "minimal", "low", "medium", "high"], id: \.self) { Text($0).tag($0) }
                    }
                    Text("prices in usd per 1m tokens (input · output), used for the usage estimate")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach([s.data.fastModel, s.data.smartModel, s.data.cheapModel], id: \.self) { m in
                        PriceRow(model: m, settings: env.settings)
                    }
                }
            } header: {
                Text("advanced")
            }
        }
        .formStyle(.grouped)
        .onChange(of: [s.data.groqModel, s.data.openRouterModel, String(s.data.useFreeProviders)]) { env.refreshProviders() }
    }
}

/// The Gemini key: checked with Gemini before it's saved, with the result shown under the field.
private struct GeminiKeyRow: View {
    let env: AppEnvironment
    @State private var newKey = ""
    @State private var status: (text: String, ok: Bool)?
    @State private var checking = false

    var body: some View {
        let saved = env.state.hasGeminiKey
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("api key").frame(width: 78, alignment: .leading)
                SecureField("", text: $newKey, prompt: Text(saved ? "•••••••• saved" : "paste gemini api key"))
                    .labelsHidden().onSubmit(save)
                if newKey.isEmpty {
                    Button("paste key") {
                        newKey = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if newKey.isEmpty { status = ("the clipboard is empty — copy the key first", false) } else { save() }
                    }.disabled(checking)
                } else {
                    Button(checking ? "checking…" : "save", action: save).disabled(checking)
                }
                if saved { Button("remove", role: .destructive) { env.removeAPIKey(); status = nil } }
            }
            HStack(spacing: 8) {
                if saved, status == nil { Label("key saved", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.success) }
                if let status {
                    Label(status.text, systemImage: status.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(status.ok ? .green : .red)
                }
                if !saved { Link("get a free key", destination: URL(string: "https://aistudio.google.com/apikey")!).font(.caption) }
            }
        }
    }

    private func save() {
        let k = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, !checking else { return }
        checking = true
        status = nil
        Task {
            defer { checking = false }
            // A Groq / OpenRouter key pasted here goes to its own provider.
            if let kind = ProviderKind.owner(ofKey: k) {
                do {
                    _ = try await env.saveProviderKey(k, for: kind)
                    status = ("that was a \(kind.name) key — saved it under free ai", true)
                    newKey = ""
                } catch { status = (Friendly.message(error), false) }
                return
            }
            do {
                try await env.gemini.validate(key: k, model: env.settings.data.fastModel)
                env.saveAPIKey(k)
                status = ("key works — saved", true)
                newKey = ""
            } catch GeminiError.modelNotFound {
                env.saveAPIKey(k)
                status = ("key saved — the fast model id wasn't found, check advanced", true)
                newKey = ""
            } catch let e where GeminiError.couldNotCheck(e) {
                // Offline, rate-limited or Gemini busy: the key may well be fine, so keep it.
                env.saveAPIKey(k)
                status = ("saved — couldn't check it right now (\(Friendly.message(e)))", true)
                newKey = ""
            } catch {
                status = (Friendly.message(error), false)
            }
        }
    }
}

/// Key + model for one free provider. The key is checked with the provider before it's saved to the Keychain.
private struct ProviderKeyRow: View {
    let env: AppEnvironment
    let kind: ProviderKind
    @Binding var model: String
    @State private var newKey = ""
    @State private var status: (text: String, ok: Bool)?
    @State private var checking = false
    @State private var editingModel = false
    @State private var modelDraft = ""

    var body: some View {
        let saved = env.state.freeProviderKeys.contains(kind)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(kind.name).frame(width: 78, alignment: .leading)
                SecureField("", text: $newKey, prompt: Text(saved ? "•••••••• saved" : "paste \(kind.name) api key"))
                    .labelsHidden().onSubmit(save)
                    // A pasted key saves itself; the button is there for typed keys.
                    .onChange(of: newKey) { _, k in if ProviderKind.isComplete(k), !checking { save() } }
                if newKey.isEmpty {
                    // Paste straight from the clipboard (secure fields have no right-click Paste).
                    Button("paste key") {
                        newKey = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if newKey.isEmpty { status = ("the clipboard is empty — copy the key first", false) } else { save() }
                    }.disabled(checking)
                } else {
                    Button(checking ? "checking…" : "save", action: save).disabled(checking)
                }
                if saved { Button("remove", role: .destructive) { env.removeProviderKey(kind); status = nil } }
            }
            HStack {
                Text("model").foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
                if editingModel {
                    TextField("", text: $modelDraft, prompt: Text(kind.defaultModel)).labelsHidden().onSubmit(applyModel)
                    Button("done", action: applyModel)
                } else {
                    // Plain text so a pasted key can't land here by accident.
                    Text(model).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("change") { modelDraft = model; editingModel = true }
                    if model != kind.defaultModel { Button("default") { model = kind.defaultModel } }
                }
            }
            HStack(spacing: 8) {
                if saved, status == nil { Label("key saved", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.success) }
                if let status {
                    Label(status.text, systemImage: status.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(status.ok ? .green : .red)
                }
                if !saved { Link("get a free key", destination: kind.signupURL).font(.caption) }
                if saved, env.providers.until(kind) > Date() {
                    Text("resting after an error — back \(env.providers.until(kind).formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func applyModel() {
        let m = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        editingModel = false
        if ProviderModel.looksLikeKey(m) {
            // That's a key, not a model name: save it as the key instead.
            newKey = m
            save()
            return
        }
        model = m.isEmpty ? kind.defaultModel : m
    }

    private func save() {
        let k = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, !checking else { return }
        checking = true
        status = nil
        Task {
            defer { checking = false }
            do {
                let result = try await env.saveProviderKey(k, for: kind)
                newKey = ""
                switch result {
                case .saved(let owner) where owner == kind: status = ("key works — saved", true)
                case .saved(let owner): status = ("that was a \(owner.name) key — saved it under \(owner.name)", true)
                case .savedUnchecked(let owner): status = ("saved \(owner.name) key — couldn't check it right now (offline?)", true)
                }
            } catch {
                status = (Friendly.message(error), false)
            }
        }
    }
}

private struct PriceRow: View {
    let model: String
    let settings: AppSettings
    var body: some View {
        let price = settings.data.prices[model] ?? ModelPrice(inputPerMillion: 0.5, outputPerMillion: 3.0)
        HStack {
            Text(model).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            TextField("in", value: Binding(get: { price.inputPerMillion },
                                          set: { settings.data.prices[model, default: price].inputPerMillion = $0 }),
                      format: .number).frame(width: 60)
            TextField("out", value: Binding(get: { price.outputPerMillion },
                                           set: { settings.data.prices[model, default: price].outputPerMillion = $0 }),
                      format: .number).frame(width: 60)
        }
    }
}

private struct UsageTab: View {
    let env: AppEnvironment
    @State private var rows: [UsageDailyRecord] = []

    var body: some View {
        @Bindable var s = env.settings
        let today = env.usage.meter.today()
        let monthCost = rows.reduce(0) { $0 + $1.costUSD }
        Form {
            Section("today") {
                LabeledContent("input tokens") { Text("\(today.inputTokens)").monospacedDigit() }
                LabeledContent("output tokens") { Text("\(today.outputTokens)").monospacedDigit() }
                LabeledContent("estimated cost") { Text(today.costUSD, format: .currency(code: "USD").precision(.fractionLength(4))) }
            }
            Section("this month · \(monthCost.formatted(.currency(code: "USD").precision(.fractionLength(2))))") {
                if rows.isEmpty {
                    Text("no usage yet").foregroundStyle(.secondary)
                } else {
                    Chart(rows, id: \.date) { r in
                        BarMark(x: .value("day", String(r.date.suffix(2))), y: .value("usd", r.costUSD))
                            .foregroundStyle(by: .value("model", r.model))
                    }
                    .frame(height: 140)
                }
            }
            Section("budget") {
                TextField("daily budget (usd)", value: $s.data.dailyBudgetUSD, format: .number)
                Toggle("stop at 100% of budget", isOn: $s.data.hardStopAtBudget)
                Text("you'll get a warning at 80%.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            let start = String(CostMeter.dayKey(Date()).prefix(8)) + "01"
            rows = (try? await env.db.usage(since: start)) ?? []
        }
    }
}

private struct MemoryTab: View {
    let env: AppEnvironment
    @State private var profile = ""
    @State private var volatile = ""
    @State private var confirm = false

    var body: some View {
        Form {
            Section("about you (PROFILE.md)") {
                TextEditor(text: $profile).font(.ui(.small, design: .monospaced)).frame(height: 120)
            }
            Section("right now (VOLATILE.md — items expire after 7 days)") {
                TextEditor(text: $volatile).font(.ui(.small, design: .monospaced)).frame(height: 90)
            }
            HStack {
                Button("save") { env.memory.setProfile(profile); env.memory.setVolatile(volatile) }
                    .disabled(profile == env.memory.profile && volatile == env.memory.volatile)
                Button("show in finder") { NSWorkspace.shared.activateFileViewerSelecting([env.memory.profileURL]) }
                Spacer()
                Button("delete all memory", role: .destructive) { confirm = true }
            }
            Text("tip: say \"remember that…\" or \"forget that…\" anytime.").font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onAppear { profile = env.memory.profile; volatile = env.memory.volatile }
        .confirmationDialog("delete everything sidekick remembers about you?", isPresented: $confirm) {
            Button("delete memory", role: .destructive) { env.memory.deleteAll(); profile = ""; volatile = "" }
        }
    }
}

private struct DeleteAllButton: View {
    let env: AppEnvironment
    @State private var confirm = false
    var body: some View {
        Button("delete all data…", role: .destructive) { confirm = true }
            .confirmationDialog("delete all chats, memory, notes, snippets, dictionary, usage and your api keys?", isPresented: $confirm) {
                Button("delete everything", role: .destructive) { env.deleteAllData() }
            } message: { Text("this can't be undone.") }
    }
}

private struct DictionaryTab: View {
    let env: AppEnvironment
    @State private var wrong = ""
    @State private var right = ""

    var body: some View {
        Form {
            Section {
                Text("when you fix a word i typed, i learn it. these spellings also help me hear names and jargon.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("heard as", text: $wrong)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("should be", text: $right)
                    Button("add") {
                        env.dictionary.learn(wrong: wrong, right: right)
                        wrong = ""; right = ""
                    }.disabled(wrong.isEmpty || right.isEmpty)
                }
            }
            Section("learned words") {
                if env.dictionary.entries.isEmpty {
                    Text("nothing yet").foregroundStyle(.secondary)
                }
                ForEach(env.dictionary.entries) { e in
                    HStack {
                        Text(e.wrong).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                        Text(e.right)
                        Spacer()
                        Text("×\(e.hits)").font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                        Button { env.dictionary.remove(e) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("remove \(e.wrong)")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Calendar + Reminders access for tasks and routines (the system shows its own Allow dialog).
private struct CalendarAccessRow: View {
    @State private var calendar = AppleTools.accessDescription(.event)
    @State private var reminders = AppleTools.accessDescription(.reminder)
    var body: some View {
        LabeledContent("calendar & reminders") {
            HStack {
                Text("calendar: \(calendar) · reminders: \(reminders)").foregroundStyle(.secondary)
                if calendar != "granted" || reminders != "granted" {
                    Button(calendar == "denied" || reminders == "denied" ? "open privacy settings" : "allow") {
                        if calendar == "denied" || reminders == "denied" {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                        } else {
                            Task {
                                _ = await AppleTools.requestAccess(.event)
                                _ = await AppleTools.requestAccess(.reminder)
                                calendar = AppleTools.accessDescription(.event)
                                reminders = AppleTools.accessDescription(.reminder)
                            }
                        }
                    }
                }
            }
        }
    }
}
