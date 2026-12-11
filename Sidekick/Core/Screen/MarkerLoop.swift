import CoreGraphics
import Foundation

/// Spots a closed loop in the path the pointer made while the talk key is held (circling something).
enum MarkerLoop {
    /// If the newest point closes a loop around an area, the index range of that loop.
    static func detect(_ pts: [CGPoint], closeDistance: CGFloat = 22, minLength: CGFloat = 150, minSize: CGFloat = 32,
                       lookBack: Int = 360) -> ClosedRange<Int>? {
        guard pts.count > 8, let last = pts.last else { return nil }
        var length: CGFloat = 0
        let stop = max(0, pts.count - 1 - lookBack)
        var i = pts.count - 2
        while i >= stop {
            length += hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            if length >= minLength, hypot(pts[i].x - last.x, pts[i].y - last.y) <= closeDistance {
                let loop = Array(pts[i...])
                let xs = loop.map(\.x), ys = loop.map(\.y)
                let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
                // A real loop encloses area; a back-and-forth scribble doesn't.
                if w >= minSize, h >= minSize, abs(area(loop)) >= w * h * 0.3 { return i...(pts.count - 1) }
            }
            i -= 1
        }
        return nil
    }

    /// Shoelace area of a closed polygon.
    static func area(_ p: [CGPoint]) -> CGFloat {
        guard p.count > 2 else { return 0 }
        var s: CGFloat = 0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return s / 2
    }

    /// The box around strokes, as 0–1000 screenshot coordinates (for telling the AI where the user circled).
    static func describe(_ strokes: [[CGPoint]], mapper: CoordinateMapper) -> String? {
        let pts = strokes.flatMap { $0 }
        guard !pts.isEmpty else { return nil }
        let ns = pts.map { mapper.normalized(screen: $0) }
        let ys = ns.map(\.y), xs = ns.map(\.x)
        func r(_ v: Double) -> Int { Int(max(0, min(1000, v)).rounded()) }
        return "y \(r(ys.min()!))–\(r(ys.max()!)), x \(r(xs.min()!))–\(r(xs.max()!))"
    }
}
