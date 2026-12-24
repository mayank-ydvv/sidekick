import CoreGraphics

/// The chooser has its own reading width, independent of a selected app's size preset.
public enum WindowPickerLayout {
    public static let width: CGFloat = 520
    /// Space left and right of everything in it.
    public static let margin: CGFloat = 20
    /// Above the first row: the title, the search box and the heading. Below the last: the message and the keys.
    public static let top: CGFloat = 156
    public static let bottom: CGFloat = 84
    public static let rowHeight: CGFloat = 48
    public static let rowSpacing: CGFloat = 4
    /// As tall as its rows need, from three (so messages fit) to six; more than that scroll.
    public static func size(rows: Int, available: CGSize) -> CGSize {
        let height = top + rowsHeight(min(max(rows, 3), 6)) + bottom
        return CGSize(width: max(1, min(width, available.width - 32)), height: max(1, min(height, available.height - 32)))
    }
    public static func rowsHeight(_ rows: Int) -> CGFloat {
        CGFloat(max(rows, 0)) * rowHeight + CGFloat(max(rows - 1, 0)) * rowSpacing
    }
}
