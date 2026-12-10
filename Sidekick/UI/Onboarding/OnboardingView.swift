import SwiftUI

/// Setup, as four short steps: welcome → permissions → ai key → try it.
/// Opens at the first step that still needs something, so people who come back for one missing permission or key
/// land right on it.
struct OnboardingView: View {
    let env: AppEnvironment
    @State private var step = 0
    @State private var granted: [Permission: Bool] = [:]
    @State private var key = ""
    @State private var keyStatus: KeyStatus = .idle
    @State private var heardYou = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Set by the snapshot tool to picture each step.
    static var snapshotStep: Int?

    enum KeyStatus: Equatable { case idle, checking, ok(String), failed(String) }

    private var requiredDone: Bool { Permission.allCases.filter(\.isRequired).allSatisfy { granted[$0] == true } }
    private var talkKeys: String { env.settings.data.pushToTalk.symbols }

    var body: some View {
        ZStack {
            AuroraBackground(animated: !reduceMotion)
            VStack(spacing: 0) {
                Group {
                    switch step {
                    case 0: welcome
                    case 1: permissions
                    case 2: aiKey
                    default: tryIt
                    }
                }
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 30)),
                                        removal: .opacity.combined(with: .offset(x: -30))))
                .id(step)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .padding(.horizontal, 36).padding(.top, 40).padding(.bottom, 24)
        }
        .frame(width: 640, height: 620)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .onAppear {
            refresh()
            step = Self.snapshotStep ?? firstOpenStep()
        }
        .onReceive(timer) { _ in refresh() }
        .onChange(of: env.state.phase) { _, p in
            if step == 3, p == .listening || p == .transcribing || p == .thinking { withAnimation(Motion.bouncy) { heardYou = true } }
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            FloatingBuddy(size: 92, animated: !reduceMotion)
            VStack(spacing: 8) {
                Text("yo, i'm sidekick")
                    .font(.system(size: 44, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, Color(red: 0.85, green: 0.8, blue: 1)], startPoint: .top, endPoint: .bottom))
                Text("an ai that lives in your notch. hold \(talkKeys), say what you need, let go. that's it.")
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            NotchDemo(keys: talkKeys, animated: !reduceMotion)
                .padding(.top, 6)
            HStack(spacing: 8) {
                chip("eye", "sees your screen")
                chip("waveform", "talks back")
                chip("hand.point.up.left.fill", "points at stuff")
            }
            Spacer(minLength: 0)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepTitle("quick permissions", "macos asks once per thing. click allow, flip the switch, come back.")
            VStack(spacing: 10) {
                ForEach(Permission.allCases) { p in PermissionRow(permission: p, granted: granted[p] ?? false) }
            }
            if !requiredDone {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                    Text("allowed screen recording but no tick? it only shows up after a relaunch.")
                        .font(.ui(.small)).foregroundStyle(.white.opacity(0.7))
                    Button("relaunch") { env.relaunch() }.buttonStyle(GlassButton())
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var aiKey: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepTitle("plug in a brain", env.state.onDevice == .ready
                      ? "optional: paste a key for a bigger brain. groq is free and fast — takes about a minute to get one."
                      : "paste one api key. groq is free and fast — takes about a minute to get one.")
            HStack(spacing: 10) {
                SecureField("", text: $key, prompt: Text("paste a groq, openrouter or gemini key").foregroundStyle(.white.opacity(0.4)))
                    .textFieldStyle(.plain).font(.ui(.reading))
                    .padding(.horizontal, 14).frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(Color.white.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
                    .onSubmit(saveKey)
                Button(keyStatus == .checking ? "checking…" : "save", action: saveKey)
                    .buttonStyle(GlassButton(prominent: true))
                    .disabled(key.isEmpty || keyStatus == .checking)
            }
            Group {
                switch keyStatus {
                case .ok(let what): Label("\(what) key saved — nice", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                case .failed(let m): Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                case .checking: Label("checking the key…", systemImage: "hourglass").foregroundStyle(.white.opacity(0.7))
                case .idle:
                    if env.state.hasAPIKey {
                        Label("you already have a key saved — you're good", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    } else if env.state.onDevice == .ready {
                        Label("no key? no stress — apple's on-device ai will answer, free and private. a key adds screen vision and faster, smarter replies.",
                              systemImage: "apple.logo").foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            .font(.ui(.body, weight: .medium))
            HStack(spacing: 10) {
                Link(destination: ProviderKind.groq.signupURL) {
                    Label("get a free groq key", systemImage: "arrow.up.right").font(.ui(.body, weight: .semibold))
                }
                .buttonStyle(GlassButton())
                Link(destination: URL(string: "https://aistudio.google.com/apikey")!) {
                    Label("gemini key (for tasks & web search)", systemImage: "arrow.up.right").font(.ui(.body))
                }
                .buttonStyle(GlassButton())
            }
            Text("keys stay on this mac, in a file only your account can read.")
                .font(.ui(.small)).foregroundStyle(.white.opacity(0.5))
            Spacer(minLength: 0)
        }
    }

    private var tryIt: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            FloatingBuddy(size: 84, animated: !reduceMotion, excited: heardYou)
            if heardYou {
                Text("you did it 🎉").font(.system(size: 40, weight: .black, design: .rounded))
                Text("that's the whole trick. hold \(talkKeys) anywhere, anytime.")
                    .font(.system(size: 16, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.72))
            } else {
                Text("now try it").font(.system(size: 40, weight: .black, design: .rounded))
                Text("hold the keys below and say “hey, what's up?”")
                    .font(.system(size: 16, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.72))
                KeyCaps(keys: env.settings.data.pushToTalk.symbols, pressed: env.state.phase == .listening)
                    .padding(.top, 6)
                Group {
                    if !env.state.hotkeyInstalled {
                        Label("the talk keys need accessibility permission first", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                    } else if env.state.whisper != .ready, env.state.whisper != .idle {
                        HStack(spacing: 8) {
                            Text("getting the speech model ready:")
                            WhisperStatusView(state: env.state.whisper).frame(width: 160)
                        }
                        .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .font(.ui(.small))
            }
            Spacer(minLength: 0)
        }
        .onAppear { env.installHotkeysIfNeeded() }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            if step > 0 {
                Button { go(step - 1) } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold)) }
                    .buttonStyle(GlassButton()).help("back")
            }
            Spacer()
            HStack(spacing: 7) {
                ForEach(0..<4) { i in
                    Capsule().fill(Color.white.opacity(i == step ? 0.95 : 0.25))
                        .frame(width: i == step ? 22 : 7, height: 7)
                }
            }
            .animation(Motion.snappy, value: step)
            Spacer()
            switch step {
            case 0:
                Button("let's go →") { go(1) }.buttonStyle(GlassButton(prominent: true)).keyboardShortcut(.defaultAction)
            case 1:
                Button("next →") { go(2) }.buttonStyle(GlassButton(prominent: true)).keyboardShortcut(.defaultAction)
                    .disabled(!requiredDone)
            case 2:
                Button("next →") { go(3) }.buttonStyle(GlassButton(prominent: true)).keyboardShortcut(.defaultAction)
                    .disabled(!env.state.canAnswer)
            default:
                if !heardYou {
                    Button("take the tour") { env.finishOnboarding(); env.startTutorial() }.buttonStyle(GlassButton())
                        .disabled(granted[.accessibility] != true)
                    Button("skip") { env.finishOnboarding() }.buttonStyle(GlassButton())
                } else {
                    Button("start using sidekick") { env.finishOnboarding() }.buttonStyle(GlassButton(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    // MARK: Helpers

    private func go(_ s: Int) { withAnimation(Motion.smooth) { step = s } }

    /// Fresh install → welcome. Coming back for something missing → straight to it.
    private func firstOpenStep() -> Int {
        if !env.settings.data.onboardingDone { return 0 }
        if !PermissionsManager.requiredGranted { return 1 }
        if !env.state.canAnswer { return 2 }
        return 3
    }

    private func stepTitle(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 32, weight: .black, design: .rounded))
            Text(sub).font(.system(size: 15, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.7))
        }
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.ui(.small, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
    }

    private func refresh() {
        var g: [Permission: Bool] = [:]
        for p in Permission.allCases { g[p] = PermissionsManager.isGranted(p) }
        if g != granted { granted = g }
        if g[.accessibility] == true { env.installHotkeysIfNeeded() }
    }

    private func saveKey() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        keyStatus = .checking
        Task {
            // Groq / OpenRouter keys are recognised by their prefix and checked with that provider.
            if let kind = ProviderKind.owner(ofKey: k) {
                do {
                    _ = try await env.saveProviderKey(k, for: kind)
                    keyStatus = .ok(kind.name)
                    key = ""
                } catch {
                    keyStatus = .failed(Friendly.message(error))
                }
                return
            }
            do {
                try await env.gemini.validate(key: k, model: env.settings.data.fastModel)
                env.saveAPIKey(k)
                keyStatus = .ok("gemini")
                key = ""
            } catch GeminiError.modelNotFound(let m) {
                // Key works; model id may need changing in settings.
                env.saveAPIKey(k)
                keyStatus = .failed("key works, but model \"\(m)\" wasn't found — change it in settings")
                key = ""
            } catch let e where GeminiError.couldNotCheck(e) {
                // Offline, rate-limited or Gemini busy: the key may well be fine, so keep it.
                env.saveAPIKey(k)
                keyStatus = .ok("gemini")
                key = ""
            } catch {
                keyStatus = .failed(Friendly.message(error))
            }
        }
    }
}

// MARK: - Pieces

private struct PermissionRow: View {
    let permission: Permission
    let granted: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(granted ? 0.16 : 0.08)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(permission.title).font(.ui(.reading, weight: .semibold))
                    if !permission.isRequired {
                        Text("optional").font(.ui(.caption, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                    }
                }
                Text(permission.why.lowercased()).font(.ui(.small)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
            }
            Spacer()
            if granted {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.success)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button("allow") { PermissionsManager.request(permission) }.buttonStyle(GlassButton())
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
            .strokeBorder(granted ? Theme.success.opacity(0.35) : Color.white.opacity(0.08)))
        .animation(Motion.bouncy, value: granted)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(permission.title), \(granted ? "granted" : "not granted")")
    }

    private var symbol: String {
        switch permission {
        case .microphone: "mic.fill"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .accessibility: "keyboard.fill"
        case .inputMonitoring: "hand.tap.fill"
        }
    }
}

/// Rounded "glass" buttons; `prominent` is the white call-to-action.
private struct GlassButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .bold, design: .rounded))
            .foregroundStyle(prominent ? Color.black : .white)
            .padding(.horizontal, prominent ? 20 : 14).frame(height: 38)
            .background(Capsule().fill(prominent ? Color.white : Color.white.opacity(configuration.isPressed ? 0.2 : 0.1)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(prominent ? 0 : 0.14)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(enabled ? 1 : 0.4)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

/// Slowly drifting colour blobs on near-black.
private struct AuroraBackground: View {
    let animated: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { ctx in
            let t = animated ? ctx.date.timeIntervalSinceReferenceDate : 0
            GeometryReader { g in
                ZStack {
                    Color(red: 0.05, green: 0.04, blue: 0.09)
                    blob(Color(red: 0.55, green: 0.3, blue: 1.0), g.size, x: 0.25 + 0.08 * sin(t * 0.21), y: 0.2 + 0.06 * cos(t * 0.17), r: 0.55)
                    blob(Color(red: 1.0, green: 0.35, blue: 0.6), g.size, x: 0.8 + 0.07 * cos(t * 0.19), y: 0.3 + 0.08 * sin(t * 0.23), r: 0.45)
                    blob(Color(red: 0.2, green: 0.6, blue: 1.0), g.size, x: 0.55 + 0.1 * sin(t * 0.13), y: 0.95 + 0.05 * cos(t * 0.29), r: 0.6)
                }
            }
        }
        .ignoresSafeArea()
    }

    private func blob(_ c: Color, _ s: CGSize, x: Double, y: Double, r: Double) -> some View {
        // A soft radial glow (no blur filter: cheaper, and looks the same everywhere).
        Circle().fill(RadialGradient(colors: [c.opacity(0.5), c.opacity(0.18), c.opacity(0)], center: .center,
                                     startRadius: 0, endRadius: s.width * r * 0.75))
            .frame(width: s.width * r * 1.5, height: s.width * r * 1.5)
            .position(x: s.width * x, y: s.height * y)
    }
}

/// The sidekick cloud, bobbing, with a few twinkles around it.
private struct FloatingBuddy: View {
    let size: CGFloat
    let animated: Bool
    var excited = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { ctx in
            let t = animated ? ctx.date.timeIntervalSinceReferenceDate : 0
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(red: 0.75, green: 0.6, blue: 1).opacity(0.5), .clear], center: .center,
                                             startRadius: 0, endRadius: size * 0.95))
                    .frame(width: size * 1.9, height: size * 1.9)
                BuddyAvatarView(preset: "cloud:\(excited ? 5 : 6)", size: size)
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
                    .offset(y: sin(t * 2.0) * size * 0.06)
                    .rotationEffect(.degrees(sin(t * 1.3) * (excited ? 8 : 3)))
                    .scaleEffect(excited ? 1.1 : 1)
                ForEach(0..<3) { i in
                    let a = t * 0.8 + Double(i) * 2.1
                    Image(systemName: "sparkle")
                        .font(.system(size: size * (0.14 + 0.04 * Double(i)), weight: .bold))
                        .foregroundStyle(.white.opacity(0.55 + 0.45 * abs(sin(a * 1.7))))
                        .offset(x: cos(a) * size * 0.82, y: sin(a) * size * 0.62)
                }
            }
            .frame(width: size * 2, height: size * 1.45)
        }
    }
}

