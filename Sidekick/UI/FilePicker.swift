import AppKit

/// Open panels that always come up in front: Sidekick is a menu bar app and the notch panel floats above normal
/// windows, so a plain NSOpenPanel can open behind it (or behind the app you were in).
enum FilePicker {
    /// Above the notch panel (which sits at main menu + 2).
    static let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)

    @MainActor
    static func choose(_ panel: NSOpenPanel, completion: @escaping ([URL]) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        panel.level = level
        panel.begin { response in completion(response == .OK ? panel.urls : []) }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// Blocking version for settings buttons.
    @MainActor
    static func run(_ panel: NSOpenPanel) -> [URL] {
        NSApp.activate(ignoringOtherApps: true)
        panel.level = level
        return panel.runModal() == .OK ? panel.urls : []
    }
}
