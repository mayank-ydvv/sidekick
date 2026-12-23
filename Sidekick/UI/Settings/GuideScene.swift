import AppKit
import SwiftUI

// The guide's "videos": a tiny Mac screen drawn from a script, so every demo shows your own keys and cursor design,
// works offline and stays in step with the app. A script turns a time (seconds into the loop) into a `GuideFrame`.

/// Everything visible at one moment of a demo. Positions are 0–1 across and down the scene.
struct GuideFrame {
    enum Window { case page, email, doc, browser }
    enum Notch: Equatable {
        case idle, listening, thinking
        case speaking(String)
        case working(String)
        case done(String)
        case chat(question: String, answer: String)
        case card(title: String, text: String)
        case hover
        case recording(String)
        /// Another app's window under the notch.
        case app(title: String, lines: [String], typing: String)
    }

    var window: Window = .page
    /// Key caps shown at the bottom, and whether they're pressed right now.
    var keys: [String] = []
    var held = false
    /// A small note next to the keys ("double-tap", "triple-tap").
    var keyNote: String?
    var mouse: CGPoint = CGPoint(x: 0.62, y: 0.66)
    /// Seconds since a click (shows a ripple for a moment).
    var click: Double?
    /// nil: the buddy sits next to the mouse.
    var buddy: CGPoint?
    /// What the user is saying, shown in a speech bubble.
    var said: String?
    var notch: Notch = .idle
    /// A loop drawn by the user (0–1 of the way round) around a rectangle.
    var ink: (rect: CGRect, progress: Double)?
    /// A circle drawn by the buddy.
    var circle: (rect: CGRect, progress: Double, opacity: Double)?
    var label: (text: String, at: CGPoint)?
    /// Text in the window's text box, and whether a caret blinks there.
    var field = ""
    var caret = false
    /// Part of the field that's selected (0–1 of its length).
    var selected: Double = 0
    var menuOpen = false
    var success: CGPoint?
    /// Overrides the cursor design (the cursor demo cycles through some).
    var design: CursorStyle?
}

/// The user's keys, as caps ("⌃", "⌥") and as text ("⌃⌥").
struct GuideKeys {
    var talk: String
    var dictate: String
    var alwaysOn: String
    var home: String
    var commands: [(name: String, keys: String)]
    /// Apps in the notch: the shortcut, the first favorite's keys, and whether it's switched on.
    var app: String
    var favorite: String
    var appsOn: Bool

    init(_ d: SettingsData) {
        talk = d.pushToTalk.symbols
        dictate = d.dictateKeys.symbols
        alwaysOn = d.alwaysOnKey.symbols
        home = d.homeChord.symbols
        app = d.apps.chord.symbols
        favorite = AppsInNotchSettings.favoriteModifiers.symbols + "1"
        appsOn = d.apps.on
        commands = d.aiCommands.filter(\.enabled).compactMap { c in c.chord.map { (c.name, $0.symbols) } }
    }

    /// "⌃⌥" → ["⌃", "⌥"]; "fn ⌃" → ["fn", "⌃"]; "⌃⇧⌘G" → ["⌃", "⇧", "⌘", "G"]; "⌥space" → ["⌥", "space"].
    static func caps(_ s: String) -> [String] {
        s.split(separator: " ").flatMap { t -> [String] in
            let modifiers = t.prefix { "⌃⌥⇧⌘".contains($0) }, key = t.dropFirst(modifiers.count)
            return modifiers.map(String.init) + (key.isEmpty ? [] : [String(key)])
        }
    }
}

// MARK: - Timing helpers

enum GuideTime {
    /// 0 before `a`, 1 after `b`, eased in between.
    static func p(_ t: Double, _ a: Double, _ b: Double) -> Double {
        guard b > a else { return t >= a ? 1 : 0 }
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }

    /// Linear version (for typing and drawing at an even pace).
    static func lin(_ t: Double, _ a: Double, _ b: Double) -> Double {
        guard b > a else { return t >= a ? 1 : 0 }
        return min(1, max(0, (t - a) / (b - a)))
    }

