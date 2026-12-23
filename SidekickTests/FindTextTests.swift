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

    func testSpeechSplitsOrMisspellsAPhrase() {
        // Whisper heard "Code-Based" for "codebase".
        let target = line("Web app codebase review", 0.05, 0.9, 0.3)
        let lines = [line("Gesture fps notes", 0.05, 0.8, 0.3), target]
        let q = FindText.query("Sidekick, Tell me where Web App Code-Based Review is written.")
        XCTAssertEqual(q, "web app code-based review")
        let hits = FindText.find(q!, in: lines)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].minY, target.box.minY, accuracy: 0.001, "circles the right line")
        // Unrelated text doesn't match by accident.
        XCTAssertTrue(FindText.find("web app code based review", in: [line("Mobile app design review", 0, 0)]).isEmpty)
    }

    func testAICirclesSnapToTheNearestMatch() {
        let a = line("Checkout", 0.1, 0.1), b = line("Checkout", 0.8, 0.8)
        // The AI pointed near the second one (y 790, x 870 on the 0–1000 scale).
        let snapped = FindText.snap(query: "checkout", nearY: 790, x: 870, in: [a, b])
        XCTAssertEqual(snapped, b.box)
        // One clear match: used even if the AI was far off.
        XCTAssertEqual(FindText.snap(query: "checkout", nearY: 900, x: 900, in: [a]), a.box)
        XCTAssertNil(FindText.snap(query: "refund", nearY: 500, x: 500, in: [a, b]))
    }

    func testNothingFound() {
        XCTAssertTrue(FindText.find("refund", in: [line("Checkout", 0, 0)]).isEmpty)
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

/// "mark where … is written": always understood, and never answered with nothing drawn.
final class MarkRequestTests: XCTestCase {
    private func line(_ t: String, _ y: CGFloat) -> ScreenTextLine {
        ScreenTextLine(text: t, box: CGRect(x: 0.1, y: y, width: 0.3, height: 0.02), candidate: nil)
    }

    func testMarkQueries() {
        XCTAssertEqual(FindText.query("Mark where release notes are written."), "release notes")
        // "written" is often misheard; the verb at the end doesn't matter when asked to mark.
        XCTAssertEqual(FindText.query("Mark where the release notes are registered."), "release notes")
        XCTAssertEqual(FindText.query("Hey Sidekick, can you mark all the places where total is returned"), "total")
        XCTAssertEqual(FindText.query("underline the word invoice"), "invoice")
        XCTAssertEqual(FindText.query("mark checkout on the screen"), "checkout")
        XCTAssertEqual(FindText.query("mark where cart, total, and help are written, please"), "cart and total and help")
        XCTAssertEqual(FindText.query("where are release notes written"), "release notes")
        XCTAssertEqual(FindText.query("show me where the totals are"), "totals")
    }

    func testMarkingThatIsntAboutTextOnScreen() {
        XCTAssertNil(FindText.query("mark this email as read"))
        XCTAssertNil(FindText.query("mark the first task done"))
        XCTAssertNil(FindText.query("mark it"))
        XCTAssertFalse(FindText.isMarkRequest("what's on the market today"))
        XCTAssertFalse(FindText.isMarkRequest("did mark reply"))
        XCTAssertTrue(FindText.isMarkRequest("Sidekick, please circle the total"))
    }

    func testMarksEveryPartOfAList() {
        let lines = [line("Cart", 0.1), line("Order total", 0.3), line("Help", 0.9)]
        XCTAssertEqual(FindText.locate("cart and help", in: lines).boxes.count, 2)
        let some = FindText.locate("cart and refund", in: lines)
        XCTAssertEqual(some.missing, ["refund"])
        XCTAssertEqual(some.boxes.count, 1)
        XCTAssertTrue(some.isMostOf("cart and refund"), "half is enough: mark it, say what's missing")
        XCTAssertEqual(some.partialReply, "marked what I found, but I can't see \"refund\" on your screen.")
        let misheard = FindText.locate("help and blue travel plans", in: lines)
        XCTAssertFalse(misheard.isMostOf("help and blue travel plans"), "probably one misheard name")
        XCTAssertFalse(FindText.locate("refund", in: lines).isMostOf("refund"))
        // A name with "and" in it is one thing, not two.
        let whole = FindText.locate("terms and conditions", in: [line("Terms and conditions", 0.5), line("Terms", 0.7)])
        XCTAssertEqual(whole.boxes.count, 1)
        XCTAssertEqual(whole.boxes.first?.minY ?? 0, 0.5, accuracy: 0.001)
    }

    func testClosestTextWhenPartWasMisheard() {
        let lines = [line("Budget plan", 0.1), line("Read me: release notes", 0.4), line("Settings", 0.8)]
        // Heard "green and release notes".
        let near = FindText.closest("green and release notes", in: lines)
        XCTAssertEqual(near?.text, "release notes")
        XCTAssertEqual(near?.box.minY ?? 0, 0.4, accuracy: 0.001)
        XCTAssertGreaterThan(near?.share ?? 0, 0.6, "one word off: no need to ask the AI")
        // The AI sees the likely lines first, even on a busy screen.
        let busy = (0..<80).map { line("Row number \($0)", 0.2) } + [line("Release notes", 0.9)]
        XCTAssertTrue(FindText.list(busy, near: "green and release notes").hasPrefix("910,"))
        XCTAssertNil(FindText.closest("paper boats", in: lines), "nothing in common: don't guess")
        XCTAssertNil(FindText.closest("budget holiday flights", in: lines), "one shared word isn't enough")
    }

    func testTagsTheAIMightUseForMarking() {
        XCTAssertEqual(TagParser.parse(#"MARK y=100 x=200 label="a""#), .circle(y: 100, x: 200, r: nil, label: "a"))
        XCTAssertEqual(TagParser.parse("CIRCLE y1=1 x1=2 y2=3 x2=4"), .highlight(y1: 1, x1: 2, y2: 3, x2: 4, label: nil))
        XCTAssertEqual(TagParser.parse("HIGHLIGHT y=5 x=6"), .circle(y: 5, x: 6, r: nil, label: nil))
        var p = TagParser()
        _ = p.push("Sure. [SCRIBBLE y=1 x=2]")
        XCTAssertEqual(p.dropped, ["SCRIBBLE"])
    }

    func testMarkRequestsKeepTheScreenshot() {
        XCTAssertTrue(ScreenIntent.voiceNeedsScreen("mark the totals", inked: false, teaching: false, previousUsedScreen: false))
    }
}
