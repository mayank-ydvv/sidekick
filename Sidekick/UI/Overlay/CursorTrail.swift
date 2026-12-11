import AppKit
import QuartzCore

/// Little particles left behind the buddy as it moves (glow, sparkles, bubbles, hearts, pixels).
/// Cheap: at most one particle per ~10 pt of movement, each a tiny layer that fades and removes itself.
@MainActor
final class CursorTrail {
    var style = CursorStyle.default { didSet { last = nil } }
    private var last: CGPoint?
    private var live = 0
    private var count = 0
    private static let maxLive = 50

    /// Call as the buddy moves; `p` is in `layer`'s coordinates.
    func emit(at p: CGPoint, in layer: CALayer, scale: CGFloat) {
        guard style.trail != .none, !Motion.reduceMotion else { return }
        let spacing: CGFloat = style.trail == .glow ? 6 : 11
        if let l = last, hypot(p.x - l.x, p.y - l.y) < spacing { return }
        last = p
        guard live < Self.maxLive else { return }
        count += 1
        let particle = make(at: p, scale: scale)
        layer.insertSublayer(particle.layer, at: 0)
        live += 1
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            particle.layer.removeFromSuperlayer()
            self?.live -= 1
        }
        particle.layer.add(particle.animation, forKey: "trail")
        CATransaction.commit()
    }

    /// Forget the last position (after a jump, so no particle is placed across the gap).
    func reset() { last = nil }

    private func color(_ i: Int) -> NSColor {
        switch style.theme {
        case .rainbow: return CursorStyle.rainbow[i % CursorStyle.rainbow.count]
        default:
            let options = [style.primary, style.secondary, style.primary]
            return options[i % options.count]
        }
    }

    private func make(at p: CGPoint, scale: CGFloat) -> (layer: CALayer, animation: CAAnimation) {
        let s = CGFloat(style.size)
        let c = color(count)
        let l = CAShapeLayer()
        l.contentsScale = scale
        l.position = p
        var duration = 0.6
        var drift = CGPoint.zero
        var endScale: CGFloat = 0.2
        var spin: CGFloat = 0

        switch style.trail {
        case .glow:
            let r = 4.5 * s
            l.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
            l.fillColor = c.withAlphaComponent(0.55).cgColor
            l.shadowColor = c.cgColor
            l.shadowOpacity = 0.9
            l.shadowRadius = 5
            l.shadowOffset = .zero
            duration = 0.4
        case .sparkles:
            var t = CGAffineTransform(scaleX: 0.45 * s, y: 0.45 * s)
            l.path = BuddyShapes.sparkle().copy(using: &t)
            l.fillColor = (count % 3 == 2 ? NSColor.white : c).cgColor
            drift = CGPoint(x: .random(in: -10...10), y: .random(in: -14...6))
            spin = .random(in: -2...2)
            duration = 0.7
        case .bubbles:
            let r = CGFloat.random(in: 2.5...5) * s
            l.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
            l.fillColor = c.withAlphaComponent(0.12).cgColor
            l.strokeColor = c.withAlphaComponent(0.85).cgColor
            l.lineWidth = 1
            drift = CGPoint(x: .random(in: -6...6), y: .random(in: 14...26))
            endScale = 1.3
            duration = 0.9
        case .hearts:
            var t = CGAffineTransform(scaleX: 0.42 * s, y: 0.42 * s)
            l.path = BuddyShapes.heart().copy(using: &t)
            l.fillColor = c.cgColor
            drift = CGPoint(x: .random(in: -8...8), y: .random(in: 8...18))
            spin = .random(in: -0.6...0.6)
            duration = 0.8
        case .pixels:
            let px = 3 * s
            // Snap to a grid for the retro look.
            l.position = CGPoint(x: (p.x / px).rounded() * px, y: (p.y / px).rounded() * px)
            l.path = CGPath(rect: CGRect(x: -px / 2, y: -px / 2, width: px, height: px), transform: nil)
            l.fillColor = c.cgColor
            endScale = 1
            duration = 0.5
        case .none:
            break
        }

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = endScale
        var anims: [CAAnimation] = [fade, shrink]
        if drift != .zero {
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = l.position
            move.toValue = CGPoint(x: l.position.x + drift.x, y: l.position.y + drift.y)
            anims.append(move)
        }
        if spin != 0 {
            let r = CABasicAnimation(keyPath: "transform.rotation.z")
            r.fromValue = 0
            r.toValue = spin
            anims.append(r)
        }
        let g = CAAnimationGroup()
        g.animations = anims
        g.duration = duration
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        l.opacity = 0   // ends invisible even if the animation is cut short
        return (l, g)
    }
}