    static func mix(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
    }

    /// Moves through keyframes (time, point), easing between each pair.
    static func track(_ t: Double, _ keys: [(Double, CGPoint)]) -> CGPoint {
        guard var prev = keys.first else { return .zero }
        if t <= prev.0 { return prev.1 }
        for k in keys.dropFirst() {
            if t <= k.0 { return mix(prev.1, k.1, p(t, prev.0, k.0)) }
            prev = k
        }
        return prev.1
    }

    /// A curved flight (like the buddy's): bows sideways on the way.
    static func fly(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint {
        let m = mix(a, b, k)
        let bow = sin(.pi * k) * 0.06
        return CGPoint(x: m.x - (b.y - a.y) * bow * 2, y: m.y + (b.x - a.x) * bow)
    }

    /// The first `k` (0–1) of `s`, as if being typed.
    static func typed(_ s: String, _ k: Double) -> String {
        String(s.prefix(Int((Double(s.count) * k).rounded(.down))))
    }

    /// A point on a loop around `r`, starting at the upper left and going clockwise with a little overshoot.
    static func around(_ r: CGRect, _ k: Double) -> CGPoint {
        let a = -.pi * 0.8 + 2 * .pi * 1.08 * k
        let wob = 1 + 0.04 * sin(k * 9)
        return CGPoint(x: r.midX + cos(a) * r.width * 0.57 * wob, y: r.midY + sin(a) * r.height * 0.72 * wob)
    }
}

// MARK: - The scene

/// Draws a `GuideFrame`: a mini Mac with a notch, one app window, the pointer, the buddy and the keys being held.
struct GuideScene: View {
    let frame: GuideFrame
    let prev: GuideFrame
    let style: CursorStyle
    static let size = CGSize(width: 540, height: 320)
    private var W: CGFloat { Self.size.width }
    private var H: CGFloat { Self.size.height }

    var body: some View {
        ZStack(alignment: .topLeading) {
            desktop
            GuideWindowView(frame: frame, size: Self.size)
            loops
            if let l = frame.label { labelBubble(l.text, at: l.at) }
            if let s = frame.success { successBurst(at: s) }
            notch
            buddyView
            pointer
            bottomBar
        }
        .frame(width: W, height: H)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }

