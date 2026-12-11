import XCTest
@testable import Sidekick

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
