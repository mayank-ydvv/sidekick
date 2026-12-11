import XCTest
@testable import Sidekick

final class FindTextTests: XCTestCase {
    func testQueries() {
        XCTAssertEqual(FindText.query("Where is checkout written?"), "checkout")
        XCTAssertEqual(FindText.query("where's the word invoice"), "invoice")
        XCTAssertEqual(FindText.query("where is the save button"), "save")
        XCTAssertEqual(FindText.query("where does it say free shipping"), "free shipping")
        XCTAssertEqual(FindText.query("find the word total on the screen"), "total")
        XCTAssertEqual(FindText.query("show me where settings is"), "settings")
        XCTAssertEqual(FindText.query("circle \"Sign in\""), "sign in")
        XCTAssertEqual(FindText.query("hey sidekick, where is pricing on this page"), "pricing")
    }

    func testNotFindQuestions() {
        XCTAssertNil(FindText.query("what does this mean"))
        XCTAssertNil(FindText.query("where is it"))
        XCTAssertNil(FindText.query("find flights to goa"))          // a task, not text on screen
        XCTAssertNil(FindText.query("show me my calendar"))
        XCTAssertNil(FindText.query("open apple music"))
        XCTAssertNil(FindText.query("where is he"))
        XCTAssertNil(FindText.query("where are we"))
        XCTAssertNil(FindText.query("where is it written"))
    }

    private func line(_ t: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 0.2) -> ScreenTextLine {
        ScreenTextLine(text: t, box: CGRect(x: x, y: y, width: w, height: 0.02), candidate: nil)
    }

    func testFindsExactAndPartOfLine() {
        let lines = [line("Proceed to Checkout and pay", 0.1, 0.5, 0.4), line("Checkout", 0.7, 0.1), line("Cart", 0.1, 0.1)]
        let hits = FindText.find("checkout", in: lines)
        XCTAssertEqual(hits.first, lines[1].box, "the line that is exactly the word comes first")
        XCTAssertEqual(hits.count, 1, "an exact line beats lines that only contain it")

        let part = FindText.find("checkout", in: [lines[0]])
        XCTAssertEqual(part.count, 1)
        XCTAssertLessThan(part[0].width, lines[0].box.width, "boxes just the word, not the whole line")
        XCTAssertGreaterThan(part[0].minX, lines[0].box.minX)
    }

    func testTypoTolerantForLongerWords() {
        let lines = [line("Subscriptlon", 0.3, 0.3)]   // OCR misread
        XCTAssertEqual(FindText.find("subscription", in: lines).count, 1)
        XCTAssertTrue(FindText.find("cat", in: [line("car", 0, 0)]).isEmpty, "short words must match exactly")
    }

    func testNothingFound() {
        XCTAssertTrue(FindText.find("refund", in: [line("Checkout", 0, 0)]).isEmpty)
    }
}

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

final class CursorStyleTests: XCTestCase {
    func testPresetsAreUniqueAndDrawable() {
        let ids = CursorStyle.presets.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(CursorStyle.presets.first, CursorStyle.default, "the first design is the classic default")
        for p in CursorStyle.presets { XCTAssertTrue(CursorStyle.categories.contains(p.category), p.id) }
        for shape in CursorStyle.Shape.allCases {
            let b = shape.path.boundingBoxOfPath
            XCTAssertFalse(b.isEmpty, shape.rawValue)
            XCTAssertLessThan(max(b.width, b.height), 26, "\(shape) fits the buddy")
        }
    }

    func testHexRoundTrip() {
        for h in CursorStyle.swatches { XCTAssertEqual(CursorStyle.hex(CursorStyle.color(h)), h) }
        XCTAssertEqual(CursorStyle.hex(CursorStyle.color("nonsense")), "#F23B3B", "bad colours fall back to red")
    }

    func testOldSettingsKeepDefaultsAndNewFieldsDecode() throws {
        let old = try JSONDecoder().decode(CursorStyle.self, from: Data(##"{"shape":"heart","color":"#FF7EB6"}"##.utf8))
        XCTAssertEqual(old.shape, .heart)
        XCTAssertEqual(old.trail, .none)
        XCTAssertEqual(old.size, 1)
        let settings = try JSONDecoder().decode(SettingsData.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.cursor, .default)
    }

    func testLandingPutsTheTipOnTarget() {
        // Arrows land their top-left tip on the target, whatever the direction.
        let o = CursorStyle.Shape.arrow.landingOffset(heading: 1.2, scale: 1)
        let b = CursorStyle.Shape.arrow.path.boundingBoxOfPath
        XCTAssertEqual(o.x, b.minX, accuracy: 0.01)
        XCTAssertEqual(o.y, b.maxY, accuracy: 0.01)
    }

    func testInkStaysVisible() {
        var dark = CursorStyle.default
        dark.color = "#141414"
        XCTAssertNotEqual(CursorStyle.hex(dark.inkColor), "#141414", "black cursors still get visible circles")
        XCTAssertEqual(CursorStyle.hex(CursorStyle.default.inkColor), "#F23B3B")
    }
}

final class FindTextOCRTests: XCTestCase {
    /// Real OCR on a drawn "screen": the word's box comes back where it was drawn.
    func testFindsWordOnARealImage() throws {
        let w = 1200, h = 700
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
        let font = NSFont.systemFont(ofSize: 34, weight: .medium)
        ("Your cart" as NSString).draw(at: NSPoint(x: 80, y: 560), withAttributes: [.font: font])
        ("Proceed to checkout and pay" as NSString).draw(at: NSPoint(x: 80, y: 300), withAttributes: [.font: font])
        ("Help" as NSString).draw(at: NSPoint(x: 1000, y: 80), withAttributes: [.font: font])
        NSGraphicsContext.restoreGraphicsState()
        let image = try XCTUnwrap(rep.cgImage)

        let lines = ScreenText.read(image)
        XCTAssertGreaterThanOrEqual(lines.count, 3)
        let box = try XCTUnwrap(FindText.find("checkout", in: lines).first)
        // "checkout" sits in the middle line (y ≈ 300 of 700 from the bottom → ≈ 0.55 from the top), after "Proceed to".
        XCTAssertEqual(box.midY, 1 - (300 + 20) / 700, accuracy: 0.05)
        XCTAssertGreaterThan(box.minX, 0.2, "boxes the word, not the start of the line")
        XCTAssertLessThan(box.width, 0.2)
        let help = try XCTUnwrap(FindText.find("help", in: lines).first)
        XCTAssertGreaterThan(help.minX, 0.8)
        XCTAssertGreaterThan(help.minY, 0.8)
    }
}