    private func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * W, y: p.y * H) }

    private var desktop: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.24, green: 0.2, blue: 0.42), Color(red: 0.1, green: 0.12, blue: 0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 10) {
                Image(systemName: "applelogo").font(.system(size: 9, weight: .semibold))
                Text(windowApp).font(.system(size: 9, weight: .bold))
                Spacer()
                Text("9:41").font(.system(size: 9, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 12)
            .frame(height: 18)
            .background(Color.black.opacity(0.25))
        }
        .frame(width: W, height: H)
    }

    private var windowApp: String {
        switch frame.window {
        case .page: "Safari"
        case .email: "Mail"
        case .doc: "Notes"
        case .browser: "Chrome"
        }
    }

    // MARK: Marks

    private func loopPath(_ r: CGRect) -> Path {
        Path { p in
            for i in 0...80 {
                let pt = at(GuideTime.around(r, Double(i) / 80))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
        }
    }

    private var inkColor: Color { Color(nsColor: style.inkColor) }

    @ViewBuilder private var loops: some View {
        if let ink = frame.ink {
            loopPath(ink.rect).trim(from: 0, to: ink.progress)
                .stroke(inkColor.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        if let c = frame.circle {
            loopPath(c.rect).trim(from: 0, to: c.progress)
                .stroke(inkColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .opacity(c.opacity)
        }
    }

    private func labelBubble(_ text: String, at p: CGPoint) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(inkColor))
            .fixedSize()
            .position(at(p))
    }

    private func successBurst(at p: CGPoint) -> some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.green)
            .background(Circle().fill(.white).padding(3))
            .position(at(p))
    }

    // MARK: Pointer and buddy

    private var pointer: some View {
        let p = at(frame.mouse)
        return ZStack(alignment: .topLeading) {
            if let c = frame.click, c < 0.45 {
                Circle().stroke(Color.white.opacity(1 - c / 0.45), lineWidth: 2)
                    .frame(width: 10 + c * 50, height: 10 + c * 50)
                    .position(p)
            }
            ArrowShape().fill(.black).overlay(ArrowShape().stroke(.white, lineWidth: 1.2))
                .frame(width: 12, height: 18)
                .position(x: p.x + 5, y: p.y + 8)
        }
    }

    private func buddyPoint(_ f: GuideFrame) -> CGPoint {
        f.buddy ?? CGPoint(x: f.mouse.x + 0.035, y: f.mouse.y + 0.06)
    }

    private var buddyView: some View {
        let s = frame.design ?? style
        let p = buddyPoint(frame), q = buddyPoint(prev)
        let dx = (p.x - q.x) * W, dy = (p.y - q.y) * H
        let moving = hypot(dx, dy) > 0.3
        let heading = moving ? atan2(dy, dx) : -.pi * 0.75
        return GuideBuddy(style: s, heading: s.shape.rotates ? heading : 0)
            .position(at(p))
    }

    // MARK: Notch

    private var notch: some View {
        GuideNotchView(notch: frame.notch, width: W, height: H)
            .frame(width: W, alignment: .center)
    }

    // MARK: Keys and speech

    private var bottomBar: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 8) {
                if !frame.keys.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(frame.keys.enumerated()), id: \.offset) { _, k in
                            Text(k).font(.system(size: k.count > 1 ? 10 : 13, weight: .bold, design: .rounded))
                                .frame(minWidth: 26, minHeight: 26)
                                .padding(.horizontal, k.count > 1 ? 4 : 0)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.white.opacity(frame.held ? 0.92 : 0.14)))
                                .foregroundStyle(frame.held ? Color.black : .white)
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.3)))
                                .offset(y: frame.held ? 2 : 0)
                        }
                        if let n = frame.keyNote {
                            Text(n).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.85))
                                .padding(.leading, 4)
                        }
                    }
                }
                Spacer()
                if let said = frame.said, !said.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "mic.fill").font(.system(size: 9))
                        Text("“\(said)”").font(.system(size: 11, weight: .medium, design: .rounded)).lineLimit(1)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(.white))
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                }
            }
            .padding(10)
        }
        .frame(width: W, height: H)
    }
}

/// The classic Mac arrow pointer.
struct ArrowShape: Shape {
    func path(in r: CGRect) -> Path {
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 0.84), (0.3, 0.64), (0.5, 1), (0.66, 0.93), (0.47, 0.6), (0.9, 0.6)]
        return Path { p in
            p.move(to: CGPoint(x: r.minX + pts[0].0 * r.width, y: r.minY + pts[0].1 * r.height))
            for q in pts.dropFirst() { p.addLine(to: CGPoint(x: r.minX + q.0 * r.width, y: r.minY + q.1 * r.height)) }
            p.closeSubpath()
        }
    }
}

/// The buddy in your cursor design (shape and colour; trails and glow are left to the real thing).
struct GuideBuddy: View {
    let style: CursorStyle
    let heading: CGFloat

    var body: some View {
        let color = Color(nsColor: CursorStyle.color(style.color))
        Group {
            if style.shape == .emoji {
                Text(style.emoji.isEmpty ? "✨" : style.emoji).font(.system(size: 16))
            } else {
                // The shape is centred on (0, 0); move it to the middle of a 40 × 40 box.
                let path = Path(style.shape.path).applying(CGAffineTransform(a: 1.7, b: 0, c: 0, d: -1.7, tx: 20, ty: 20))
                ZStack {
                    path.fill(color)
                    if style.outline { path.stroke(.white.opacity(0.9), lineWidth: 1) }
                }
                .shadow(color: color.opacity(0.6), radius: 4)
            }
        }
        .frame(width: 40, height: 40)
        .rotationEffect(.radians(Double(heading)))
    }
}