/// A tiny looping "video" of what using sidekick looks like: the notch opens, listens, thinks, answers.
private struct NotchDemo: View {
    let keys: String
    let animated: Bool
    private let loop = 7.0
    private let answer = "your 3pm moved to 4 — want me to tell the group? ✨"

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { ctx in
            let t = animated ? ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: loop) : 4.5
            ZStack(alignment: .top) {
                // a little screen
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.15, blue: 0.26), Color(red: 0.09, green: 0.09, blue: 0.14)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
                // the notch, growing as sidekick works
                let open = t > 0.8 && t < 6.6
                let answering = t > 3.0 && t < 6.6
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        if open && !answering { Waveform(t: t) }
                        if t > 2.0 && !answering { Dots(t: t) }
                        if answering {
                            BuddyAvatarView(preset: "cloud:6", size: 18)
                            Text(String(answer.prefix(Int((t - 3.0) * 26)))).font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.white).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(width: answering ? 360 : (open ? 150 : 90), height: 30)
                    .background(UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14).fill(.black))
                    .animation(.spring(response: 0.45, dampingFraction: 0.75), value: open)
                    .animation(.spring(response: 0.45, dampingFraction: 0.75), value: answering)
                    Spacer()
                    // the keys being held
                    HStack(spacing: 6) {
                        Text(keys).font(.system(size: 13, weight: .bold, design: .rounded))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(t > 0.4 && t < 2.0 ? 0.35 : 0.1)))
                        Text(t < 2.0 ? "holding… “when's my next meeting?”" : (answering ? "sidekick answers out loud" : "thinking…"))
                            .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.bottom, 12)
                }
            }
            .frame(width: 440, height: 120)
        }
        .accessibilityLabel("demo: hold the keys, ask, and sidekick answers from the notch")
    }

    private struct Waveform: View {
        let t: Double
        var body: some View {
            HStack(spacing: 3) {
                ForEach(0..<7) { i in
                    Capsule().fill(Color(red: 0.6, green: 0.85, blue: 1))
                        .frame(width: 3, height: 6 + 12 * abs(sin(t * 9 + Double(i) * 0.8)))
                }
            }
        }
    }

    private struct Dots: View {
        let t: Double
        var body: some View {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(.white.opacity(0.4 + 0.6 * max(0, sin(t * 6 - Double(i))))).frame(width: 5, height: 5)
                }
            }
        }
    }
}

