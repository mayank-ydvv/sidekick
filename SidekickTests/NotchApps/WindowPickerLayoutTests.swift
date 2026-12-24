import XCTest
import CoreGraphics
import DropyCore

final class WindowPickerLayoutTests: XCTestCase {
    private let large = CGSize(width: 3440, height: 1440)

    func testIsAsTallAsItsRows() {
        for rows in 3...6 {
            let size = WindowPickerLayout.size(rows: rows, available: large)
            XCTAssertEqual(size.width, WindowPickerLayout.width)
            XCTAssertEqual(size.height - WindowPickerLayout.top - WindowPickerLayout.bottom, WindowPickerLayout.rowsHeight(rows))
        }
    }
    func testFewRowsLeaveRoomForMessagesAndManyScroll() {
        XCTAssertEqual(WindowPickerLayout.size(rows: 0, available: large), WindowPickerLayout.size(rows: 3, available: large))
        XCTAssertEqual(WindowPickerLayout.size(rows: 40, available: large), WindowPickerLayout.size(rows: 6, available: large))
    }
    func testSmallDisplaysKeepMarginsAndScrollInsteadOfOverflowing() {
        XCTAssertEqual(WindowPickerLayout.size(rows: 6, available: CGSize(width: 480, height: 400)),
                       CGSize(width: 448, height: 368))
        XCTAssertEqual(WindowPickerLayout.size(rows: 3, available: .zero), CGSize(width: 1, height: 1))
    }
    func testRowsHeight() {
        XCTAssertEqual(WindowPickerLayout.rowsHeight(0), 0)
        XCTAssertEqual(WindowPickerLayout.rowsHeight(1), WindowPickerLayout.rowHeight)
        XCTAssertEqual(WindowPickerLayout.rowsHeight(2), 2 * WindowPickerLayout.rowHeight + WindowPickerLayout.rowSpacing)
    }
}