/// The notch at the top of the mini screen: grows to show listening, thinking, answers, chat and cards.
struct GuideNotchView: View {
    let notch: GuideFrame.Notch
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            content(t)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous).fill(.black))
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: notch)
        }
    }

    @ViewBuilder private func content(_ t: Double) -> some View {
        switch notch {
        case .idle:
            Color.clear.frame(width: 76, height: 18)
        case .hover:
            Color.clear.frame(width: 110, height: 26)
        case .listening:
            HStack(spacing: 2.5) {
                ForEach(0..<6) { i in
                    Capsule().fill(Color(red: 0.4, green: 0.95, blue: 1))
                        .frame(width: 2.5, height: 4 + 9 * abs(sin(t * 9 + Double(i) * 0.8)))
                }
            }
            .frame(width: 120, height: 22)
        case .thinking:
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(.white.opacity(0.35 + 0.65 * max(0, sin(t * 6 - Double(i))))).frame(width: 5, height: 5)
                }
            }
            .frame(width: 110, height: 22)
        case .speaking(let s):
            row(icon: "waveform", tint: Color(red: 0.75, green: 0.6, blue: 1), text: s)
        case .working(let s):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).tint(.white)
                Text(s).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 24).fixedSize()
        case .done(let s):
            row(icon: "checkmark.circle.fill", tint: .green, text: s)
        case .recording(let s):
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 7, height: 7).opacity(0.5 + 0.5 * sin(t * 4))
                Text(s).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            .padding(.horizontal, 12).frame(height: 24).fixedSize()
        case .chat(let q, let a):
            VStack(alignment: .leading, spacing: 6) {
                HStack { Spacer(); bubble(q, user: true) }
                if !a.isEmpty { bubble(a, user: false) }
                Spacer(minLength: 0)
                HStack {
                    Text("ask anything…").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
                    Spacer()
                }
                .padding(6).background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.08)))
            }
            .padding(10)
            .frame(width: width * 0.56, height: height * 0.5)
        case .card(let title, let text):
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                Text(text).font(.system(size: 10, design: .rounded)).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(width: width * 0.5, alignment: .leading)
        case .app(let title, let lines, let typing):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 6, height: 6) }
                    Spacer()
                    Text(title).font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.7))
                    Spacer()
                    Color.clear.frame(width: 26, height: 1)
                }
                ForEach(lines, id: \.self) { l in
                    Text(l).font(.system(size: 9.5)).foregroundStyle(.black.opacity(0.75))
                }
                Text(typing + (Int(t * 2) % 2 == 0 ? "|" : " ")).font(.system(size: 9.5)).foregroundStyle(.black)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: width * 0.5, height: height * 0.42)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(white: 0.96)))
            .padding(EdgeInsets(top: 20, leading: 7, bottom: 7, trailing: 7))
        }
    }

    private func row(icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
            Text(text).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white).lineLimit(1)
        }
        .padding(.horizontal, 12).frame(minWidth: 110).frame(height: 24).fixedSize()
    }

    private func bubble(_ s: String, user: Bool) -> some View {
        Text(s).font(.system(size: 10, design: .rounded)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8).fill(user ? Color.accentColor.opacity(0.8) : Color.white.opacity(0.12)))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The app window in the middle of the mini screen. Things the demos point at sit at fixed spots (see `GuideSpot`).
struct GuideWindowView: View {
    let frame: GuideFrame
    let size: CGSize

    private func r(_ n: CGRect) -> CGRect {
        CGRect(x: n.minX * size.width, y: n.minY * size.height, width: n.width * size.width, height: n.height * size.height)
    }

