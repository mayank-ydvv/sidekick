import XCTest
@testable import Sidekick

final class GuideTests: XCTestCase {
    func testEveryDemoPlaysThroughWithStepsInOrder() {
        var d = SettingsData()
        d.pushToTalk = [.control, .option]
        let keys = GuideKeys(d)
        let demos = GuideDemo.all()
        XCTAssertEqual(Set(demos.map(\.id)).count, demos.count, "unique ids")
        for demo in demos {
            let steps = demo.steps(keys)
            XCTAssertGreaterThanOrEqual(steps.count, 3, demo.id)
            XCTAssertEqual(steps.map(\.at), steps.map(\.at).sorted(), "\(demo.id): steps in order")
            XCTAssertLessThan(steps.last!.at, demo.duration, demo.id)
            var t = 0.0
            while t < demo.duration {
                let f = demo.frame(t, keys)
                XCTAssertTrue((0...1).contains(f.mouse.x) && (0...1).contains(f.mouse.y), "\(demo.id) at \(t): pointer on screen")
                XCTAssertTrue((0...1).contains(f.selected), demo.id)
                t += 0.1
            }
        }
        XCTAssertTrue(GuideDemo.ask.steps(keys)[0].text.contains("⌃⌥"), "steps show the user's keys")
    }

    func testKeyCaps() {
        XCTAssertEqual(GuideKeys.caps("⌃⌥"), ["⌃", "⌥"])
        XCTAssertEqual(GuideKeys.caps("fn ⌃"), ["fn", "⌃"])
        XCTAssertEqual(GuideKeys.caps("⌃⇧⌘G"), ["⌃", "⇧", "⌘", "G"])
        XCTAssertEqual(GuideKeys.caps("⌥space"), ["⌥", "space"])
    }
}
