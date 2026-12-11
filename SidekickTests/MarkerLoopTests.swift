import XCTest
@testable import Sidekick

final class MarkerLoopTests: XCTestCase {
    private func circle(cx: CGFloat, cy: CGFloat, r: CGFloat, turns: CGFloat = 1.05, steps: Int = 60) -> [CGPoint] {
        (0...steps).map { i in
            let a = CGFloat(i) / CGFloat(steps) * turns * 2 * .pi
            return CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
        }
    }

    func testCircleIsALoop() {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 40)] + circle(cx: 200, cy: 200, r: 40)
        XCTAssertNotNil(MarkerLoop.detect(pts))
    }

    func testStraightLineAndScribbleAreNot() {
        let line = (0...80).map { CGPoint(x: CGFloat($0) * 5, y: 100) }
        XCTAssertNil(MarkerLoop.detect(line))
        // Out and back along the same line: returns to the start but encloses nothing.
        let back = line + line.reversed()
        XCTAssertNil(MarkerLoop.detect(back))
    }

    func testTinyCircleIgnored() {
        XCTAssertNil(MarkerLoop.detect(circle(cx: 50, cy: 50, r: 4, turns: 3)))
        // A small wiggle while talking isn't a circle.
        XCTAssertNil(MarkerLoop.detect(circle(cx: 50, cy: 50, r: 12, turns: 2)))
    }

    func testDescribeArea() {
        let mapper = CoordinateMapper(displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000), imageSize: CGSize(width: 1000, height: 1000))
        let d = MarkerLoop.describe([[CGPoint(x: 100, y: 900), CGPoint(x: 300, y: 700)]], mapper: mapper)
        XCTAssertEqual(d, "y 100–300, x 100–300")
    }
}
