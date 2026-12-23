import AppKit
import SwiftUI
import DropyCore

/// SwiftUI adapters for the shared semantic palette, plus interaction surface tints.
enum SettingsTheme {
    static let accent = Color(nsColor: DropyAppearance.accent)
    static let background = Color(nsColor: DropyAppearance.background)
    static let sidebar = Color(nsColor: DropyAppearance.sidebar)
    static let card = Color(nsColor: DropyAppearance.card)
    static let badge = Color(nsColor: DropyAppearance.information)
    static let text = Color(nsColor: DropyAppearance.text)
    static let secondaryText = Color(nsColor: DropyAppearance.secondaryText)
    static let separator = Color.primary.opacity(0.06)
    static let control = Color(nsColor: DropyAppearance.control)
    static let controlHover = Color(nsColor: DropyAppearance.controlHover)
    static let selection = Color(nsColor: DropyAppearance.selection)
    static let iconTile = Color(white: 0.30)
}

/// The one type scale and set of dimensions every settings view draws from, so the
/// sidebar, cards, rows and controls line up with each other.
enum SettingsMetrics {
    // Type: a 13-point body with a readable 12-point supporting line.
    static let body = Font.system(size: 13)
    static let bodyEmphasis = Font.system(size: 13, weight: .medium)
    static let header = Font.system(size: 13, weight: .semibold)
    static let detail = Font.system(size: 12)
    static let badge = Font.system(size: 10, weight: .medium)

    // Controls: every button, menu and choice is the same height and corner.
    static let controlHeight: CGFloat = 28
    static let controlRadius: CGFloat = 8
    static let controlSpacing: CGFloat = 8

    // Cards and rows.
    static let cardRadius: CGFloat = 12
    static let cardSpacing: CGFloat = 20
    static let rowHeight: CGFloat = 44
    static let rowInset: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 9

    // Window layout.
    static let titleBarHeight: CGFloat = 52
    static let pageInset: CGFloat = 28
    static let iconSize: CGFloat = 20

    // Sidebar.
    static let sidebarInset: CGFloat = 10
    static let sidebarRowHeight: CGFloat = 32
    static let sidebarWidth: ClosedRange<CGFloat> = 180...320
    static let sidebarDefaultWidth: CGFloat = 208
}

/// Opaque by design: the navigation surface is stable against every wallpaper and

/// A filled, softly rounded push button. `outlined` adds the hairline used for the
/// one call to action in a card; `circular` is for icon-only buttons.
struct SettingsButtonStyle: ButtonStyle {
    var outlined = false
    var circular = false

    func makeBody(configuration: Configuration) -> some View {
        SettingsButtonBody(configuration: configuration, outlined: outlined, circular: circular)
    }
}

private struct SettingsButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let outlined: Bool
    let circular: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var hover = HoverState()

    var body: some View {
        let height = SettingsMetrics.controlHeight
        let shape = RoundedRectangle(cornerRadius: circular ? height / 2 : SettingsMetrics.controlRadius,
                                     style: .continuous)
        configuration.label
            .font(outlined ? SettingsMetrics.bodyEmphasis : SettingsMetrics.body)
            .foregroundStyle(outlined ? SettingsTheme.accent : Color.primary)
            .lineLimit(1)
            .padding(.horizontal, circular ? 0 : 10)
            .frame(minWidth: circular ? height : nil, minHeight: height)
            .background(outlined ? SettingsTheme.accent.opacity(hover.isHovered ? 0.22 : 0.13)
                        : hover.isHovered || configuration.isPressed ? SettingsTheme.controlHover : SettingsTheme.control,
                        in: shape)
            .overlay {
                if outlined || contrast == .increased {
                    shape.strokeBorder(outlined ? SettingsTheme.accent.opacity(0.30) : Color.primary.opacity(0.4), lineWidth: 1)
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(shape)
            .onHover { hover.isHovered = $0 }
            .fixedSize()
    }
}

/// Hover is view-local state. It lives in an object because the local swiftc build
/// does not load SwiftUI's State macro.
@MainActor
final class HoverState: ObservableObject {
    @Published var isHovered = false
}

/// A menu that looks like the push buttons: the current choice and a small chevron.
struct SettingsMenu<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(title: String, value: Value)]

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.value == selection }?.title ?? "")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(SettingsTheme.secondaryText)
            }
        }
        .menuStyle(.button)
        .buttonStyle(SettingsButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
    }
}
