import AppKit

/// How the buddy cursor looks: a shape, its colours, a fill theme, a trail and a size.
/// Presets live in `CursorStyle.presets`; designs you make yourself are saved in settings.
struct CursorStyle: Codable, Equatable, Identifiable, Sendable {
    enum Shape: String, Codable, CaseIterable, Sendable {
        case triangle, dart, plane, arrow, pixel, dot, ring, star, sparkle, heart, ghost, cloud, emoji

        var name: String {
            switch self {
            case .triangle: "triangle"
            case .dart: "dart"
            case .plane: "paper plane"
            case .arrow: "classic arrow"
            case .pixel: "pixel arrow"
            case .dot: "dot"
            case .ring: "ring"
            case .star: "star"
            case .sparkle: "sparkle"
            case .heart: "heart"
            case .ghost: "ghost"
            case .cloud: "cloud buddy"
            case .emoji: "emoji"
            }
        }

        /// Turns to face where it flies (pointy shapes). The rest stay upright.
        var rotates: Bool { [.triangle, .dart, .plane].contains(self) }
    }

    enum Theme: String, Codable, CaseIterable, Sendable {
        case solid, gradient, rainbow, neon
        var name: String { rawValue }
    }

    enum Trail: String, Codable, CaseIterable, Sendable {
        case none, glow, sparkles, bubbles, hearts, pixels
        var name: String { self == .none ? "no trail" : rawValue }
    }

    var id: String = "sidekick-red"
    var name: String = "sidekick red"
    var category: String = "classic"
    var shape: Shape = .triangle
    /// Hex colours ("#F23B3B"). The second one is used by gradients and some trails.
    var color: String = "#F23B3B"
    var color2: String = "#FF9F45"
    var theme: Theme = .solid
    var trail: Trail = .none
    /// 0.8 small · 1 normal · 1.3 big · 1.6 huge.
    var size: Double = 1
    /// 0…1.
    var glow: Double = 0.55
    /// A thin white edge, so it shows on dark and light screens.
    var outline: Bool = false
    var emoji: String = "✨"

    init() {}

    init(_ id: String, _ name: String, _ category: String, _ shape: Shape, _ color: String, _ color2: String = "#FFFFFF",
         theme: Theme = .solid, trail: Trail = .none, size: Double = 1, glow: Double = 0.55, outline: Bool = false,
         emoji: String = "✨") {
        self.id = id; self.name = name; self.category = category; self.shape = shape
        self.color = color; self.color2 = color2; self.theme = theme; self.trail = trail
        self.size = size; self.glow = glow; self.outline = outline; self.emoji = emoji
    }

