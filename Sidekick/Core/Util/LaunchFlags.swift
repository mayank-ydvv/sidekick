import Foundation

/// Hidden test and debug switches (`-talkProbe "…"`, `-verbose YES`, …). Read from the launch arguments only, so a
/// value left in the app's saved settings can never switch one on by itself.
enum LaunchFlags {
    nonisolated(unsafe) private static let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)

    static func string(_ key: String) -> String? {
        switch args[key] {
        case let s as String: s
        case let n as NSNumber: n.stringValue
        default: nil
        }
    }

    static func bool(_ key: String) -> Bool {
        if let b = args[key] as? Bool { return b }
        guard let s = string(key)?.lowercased() else { return false }
        return ["yes", "true", "1"].contains(s)
    }

    static func double(_ key: String) -> Double { string(key).flatMap(Double.init) ?? 0 }
    static func integer(_ key: String) -> Int { string(key).flatMap(Int.init) ?? 0 }
}
