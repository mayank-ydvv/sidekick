import SwiftUI

/// Settings → guide: every feature with a short looping demo (drawn with your own keys and cursor), the steps, and tips.
struct GuideTab: View {
    let env: AppEnvironment
    @State private var selected = "ask"
    @State private var origin = Date()
    /// Set while paused: the moment the demo is held at.
    @State private var pausedAt: Double? = Motion.reduceMotion ? 0 : nil
    private let demos = GuideDemo.all()

    private var demo: GuideDemo { demos.first { $0.id == selected } ?? demos[0] }
    private var keys: GuideKeys { GuideKeys(env.settings.data) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("how to use sidekick").font(.title3.weight(.bold))
                    Text("pick a feature to watch how it works. the demos use your own keys and cursor design.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                picker
                player
                details
                cheatSheet
            }
            .padding(20)
        }
    }

    // MARK: Feature picker

    private var picker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8)], spacing: 8) {
            ForEach(demos) { d in
                Button { select(d.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: d.icon).font(.system(size: 11, weight: .semibold)).frame(width: 16)
                        Text(d.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(d.id == selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.1)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(d.id == selected ? Color.accentColor.opacity(0.7) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(d.id == selected ? .isSelected : [])
            }
        }
    }

    private func select(_ id: String) {
        selected = id
        origin = Date()
        if pausedAt != nil { pausedAt = 0 }
    }

    // MARK: Player

    private func time(_ now: Date) -> Double {
        pausedAt ?? now.timeIntervalSince(origin).truncatingRemainder(dividingBy: demo.duration)
    }

    private var player: some View {
        let d = demo, k = keys, style = env.settings.data.cursor
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: pausedAt != nil)) { ctx in
            let t = time(ctx.date)
            VStack(spacing: 8) {
                GuideScene(frame: d.frame(t, k), prev: d.frame(max(0, t - 0.05), k), style: style)
                    .accessibilityElement()
                    .accessibilityLabel("demo of \(d.title): " + d.steps(k).map(\.text).joined(separator: ", then "))
                HStack(spacing: 10) {
                    Button { togglePause(at: t) } label: {
                        Image(systemName: pausedAt == nil ? "pause.fill" : "play.fill").frame(width: 16)
                    }
                    .help(pausedAt == nil ? "pause" : "play")
                    Button { jump(to: 0) } label: { Image(systemName: "arrow.counterclockwise").frame(width: 16) }
                        .help("start again")
                    ProgressView(value: t, total: d.duration).progressViewStyle(.linear)
                }
                .buttonStyle(.borderless)
                stepList(d.steps(k), now: t)
            }
        }
    }

    private func togglePause(at t: Double) {
        if let p = pausedAt {
            origin = Date().addingTimeInterval(-p)
            pausedAt = nil
        } else {
            pausedAt = t
        }
    }

    private func jump(to s: Double) {
        origin = Date().addingTimeInterval(-s)
        if pausedAt != nil { pausedAt = s }
    }

    private func stepList(_ steps: [(at: Double, text: String)], now t: Double) -> some View {
        let current = steps.lastIndex { $0.at <= t } ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                Button { jump(to: s.at) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.system(size: 11, weight: .bold, design: .rounded))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(i == current ? Color.accentColor : Color.secondary.opacity(0.2)))
                            .foregroundStyle(i == current ? .white : .primary)
                        Text(s.text).font(.system(size: 12.5, weight: i == current ? .semibold : .regular))
                            .foregroundStyle(i == current ? .primary : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("jump to this step")
            }
        }
        .padding(.top, 4)
    }

    // MARK: Text

    private var details: some View {
        let d = demo
        return VStack(alignment: .leading, spacing: 8) {
            Label(d.title, systemImage: d.icon).font(.headline)
            Text(d.blurb).font(.callout).fixedSize(horizontal: false, vertical: true)
            let tips = d.tips(keys)
            if !tips.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(tips, id: \.self) { tip in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "lightbulb").font(.caption).foregroundStyle(.yellow)
                            Text(tip).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.08)))
    }

    private var cheatSheet: some View {
        let k = keys
        var rows: [(String, String)] = [
            ("hold \(k.talk)", "ask out loud. let go when you've finished talking"),
            ("hold \(k.talk) + move the mouse", "circle something, then ask about it"),
            ("hold \(k.dictate)", "dictate into any app"),
            ("double-tap \(k.dictate)", "hands-free dictation (stops after 3 s of quiet)"),
            ("hold \(k.dictate) + circle", "write about what you circled"),
            ("triple-tap \(k.alwaysOn)", "always listening on or off"),
            (k.home, "open the notch chat"),
        ]
        if k.appsOn {
            rows.append((k.app, "open an app in the notch, or put it back"))
            rows.append((k.favorite + "…9", "your favorite apps in the notch"))
        }
        rows += k.commands.map { ($0.keys, $0.name.lowercased() + " (select text first)") }
        rows.append(("esc", "stop whatever sidekick is doing"))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("your keys").font(.headline)
                Spacer()
                Button("change keys") { env.state.settingsTab = "shortcuts" }.buttonStyle(.link)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        Text(r.0).font(.system(.callout, design: .rounded).weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
                        Text(r.1).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Text("“hold” means keep the keys pressed the whole time you talk or circle, then let go. a quick tap doesn't start anything.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.08)))
    }
}
