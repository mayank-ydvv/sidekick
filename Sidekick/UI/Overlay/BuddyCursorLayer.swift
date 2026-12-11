import AppKit
import QuartzCore

/// The buddy cursor, sitting beside the real pointer. Its look comes from a `CursorStyle` (shape, colours, theme, size).
/// It morphs into waveform bars while listening, fades with a spinner while thinking, pulses while speaking,
/// and (pointy shapes) rotates to face where it flies. All motion is Core Animation (render server).
///
/// Layers: `mood` (opacity, listening shrink, speaking pulse, bounce, glow) → `heading` (rotation) → `content`
/// (size, the drawn shape).
final class BuddyCursorLayer: CALayer {
    enum Mood: Equatable { case idle, listening, thinking, speaking, pointing, hidden }

    static let size = CGSize(width: 64, height: 64)

    private let moodLayer = CALayer()
    private let headingLayer = CALayer()
    private let content = CALayer()
    private let bars = CALayer()
    private var barLayers: [CALayer] = []
    private let spinner = CAShapeLayer()
    private(set) var mood: Mood = .idle
    private(set) var cursorStyle = CursorStyle.default
    private var levelPhase: CGFloat = 0
    private var displayScale: CGFloat = 2

    override init() {
        super.init()
        bounds = CGRect(origin: .zero, size: Self.size)
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        setup()
        apply(cursorStyle)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func setScale(_ s: CGFloat) {
        displayScale = s
        for l in [self, moodLayer, headingLayer, content, bars, spinner] { l.contentsScale = s }
        barLayers.forEach { $0.contentsScale = s }
        setContentsScale(s, in: content)
    }

    private func setContentsScale(_ s: CGFloat, in layer: CALayer) {
        for l in layer.sublayers ?? [] { l.contentsScale = s; setContentsScale(s, in: l) }
    }

    /// The triangle (kept for anything that wants the classic shape).
    static func trianglePath() -> CGPath { BuddyShapes.triangle() }

    /// Where to put the buddy's centre so its tip touches `target` when arriving with `heading`.
    func landing(for target: CGPoint, heading: CGFloat) -> CGPoint {
        let o = cursorStyle.shape.landingOffset(heading: heading, scale: CGFloat(cursorStyle.size))
        return CGPoint(x: target.x - o.x, y: target.y - o.y)
    }

    private func setup() {
        let center = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        for l in [moodLayer, headingLayer, content] {
            l.bounds = .zero
            l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        }
        moodLayer.position = center
        headingLayer.position = .zero
        content.position = .zero
        moodLayer.shadowOffset = .zero
        addSublayer(moodLayer)
        moodLayer.addSublayer(headingLayer)
        headingLayer.addSublayer(content)

        // Listening: 6 thin bars.
        bars.frame = CGRect(x: center.x - 11, y: center.y - 8, width: 22, height: 16)
        for i in 0..<6 {
            let b = CALayer()
            b.cornerRadius = 1
            b.frame = CGRect(x: CGFloat(i) * 4, y: 6, width: 2, height: 4)
            bars.addSublayer(b)
            barLayers.append(b)
        }
        bars.opacity = 0
        addSublayer(bars)

        // Thinking: a thin arc spinner.
        spinner.path = CGPath(ellipseIn: CGRect(x: -8, y: -8, width: 16, height: 16), transform: nil)
        spinner.position = center
        spinner.fillColor = nil
        spinner.lineWidth = 2
        spinner.lineCap = .round
        spinner.strokeStart = 0
        spinner.strokeEnd = 0.7
        spinner.opacity = 0
        addSublayer(spinner)
    }

    // MARK: Style

    /// Redraws the buddy in a new look.
    func apply(_ s: CursorStyle) {
        cursorStyle = s
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.sublayers?.forEach { $0.removeFromSuperlayer() }
        content.transform = CATransform3DMakeScale(CGFloat(s.size), CGFloat(s.size), 1)
        for l in Self.makeContent(s, scale: displayScale) { content.addSublayer(l) }

        let tint = s.theme == .rainbow ? CursorStyle.rainbow[0] : s.primary
        moodLayer.shadowColor = (s.shape == .emoji ? NSColor.black : tint).cgColor
        moodLayer.shadowOpacity = Float(s.theme == .neon ? 1 : 0.25 + 0.6 * s.glow)
        moodLayer.shadowRadius = CGFloat(s.shape == .emoji ? 3 : 3 + 9 * s.glow)
        barLayers.forEach { $0.backgroundColor = tint.cgColor }
        spinner.strokeColor = tint.cgColor
        if !s.shape.rotates { headingLayer.setAffineTransform(.identity) }
        CATransaction.commit()

        moodLayer.removeAnimation(forKey: "rainbowGlow")
        if s.theme == .rainbow, !Motion.reduceMotion {
            let a = CAKeyframeAnimation(keyPath: "shadowColor")
            a.values = (CursorStyle.rainbow + [CursorStyle.rainbow[0]]).map(\.cgColor)
            a.duration = 3
            a.repeatCount = .infinity
            moodLayer.add(a, forKey: "rainbowGlow")
        }
    }

    /// The drawn shape for a style (sublayers centred on the origin). Also used by the settings previews.
    static func makeContent(_ s: CursorStyle, scale: CGFloat) -> [CALayer] {
        if s.shape == .emoji {
            let t = CATextLayer()
            let font = NSFont.systemFont(ofSize: 17)
            t.string = NSAttributedString(string: String(s.emoji.prefix(2)), attributes: [.font: font])
            t.alignmentMode = .center
            t.contentsScale = scale
            t.bounds = CGRect(x: 0, y: 0, width: 26, height: 22)
            t.position = CGPoint(x: 0, y: -1)
            return [t]
        }
        let path = s.shape.path
        let box = path.boundingBoxOfPath
        var out: [CALayer] = []

        func shapeLayer(_ p: CGPath) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.path = p
            l.fillRule = .evenOdd
            l.contentsScale = scale
            return l
        }

        switch s.theme {
        case .solid:
            let l = shapeLayer(path)
            l.fillColor = s.primary.cgColor
            out.append(l)
        case .neon:
            let l = shapeLayer(path)
            l.fillColor = s.primary.withAlphaComponent(0.18).cgColor
            l.strokeColor = s.primary.cgColor
            l.lineWidth = 1.8
            l.lineJoin = .round
            let core = shapeLayer(path)
            core.fillColor = nil
            core.strokeColor = NSColor.white.withAlphaComponent(0.75).cgColor
            core.lineWidth = 0.6
            core.lineJoin = .round
            out += [l, core]
        case .gradient, .rainbow:
            let g = CAGradientLayer()
            g.frame = box.insetBy(dx: -1, dy: -1)
            g.contentsScale = scale
            g.startPoint = CGPoint(x: 0, y: 1)
            g.endPoint = CGPoint(x: 1, y: 0)
            let colors = s.theme == .rainbow ? CursorStyle.rainbow : [s.primary, s.secondary]
            g.colors = colors.map(\.cgColor)
            var t = CGAffineTransform(translationX: -g.frame.minX, y: -g.frame.minY)
            let mask = shapeLayer(path.copy(using: &t) ?? path)
            mask.fillColor = NSColor.black.cgColor
            mask.frame = g.bounds
            g.mask = mask
            if s.theme == .rainbow, !Motion.reduceMotion {
                let n = colors.count
                let a = CAKeyframeAnimation(keyPath: "colors")
                a.values = (0...n).map { k in (0..<n).map { colors[($0 + k) % n].cgColor } }
                a.duration = 2.4
                a.repeatCount = .infinity
                g.add(a, forKey: "rainbow")
            }
            out.append(g)
        }
        if s.outline {
            let o = shapeLayer(path)
            o.fillColor = nil
            o.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
            o.lineWidth = 1.2
            o.lineJoin = .round
            out.append(o)
        }
        return out
    }

