import Foundation

public enum LegacyDefaults {
    public static let oldBundleIdentifier = "ai.thataway.Thataway"

    public static func copyMissing(_ keys: [String], from old: UserDefaults, to current: UserDefaults) {
        for key in keys where current.object(forKey: key) == nil {
            if let value = old.object(forKey: key) {
                current.set(value, forKey: key)
            }
        }
    }
}