    var body: some View {
        let w = r(GuideSpot.window)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.97))
                .frame(width: w.width, height: w.height)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                .position(x: w.midX, y: w.midY)
            HStack(spacing: 4) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 7, height: 7) }
                Spacer()
                Text(title).font(.system(size: 9, weight: .semibold)).foregroundStyle(.black.opacity(0.5))
                Spacer()
            }
            .padding(.horizontal, 9)
            .frame(width: w.width, height: 18)
            .position(x: w.midX, y: w.minY + 9)
            content
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private var title: String {
        switch frame.window {
        case .page: "acme.com — pricing"
        case .email: "Tuesday?"
        case .doc: "launch notes"
        case .browser: "github.com"
        }
    }

    private func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 10, weight: Font.Weight = .regular,
                      color: Color = .black.opacity(0.75)) -> some View {
        Text(s).font(.system(size: size, weight: weight)).foregroundStyle(color).fixedSize()
            .position(x: x * self.size.width, y: y * self.size.height)
    }

    private func box(_ n: CGRect, fill: Color, corner: CGFloat = 6, stroke: Color = .clear) -> some View {
        let b = r(n)
        return RoundedRectangle(cornerRadius: corner, style: .continuous).fill(fill)
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(stroke))
            .frame(width: b.width, height: b.height).position(x: b.midX, y: b.midY)
    }

    @ViewBuilder private var content: some View {
        switch frame.window {
        case .page: page
        case .email: email
        case .doc: doc
        case .browser: browser
        }
    }

    @ViewBuilder private var page: some View {
        box(CGRect(x: 0.07, y: 0.186, width: 0.26, height: 0.674), fill: Color(white: 0.92), corner: 0)
        ForEach(Array(GuideSpot.sidebar.enumerated()), id: \.offset) { i, item in
            let rr = GuideSpot.sidebarRow(i)
            box(rr, fill: i == 0 ? Color.accentColor.opacity(0.18) : .clear)
            Text(item).font(.system(size: 9.5)).foregroundStyle(.black.opacity(0.75)).lineLimit(1)
                .frame(width: rr.width * size.width - 10, alignment: .leading)
                .position(x: rr.midX * size.width, y: rr.midY * size.height)
        }
        text("Pricing", 0.43, 0.25, size: 15, weight: .bold, color: .black.opacity(0.85))
        box(GuideSpot.chart, fill: .white, stroke: .black.opacity(0.1))
        text("Q3 revenue", GuideSpot.chart.midX, GuideSpot.chart.minY + 0.04, size: 8.5, weight: .semibold)
        ForEach(0..<5) { i in
            let h = [0.07, 0.1, 0.09, 0.14, 0.18][i]
            let x = GuideSpot.chart.minX + 0.03 + Double(i) * 0.04
            box(CGRect(x: x, y: GuideSpot.chart.maxY - 0.02 - h, width: 0.025, height: h), fill: Color.accentColor.opacity(0.75), corner: 2)
        }
        text("Pro · $12 / month", 0.76, 0.38, size: 10, weight: .semibold)
        text("Team · $30 / month", 0.76, 0.46, size: 10, weight: .semibold)
        text("cancel any time", 0.76, 0.54, size: 9, color: .black.opacity(0.45))
        box(GuideSpot.checkout, fill: Color.accentColor, corner: 7)
        text("Checkout", GuideSpot.checkout.midX, GuideSpot.checkout.midY, size: 10, weight: .bold, color: .white)
    }

    @ViewBuilder private var email: some View {
        text("Alex Chen", 0.18, 0.25, size: 10, weight: .bold)
        text("to me · 9:12", 0.3, 0.25, size: 9, color: .black.opacity(0.45))
        box(GuideSpot.emailBody, fill: .white, stroke: .black.opacity(0.08))
        text("Hi! Can we meet on Tuesday at 3pm", GuideSpot.emailBody.midX, GuideSpot.emailBody.minY + 0.07, size: 10)
        text("to go over the launch plan?", GuideSpot.emailBody.midX, GuideSpot.emailBody.minY + 0.13, size: 10)
        box(GuideSpot.reply, fill: .white, stroke: Color.accentColor.opacity(frame.caret ? 0.8 : 0.2))
        if frame.field.isEmpty {
            text("reply…", GuideSpot.reply.minX + 0.05, GuideSpot.reply.minY + 0.05, size: 9.5, color: .black.opacity(0.3))
        }
        fieldText(in: GuideSpot.reply)
    }

    @ViewBuilder private var doc: some View {
        ForEach(Array(["File", "Edit", "View"].enumerated()), id: \.offset) { i, m in
            Text(m).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.black.opacity(0.7))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(i == 0 && frame.menuOpen ? Color.accentColor.opacity(0.25) : .clear))
                .fixedSize()
                .position(x: (GuideSpot.file.x + Double(i) * 0.07) * size.width, y: GuideSpot.file.y * size.height)
        }
        box(GuideSpot.textArea, fill: .white, stroke: Color.accentColor.opacity(frame.caret ? 0.7 : 0.12))
        fieldText(in: GuideSpot.textArea)
        if frame.menuOpen {
            box(GuideSpot.menu, fill: .white, corner: 6, stroke: .black.opacity(0.15))
            ForEach(Array(["New", "Open…", "Export as PDF…"].enumerated()), id: \.offset) { i, item in
                let y = GuideSpot.menu.minY + 0.04 + Double(i) * 0.055
                Text(item).font(.system(size: 9.5)).foregroundStyle(.black.opacity(0.8)).lineLimit(1)
                    .frame(width: GuideSpot.menu.width * size.width - 14, alignment: .leading)
                    .position(x: GuideSpot.menu.midX * size.width, y: y * size.height)
            }
        }
    }

    @ViewBuilder private var browser: some View {
        box(CGRect(x: 0.2, y: 0.215, width: 0.6, height: 0.05), fill: Color(white: 0.9), corner: 8)
        text("github.com", 0.5, 0.24, size: 9)
        Image(systemName: "cat.circle.fill").font(.system(size: 34)).foregroundStyle(.black.opacity(0.8))
            .position(x: 0.5 * size.width, y: 0.45 * size.height)
        text("Let's build from here", 0.5, 0.6, size: 13, weight: .bold, color: .black.opacity(0.85))
    }

    /// The text box's contents, wrapping, with the selection and caret.
    private func fieldText(in n: CGRect) -> some View {
        let b = r(n)
        let cut = frame.field.index(frame.field.startIndex, offsetBy: Int(Double(frame.field.count) * frame.selected))
        let sel = String(frame.field[..<cut]), rest = String(frame.field[cut...])
        var a = AttributedString(sel)
        a.backgroundColor = Color.accentColor.opacity(0.3)
        var t = a + AttributedString(rest)
        if frame.caret, Int(Date().timeIntervalSinceReferenceDate * 2) % 2 == 0 { t += AttributedString("|") }
        return Text(t).font(.system(size: 10)).foregroundStyle(.black.opacity(0.85))
            .frame(width: b.width - 16, height: b.height - 12, alignment: .topLeading)
            .position(x: b.midX, y: b.midY)
    }
}

