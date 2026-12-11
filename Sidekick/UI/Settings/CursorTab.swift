import AppKit
import SwiftUI

/// Settings → cursor: pick a design for the buddy cursor, or make your own (shape, colours, theme, trail, size).
struct CursorTab: View {
    let env: AppEnvironment
    @State private var previewMood: BuddyCursorLayer.Mood = .idle
    @State private var saveName = ""

    private var s: AppSettings { env.settings }
    private var style: CursorStyle { s.data.cursor }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                playground
                ForEach(CursorStyle.categories, id: \.self) { cat in
                    designs(cat, CursorStyle.presets.filter { $0.category == cat })
                }
                if !s.data.savedCursors.isEmpty { designs("your designs", s.data.savedCursors, deletable: true) }
                editor
            }
            .padding(20)
        }
        .onChange(of: s.data.cursor) { _, _ in env.coordinator.overlay.applyCursorStyle() }
    }

    // MARK: Playground

    private var playground: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                CursorPreview(style: style, mood: previewMood, playground: true, zoom: 1.5)
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(red: 0.11, green: 0.115, blue: 0.16)))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text("move your mouse here to try it")
                    .font(.caption).foregroundStyle(.white.opacity(0.55)).padding(10)
            }
            HStack {
                Text(style.name).font(.headline)
                Spacer()
                Picker("", selection: $previewMood) {
                    Text("idle").tag(BuddyCursorLayer.Mood.idle)
                    Text("listening").tag(BuddyCursorLayer.Mood.listening)
                    Text("thinking").tag(BuddyCursorLayer.Mood.thinking)
                    Text("speaking").tag(BuddyCursorLayer.Mood.speaking)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
    }

    // MARK: Designs

    private func designs(_ title: String, _ items: [CursorStyle], deletable: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 10)], spacing: 10) {
                ForEach(items) { item in
                    let selected = item.id == style.id
                    Button { s.data.cursor = item } label: {
                        VStack(spacing: 6) {
                            CursorPreview(style: item, mood: .idle, playground: false, zoom: 1.9)
                                .frame(height: 56)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.11, green: 0.115, blue: 0.16)))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                            Text(item.name).font(.caption).lineLimit(1)
                                .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.name) cursor\(selected ? ", selected" : "")")
                    .contextMenu {
                        if deletable {
                            Button("delete design", role: .destructive) { s.data.savedCursors.removeAll { $0.id == item.id } }
                        }
                    }
                }
            }
        }
    }

    // MARK: Make your own

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("make your own").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("shape")
                    Picker("", selection: bind(\.shape)) {
                        ForEach(CursorStyle.Shape.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                if style.shape == .emoji {
                    GridRow {
                        Text("emoji")
                        HStack(spacing: 6) {
                            TextField("", text: Binding(get: { style.emoji }, set: { v in
                                let t = String(v.trimmingCharacters(in: .whitespaces).prefix(2))
                                if !t.isEmpty { edit { $0.emoji = t } }
                            }))
                            .frame(width: 44).textFieldStyle(.roundedBorder)
                            ForEach(["✨", "🐱", "🐶", "🦄", "👻", "🔥", "💖", "⭐️", "🍕", "🚀", "🐸", "🌈"], id: \.self) { e in
                                Button(e) { edit { $0.emoji = e } }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
                GridRow {
                    Text("colour")
                    swatches(bind(\.color))
                }
                if style.theme == .gradient || [.sparkles, .hearts, .bubbles].contains(style.trail) {
                    GridRow {
                        Text(style.theme == .gradient ? "second colour" : "trail colour")
                        swatches(bind(\.color2))
                    }
                }
                GridRow {
                    Text("theme")
                    Picker("", selection: bind(\.theme)) {
                        ForEach(CursorStyle.Theme.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                GridRow {
                    Text("trail")
                    Picker("", selection: bind(\.trail)) {
                        ForEach(CursorStyle.Trail.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                GridRow {
                    Text("size")
                    Picker("", selection: bind(\.size)) {
                        Text("small").tag(0.8)
                        Text("normal").tag(1.0)
                        Text("big").tag(1.3)
                        Text("huge").tag(1.6)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                GridRow {
                    Text("glow")
                    Slider(value: bind(\.glow), in: 0...1).frame(width: 220)
                }
                GridRow {
                    Text("outline")
                    Toggle("white edge (easier to see)", isOn: bind(\.outline))
                }
            }
            HStack {
                TextField("name your design", text: $saveName).textFieldStyle(.roundedBorder).frame(width: 200)
                Button("save design") { save() }
                    .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Button("back to default") { s.data.cursor = .default }
            }
            Text("the circles sidekick draws use your cursor's colour too.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func swatches(_ hex: Binding<String>) -> some View {
        HStack(spacing: 6) {
            ForEach(CursorStyle.swatches, id: \.self) { h in
                Button { hex.wrappedValue = h } label: {
                    Circle().fill(Color(nsColor: CursorStyle.color(h)))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(hex.wrappedValue.uppercased() == h ? 0.9 : 0.15),
                                                       lineWidth: hex.wrappedValue.uppercased() == h ? 2 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("colour \(h)")
            }
            ColorPicker("", selection: Binding(get: { Color(nsColor: CursorStyle.color(hex.wrappedValue)) },
                                               set: { hex.wrappedValue = CursorStyle.hex(NSColor($0)) }),
                        supportsOpacity: false)
                .labelsHidden()
        }
    }

    /// Editing a preset turns it into "my design" (so the preset itself stays as it was).
    private func edit(_ change: (inout CursorStyle) -> Void) {
        var c = s.data.cursor
        change(&c)
        if !c.id.hasPrefix("custom") { c.id = "custom"; c.name = "my design"; c.category = "yours" }
        s.data.cursor = c
    }

    private func bind<T>(_ kp: WritableKeyPath<CursorStyle, T>) -> Binding<T> {
        Binding(get: { s.data.cursor[keyPath: kp] }, set: { v in edit { $0[keyPath: kp] = v } })
    }

    private func save() {
        var c = s.data.cursor
        c.id = "custom-\(UUID().uuidString.prefix(8))"
        c.name = saveName.trimmingCharacters(in: .whitespaces).lowercased()
        c.category = "yours"
        s.data.savedCursors.append(c)
        s.data.cursor = c
        saveName = ""
    }
}

/// The real buddy layer, drawn in a little box. The playground version follows your mouse (with its trail) and
/// wanders on its own when the mouse is away.
struct CursorPreview: NSViewRepresentable {
    var style: CursorStyle
    var mood: BuddyCursorLayer.Mood
    var playground: Bool
    /// Drawn bigger than on screen, so the design is easy to see.
    var zoom: CGFloat = 1

    func makeNSView(context: Context) -> CursorPreviewNSView {
        let v = CursorPreviewNSView(playground: playground)
        v.zoom = zoom
        v.update(style, mood: mood)
        return v
    }

    func updateNSView(_ v: CursorPreviewNSView, context: Context) { v.update(style, mood: mood) }

    static func dismantleNSView(_ v: CursorPreviewNSView, coordinator: ()) { v.stop() }
}

final class CursorPreviewNSView: NSView {
    private let buddy = BuddyCursorLayer()
    private let trail = CursorTrail()
    private let playground: Bool
    private var timer: Timer?
    private var t: Double = 0
    private var hovering = false
    private var current: CursorStyle?
    private var mood: BuddyCursorLayer.Mood = .idle
    var zoom: CGFloat = 1 {
        didSet {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            buddy.setAffineTransform(CGAffineTransform(scaleX: zoom, y: zoom))
            CATransaction.commit()
        }
    }

    init(playground: Bool) {
        self.playground = playground
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(buddy)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ s: CursorStyle, mood m: BuddyCursorLayer.Mood) {
        if s != current {
            current = s
            buddy.apply(s)
            buddy.setScale((window?.backingScaleFactor ?? 2) * zoom)
            var t = s
            t.size *= Double(zoom)
            trail.style = t
        }
        if m != mood { mood = m; buddy.setMood(m) }
    }

    override func layout() {
        super.layout()
        if !hovering, timer == nil { place(CGPoint(x: bounds.midX, y: bounds.midY)) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let w = window else { stop(); return }
        buddy.setScale(w.backingScaleFactor * zoom)
        layer?.contentsScale = w.backingScaleFactor
        if playground, timer == nil {
            let tm = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(tm, forMode: .common)
            timer = tm
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard playground else { return }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; trail.reset() }
    override func mouseExited(with event: NSEvent) { hovering = false; trail.reset() }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        place(CGPoint(x: p.x + 14, y: p.y - 10))
        emit()
    }

    private func tick() {
        if mood == .listening { buddy.setLevel(Float(0.35 + 0.3 * sin(t * 9) + 0.2 * sin(t * 4.3))) }
        t += 1.0 / 60
        guard !hovering else { return }
        // A lazy figure-eight.
        let p = CGPoint(x: bounds.midX + sin(t * 1.1) * bounds.width * 0.34,
                        y: bounds.midY + sin(t * 2.2) * bounds.height * 0.24)
        place(p)
        emit()
    }

    private func place(_ p: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        buddy.position = p
        CATransaction.commit()
    }

    private func emit() {
        guard let l = layer, mood == .idle else { return }
        trail.emit(at: buddy.position, in: l, scale: window?.backingScaleFactor ?? 2)
    }
}
