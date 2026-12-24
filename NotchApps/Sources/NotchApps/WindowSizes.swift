import CoreGraphics
import Foundation

/// The sizes apps insist on: "asked for 884x499, got 980x600". Kept between starts.
enum WindowSizes {
    static let key = "notchApps.sizes.v1"

    static func real(for bundleID: String, asked: CGSize, in defaults: UserDefaults = Storage.defaults) -> CGSize? {
        guard let v = (defaults.dictionary(forKey: key)?[bundleID]) as? [Double], v.count == 4, v[2] >= 1, v[3] >= 1,
              WindowMover.same(CGSize(width: v[0], height: v[1]), asked) else { return nil }
        return CGSize(width: v[2], height: v[3])
    }

    static func remember(_ real: CGSize, for bundleID: String, asked: CGSize, in defaults: UserDefaults = Storage.defaults) {
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[bundleID] = [asked.width, asked.height, real.width, real.height].map(Double.init)
        defaults.set(all, forKey: key)
    }
}