/// Where things sit in the mini screen (0–1 across and down), so scripts can point at them.
enum GuideSpot {
    static let window = CGRect(x: 0.07, y: 0.13, width: 0.86, height: 0.73)
    static let sidebar = ["inbox", "web app codebase review", "gesture fps notes", "q3 planning"]
    static func sidebarRow(_ i: Int) -> CGRect { CGRect(x: 0.08, y: 0.22 + Double(i) * 0.075, width: 0.24, height: 0.06) }
    static let chart = CGRect(x: 0.37, y: 0.33, width: 0.24, height: 0.3)
    static let checkout = CGRect(x: 0.67, y: 0.68, width: 0.18, height: 0.08)
    static let emailBody = CGRect(x: 0.12, y: 0.3, width: 0.76, height: 0.2)
    static let reply = CGRect(x: 0.12, y: 0.56, width: 0.76, height: 0.24)
    /// The File menu in the notes window's toolbar (Edit and View follow it).
    static let file = CGPoint(x: 0.12, y: 0.225)
    static let menu = CGRect(x: 0.095, y: 0.25, width: 0.2, height: 0.19)
    static let exportItem = CGPoint(x: 0.17, y: 0.4)
    static let textArea = CGRect(x: 0.12, y: 0.28, width: 0.76, height: 0.5)
    /// Where the pointer rests between actions.
    static let rest = CGPoint(x: 0.62, y: 0.66)
}
