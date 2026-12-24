import Foundation
import DropyCore

/// Where this module keeps things. The device tests get a place of their own: they open a test app, which would
/// otherwise become the app you used last.
enum Storage {
    static let isTest = CommandLine.arguments.contains("-appsProbe")
    static let defaults: UserDefaults = isTest ? UserDefaults(suiteName: "com.mayankyadav.sidekick.probe") ?? .standard : .standard
}

final class PreferenceStore {
    static let key = "notchApps.preferences.v1"
    private let defaults: UserDefaults
    private(set) var value: DropyPreferences

    init(defaults: UserDefaults = Storage.defaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(DropyPreferences.self, from: data) {
            value = saved
        } else {
            value = DropyPreferences()
        }
    }

    func update(_ edit: (inout DropyPreferences) -> Void) {
        edit(&value)
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