/// Big keyboard keys that light up while held.
private struct KeyCaps: View {
    let keys: String
    let pressed: Bool

    /// "⌃⌥" → ["⌃", "⌥"]; "fn ⌃" → ["fn", "⌃"].
    private var caps: [String] {
        keys.split(separator: " ").flatMap { t in t.allSatisfy { !$0.isLetter } ? t.map(String.init) : [String(t)] }
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, k in
                Text(k).font(.system(size: 30, weight: .bold, design: .rounded))
                    .frame(minWidth: 64, minHeight: 64)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(pressed ? 0.9 : 0.1)))
                    .foregroundStyle(pressed ? Color.black : .white)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.25)))
                    .offset(y: pressed ? 3 : 0)
                    .shadow(color: .black.opacity(pressed ? 0.1 : 0.4), radius: pressed ? 2 : 8, y: pressed ? 1 : 5)
            }
        }
        .animation(Motion.snappy, value: pressed)
    }
}

struct WhisperStatusView: View {
    let state: WhisperKitSTT.LoadState
    var body: some View {
        switch state {
        case .idle: Text("waiting…").foregroundStyle(.secondary)
        case .downloading(let p):
            VStack(alignment: .leading) {
                ProgressView(value: p)
                Text("downloading… \(Int(p * 100))%").font(.ui(.caption)).foregroundStyle(.secondary)
            }
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("warming up…").foregroundStyle(.secondary) }
        case .ready: Label("ready", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .failed(let m): Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
        }
    }
}