    // MARK: Moods

    func setMood(_ m: Mood) {
        guard m != mood else { return }
        let old = mood
        mood = m
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.CA.fade)
        // Hiding/showing alongside the Mac pointer is instant, like the pointer itself.
        CATransaction.setDisableActions((old == .hidden && m == .idle) || (old == .idle && m == .hidden))
        opacity = m == .hidden ? 0 : 1
        moodLayer.opacity = m == .listening ? 0 : (m == .thinking ? 0.35 : 1)
        moodLayer.transform = m == .listening ? CATransform3DMakeScale(0.4, 0.4, 1) : CATransform3DIdentity
        bars.opacity = m == .listening ? 1 : 0
        spinner.opacity = m == .thinking ? 1 : 0
        CATransaction.commit()

        spinner.removeAnimation(forKey: "spin")
        moodLayer.removeAnimation(forKey: "speak")
        if m == .thinking, !Motion.reduceMotion {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 0.8
            spin.repeatCount = .infinity
            spinner.add(spin, forKey: "spin")
        }
        if m == .speaking, !Motion.reduceMotion {
            // Glow + size pulse while talking.
            let glow = CABasicAnimation(keyPath: "shadowRadius")
            glow.fromValue = moodLayer.shadowRadius
            glow.toValue = moodLayer.shadowRadius + 6
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 1.0
            grow.toValue = 1.18
            let g = CAAnimationGroup()
            g.animations = [glow, grow]
            g.duration = 0.32
            g.autoreverses = true
            g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            moodLayer.add(g, forKey: "speak")
        }
        if m != .pointing { setHeading(0, animated: true) }
    }

    /// Waveform bars follow the mic level (with a little per-bar variation).
    func setLevel(_ level: Float) {
        guard mood == .listening else { return }
        levelPhase += 0.9
        let weights: [CGFloat] = [0.45, 0.8, 1.0, 0.7, 0.9, 0.55]
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        for (i, b) in barLayers.enumerated() {
            let wobble = 0.75 + 0.25 * sin(levelPhase + CGFloat(i) * 1.3)
            let h = max(3, min(16, 3 + CGFloat(level) * 30 * weights[i] * wobble))
            b.frame = CGRect(x: CGFloat(i) * 4, y: 8 - h / 2, width: 2, height: h)
        }
        CATransaction.commit()
    }

    /// Rotates the buddy to face `angle` (radians, 0 = right). Upright shapes ignore it.
    func setHeading(_ angle: CGFloat, animated: Bool) {
        guard cursorStyle.shape.rotates else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.18)
        headingLayer.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
    }

    /// Little "boing" on arrival / success.
    func bounce() {
        guard !Motion.reduceMotion else { return }
        let s = Motion.CA.spring("transform.scale", response: 0.4, damping: 0.5)
        s.fromValue = 1.4
        s.toValue = 1.0
        headingLayer.add(s, forKey: "bounce")
    }
}