    /// Tolerant decoding (new fields keep their defaults).
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decodeIfPresent(String.self, forKey: .id) { id = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .name) { name = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .category) { category = v }
        if let v = try? c.decodeIfPresent(Shape.self, forKey: .shape) { shape = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .color) { color = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .color2) { color2 = v }
        if let v = try? c.decodeIfPresent(Theme.self, forKey: .theme) { theme = v }
        if let v = try? c.decodeIfPresent(Trail.self, forKey: .trail) { trail = v }
        if let v = try? c.decodeIfPresent(Double.self, forKey: .size) { size = v }
        if let v = try? c.decodeIfPresent(Double.self, forKey: .glow) { glow = v }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .outline) { outline = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .emoji) { emoji = v }
    }

    static let `default` = CursorStyle()

    /// Ready-made designs, grouped by category.
    static let presets: [CursorStyle] = [
        CursorStyle(),
        CursorStyle("midnight", "midnight", "classic", .triangle, "#2B2D3A", glow: 0.25, outline: true),
        CursorStyle("classic-arrow", "classic arrow", "classic", .arrow, "#141414", glow: 0.15, outline: true),
        CursorStyle("ocean", "ocean", "classic", .dart, "#2F7BF5", "#33DDF2", theme: .gradient, glow: 0.5),

        CursorStyle("neon-lime", "neon lime", "neon", .triangle, "#B6FF3B", theme: .neon, trail: .glow, glow: 1),
        CursorStyle("neon-pink", "neon pink", "neon", .ring, "#FF3BD4", theme: .neon, trail: .glow, glow: 1),
        CursorStyle("laser-dot", "laser dot", "neon", .dot, "#FF2D2D", trail: .glow, size: 0.8, glow: 1),
        CursorStyle("cyber", "cyber", "neon", .pixel, "#3BFF8C", trail: .pixels, glow: 0.7),

        CursorStyle("bubblegum", "bubblegum", "cute", .heart, "#FF7EB6", "#C49BFF", theme: .gradient, trail: .hearts, glow: 0.6),
        CursorStyle("cloud-buddy", "cloud buddy", "cute", .cloud, "#C9A0FF", "#F7B9E4", theme: .gradient, trail: .sparkles, size: 1.15, glow: 0.5),
        CursorStyle("mint-ghost", "mint ghost", "cute", .ghost, "#8EF0C8", "#C8FFF0", theme: .gradient, trail: .bubbles, size: 1.1, glow: 0.45),
        CursorStyle("sunny-star", "sunny star", "cute", .star, "#FFD84D", "#FF9F45", theme: .gradient, trail: .sparkles, glow: 0.6),

        CursorStyle("rainbow", "rainbow", "playful", .triangle, "#FF3B3B", theme: .rainbow, trail: .glow, glow: 0.7),
        CursorStyle("sunset-plane", "sunset plane", "playful", .plane, "#FF8A3D", "#FF3D7F", theme: .gradient, trail: .glow, size: 1.15, glow: 0.5),
        CursorStyle("starlight", "starlight", "playful", .sparkle, "#FFE9A8", "#FFFFFF", trail: .sparkles, glow: 0.9),
        CursorStyle("ice-ring", "ice ring", "playful", .ring, "#9BE7FF", "#FFFFFF", trail: .bubbles, glow: 0.6),
        CursorStyle("sparkles-emoji", "sparkles", "playful", .emoji, "#FFD84D", "#FFFFFF", trail: .sparkles, glow: 0.3, emoji: "✨"),
        CursorStyle("kitty", "kitty", "playful", .emoji, "#FF7EB6", "#FFD1E6", trail: .hearts, glow: 0.2, emoji: "🐱"),
    ]

    static let categories = ["classic", "neon", "cute", "playful"]

    /// Colour swatches for making your own: classic, pastel and neon.
    static let swatches = ["#F23B3B", "#FF8A3D", "#FFD84D", "#3BFF8C", "#2F7BF5", "#9B5CFF", "#FF3BD4", "#141414",
                           "#FF7EB6", "#FFB38A", "#FFF1A8", "#8EF0C8", "#9BE7FF", "#C9A0FF", "#FFFFFF", "#B6FF3B"]

    // MARK: Colours

    var primary: NSColor { Self.color(color) }
    var secondary: NSColor { Self.color(color2) }

    static func color(_ hex: String) -> NSColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return NSColor(red: 0.95, green: 0.23, blue: 0.23, alpha: 1) }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func hex(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        let r = Int((s.redComponent * 255).rounded()), g = Int((s.greenComponent * 255).rounded()), b = Int((s.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    static let rainbow: [NSColor] = [0.0, 0.08, 0.15, 0.33, 0.55, 0.72, 0.85].map {
        NSColor(hue: $0, saturation: 0.85, brightness: 1, alpha: 1)
    }

    /// The colour annotations and marker ink use.
    var inkColor: NSColor {
        if theme == .rainbow { return NSColor(red: 1, green: 0.33, blue: 0.52, alpha: 1) }
        // Very dark or very light cursors would make invisible circles: fall back to the classic pink ink.
        let b = (primary.usingColorSpace(.sRGB) ?? primary).brightnessComponent
        let s = (primary.usingColorSpace(.sRGB) ?? primary).saturationComponent
        return b < 0.3 || s < 0.15 ? NSColor(red: 1, green: 0.33, blue: 0.52, alpha: 1) : primary
    }
}

// MARK: - Shapes

extension CursorStyle.Shape {
    /// The shape at normal size, centred on (0, 0), y up. Rotating shapes point right.
    var path: CGPath {
        switch self {
        case .triangle: return BuddyShapes.triangle()
        case .dart: return BuddyShapes.polygon([(8.5, 0), (-6.5, 7), (-2.5, 0), (-6.5, -7)], radius: 1.6)
        case .plane: return BuddyShapes.plane()
        case .arrow: return BuddyShapes.arrow()
        case .pixel: return BuddyShapes.pixelArrow()
        case .dot: return CGPath(ellipseIn: CGRect(x: -6, y: -6, width: 12, height: 12), transform: nil)
        case .ring: return BuddyShapes.ring()
        case .star: return BuddyShapes.star()
        case .sparkle: return BuddyShapes.sparkle()
        case .heart: return BuddyShapes.heart()
        case .ghost: return BuddyShapes.ghost()
        case .cloud: return BuddyShapes.cloud()
        case .emoji: return CGPath(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18), transform: nil)
        }
    }

    /// Where the "tip" is, for landing on a target. Arrows have a fixed tip at the top left; others use their edge
    /// in the direction of travel.
    func landingOffset(heading: CGFloat, scale: CGFloat) -> CGPoint {
        switch self {
        case .arrow, .pixel:
            let b = path.boundingBoxOfPath
            return CGPoint(x: b.minX * scale, y: b.maxY * scale)
        default:
            let r = path.boundingBoxOfPath.maxX * scale
            return CGPoint(x: cos(heading) * r, y: sin(heading) * r)
        }
    }
}

/// Path builders for the cursor shapes (all centred on the origin, y up).
enum BuddyShapes {
    static func triangle() -> CGPath {
        let w: CGFloat = 12.5, h: CGFloat = 13
        return polygon([(-w / 3, h / 2), (w * 2 / 3, 0), (-w / 3, -h / 2)], radius: 2.8)
    }

    /// A closed polygon with evenly rounded corners.
    static func polygon(_ pts: [(CGFloat, CGFloat)], radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let points = pts.map { CGPoint(x: $0.0, y: $0.1) }
        guard points.count > 2 else { return p }
        let first = points[0], last = points[points.count - 1]
        p.move(to: CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2))
        for i in 0..<points.count {
            p.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % points.count], radius: radius)
        }
        p.closeSubpath()
        return p
    }

    static func plane() -> CGPath {
        let p = CGMutablePath()
        p.addPath(polygon([(9, 0), (-7.5, 7.5), (-4, 0), (-7.5, -7.5)], radius: 1.2))
        // The fold, as a thin cut-out (even-odd fill).
        p.addPath(polygon([(6.5, 0), (-4, 1.1), (-4, -1.1)], radius: 0.3))
        return p
    }

    static func arrow() -> CGPath {
        // The classic pointer, tip at the top left.
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, -17), (4.2, -13.2), (7, -19.6), (9.8, -18.4), (7.1, -12.3), (12.4, -12.3)]
        let shifted = pts.map { ($0.0 - 6.2, $0.1 + 9.8) }
        return polygon(shifted, radius: 0.9)
    }

    static func pixelArrow() -> CGPath {
        // A retro 1-bit pointer, 1.5 pt pixels, tip at the top left.
        let rows = ["X", "XX", "XXX", "XXXX", "XXXXX", "XXXXXX", "XXXXXXX", "XXXXXXXX", "XXXXX", "XX XX", "X   XX", "    XX", "     XX"]
        let px: CGFloat = 1.5
        let p = CGMutablePath()
        let w = CGFloat(8) * px, h = CGFloat(rows.count) * px
        for (r, row) in rows.enumerated() {
            for (c, ch) in row.enumerated() where ch == "X" {
                p.addRect(CGRect(x: CGFloat(c) * px - w / 2, y: h / 2 - CGFloat(r + 1) * px, width: px, height: px))
            }
        }
        return p
    }

    static func ring() -> CGPath {
        let p = CGMutablePath()
        p.addEllipse(in: CGRect(x: -7.5, y: -7.5, width: 15, height: 15))
        p.addEllipse(in: CGRect(x: -4, y: -4, width: 8, height: 8))
        return p
    }

    static func star() -> CGPath {
        var pts: [(CGFloat, CGFloat)] = []
        for i in 0..<10 {
            let r: CGFloat = i % 2 == 0 ? 9 : 4
            let a = CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            pts.append((r * cos(a), r * sin(a) - 0.5))
        }
        return polygon(pts, radius: 1.2)
    }

    static func sparkle() -> CGPath {
        // A four-point twinkle with curved sides.
        let p = CGMutablePath()
        let r: CGFloat = 9.5, k: CGFloat = 1.6
        p.move(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: k, y: k))
        p.addQuadCurve(to: CGPoint(x: 0, y: -r), control: CGPoint(x: k, y: -k))
        p.addQuadCurve(to: CGPoint(x: -r, y: 0), control: CGPoint(x: -k, y: -k))
        p.addQuadCurve(to: CGPoint(x: 0, y: r), control: CGPoint(x: -k, y: k))
        p.closeSubpath()
        return p
    }

    static func heart() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: -7.5))
        p.addCurve(to: CGPoint(x: -8, y: 2), control1: CGPoint(x: -3, y: -4.5), control2: CGPoint(x: -8, y: -2.5))
        p.addCurve(to: CGPoint(x: 0, y: 4.5), control1: CGPoint(x: -8, y: 7.5), control2: CGPoint(x: -1.5, y: 8.5))
        p.addCurve(to: CGPoint(x: 8, y: 2), control1: CGPoint(x: 1.5, y: 8.5), control2: CGPoint(x: 8, y: 7.5))
        p.addCurve(to: CGPoint(x: 0, y: -7.5), control1: CGPoint(x: 8, y: -2.5), control2: CGPoint(x: 3, y: -4.5))
        p.closeSubpath()
        return p
    }

    static func ghost() -> CGPath {
        let p = CGMutablePath()
        let w: CGFloat = 7
        p.move(to: CGPoint(x: -w, y: -7))
        p.addLine(to: CGPoint(x: -w, y: 1))
        p.addArc(center: CGPoint(x: 0, y: 1), radius: w, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: w, y: -7))
        // Wavy hem.
        let waves = 3
        let step = 2 * w / CGFloat(waves)
        for i in 0..<waves {
            let x0 = w - CGFloat(i) * step
            p.addQuadCurve(to: CGPoint(x: x0 - step, y: -7), control: CGPoint(x: x0 - step / 2, y: -3.6))
        }
        p.closeSubpath()
        // Eyes (cut out).
        p.addEllipse(in: CGRect(x: -3.6, y: 0.5, width: 2.3, height: 3.2))
        p.addEllipse(in: CGRect(x: 1.3, y: 0.5, width: 2.3, height: 3.2))
        return p
    }

    static func cloud() -> CGPath {
        // Like the app icon: a puffy cloud with happy ^ ^ eyes.
        var body = CGPath(roundedRect: CGRect(x: -9, y: -6, width: 18, height: 8.5), cornerWidth: 4.2, cornerHeight: 4.2, transform: nil)
        for c in [CGRect(x: -7, y: -3, width: 8.5, height: 8.5), CGRect(x: -2.2, y: -2.2, width: 10, height: 10)] {
            body = body.union(CGPath(ellipseIn: c, transform: nil))
        }
        let eyes = CGMutablePath()
        for x: CGFloat in [-3.4, 2.2] {
            eyes.move(to: CGPoint(x: x - 1.2, y: -1.3))
            eyes.addLine(to: CGPoint(x: x, y: 0.3))
            eyes.addLine(to: CGPoint(x: x + 1.2, y: -1.3))
        }
        let cut = eyes.copy(strokingWithWidth: 1.1, lineCap: .round, lineJoin: .round, miterLimit: 4)
        return body.subtracting(cut)
    }
}
