import SwiftUI

/// Sidekick's one look: every screen takes its text sizes, colours and corners from here.
/// Text is lowercase everywhere (the app's voice); names of other apps, people and files keep their own spelling.
enum Theme {
    /// The five text sizes. Nothing smaller than `caption` (11 pt), so small print stays readable on black.
    enum TextSize: CGFloat {
        case caption = 11, small = 12, body = 13, title = 15, large = 22
    }

    /// Corner radii, outermost first: hub cards, things inside a card, small chips and fields.
    enum Radius {
        static let card: CGFloat = 18
        static let inner: CGFloat = 14
        static let small: CGFloat = 10
    }

    /// Spacing steps.
    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24
    }

    /// Status colours (also used by the island).
    static let success = IslandColor.green
    static let warning = IslandColor.orange
    static let danger = IslandColor.red
    static let info = IslandColor.blue
    /// Secondary text on the black notch: brighter than `.secondary` so small print keeps its contrast.
    static let dimText = Color.white.opacity(0.62)
}

extension Font {
    /// A Theme text size: `.font(.ui(.small, weight: .semibold))`.
    static func ui(_ size: Theme.TextSize, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size.rawValue, weight: weight, design: design)
    }
}

enum IslandColor {
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let green = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let red = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let purple = Color(red: 0.37, green: 0.36, blue: 0.9)
    static let blue = Color(red: 0.04, green: 0.52, blue: 1.0)
}

enum Palette {
    static let panel = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let sidebar = Color(red: 0.11, green: 0.11, blue: 0.11)
    static let field = Color.white.opacity(0.08)
    static let userBubbleTop = Color(red: 0.76, green: 0.85, blue: 1.0)
    static let userBubbleBottom = Color(red: 0.62, green: 0.76, blue: 1.0)
    static let userText = Color(red: 0.07, green: 0.11, blue: 0.2)
    static let replyBubble = Color(red: 0.17, green: 0.17, blue: 0.18)
    static let selected = LinearGradient(colors: [Color(red: 0.74, green: 0.84, blue: 1.0), Color(red: 0.6, green: 0.75, blue: 1.0)],
                                         startPoint: .top, endPoint: .bottom)
    static let talkPill = LinearGradient(colors: [Color(red: 0.72, green: 0.83, blue: 1.0), Color(red: 0.45, green: 0.62, blue: 0.98)],
                                         startPoint: .top, endPoint: .bottom)
    static let unread = Color(red: 0.2, green: 0.5, blue: 1.0)
}
