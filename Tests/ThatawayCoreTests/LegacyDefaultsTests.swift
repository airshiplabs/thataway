import Foundation
import Testing
@testable import ThatawayCore

@Suite struct LegacyDefaultsTests {
    private func freshSuite() -> UserDefaults {
        let name = "thataway-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func copiesKeysMissingFromCurrent() {
        let old = freshSuite()
        let current = freshSuite()
        old.set(Data([1, 2]), forKey: "HotKey")

        LegacyDefaults.copyMissing(["HotKey"], from: old, to: current)

        #expect(current.data(forKey: "HotKey") == Data([1, 2]))
    }

    @Test func keepsKeysCurrentAlreadyHas() {
        let old = freshSuite()
        let current = freshSuite()
        old.set(Data([1]), forKey: "HotKey")
        current.set(Data([9]), forKey: "HotKey")

        LegacyDefaults.copyMissing(["HotKey"], from: old, to: current)

        #expect(current.data(forKey: "HotKey") == Data([9]))
    }

    @Test func copiesOnlyTheNamedKeys() {
        let old = freshSuite()
        let current = freshSuite()
        old.set(Data([1]), forKey: "HotKey")
        old.set(Data([2]), forKey: "Other")

        LegacyDefaults.copyMissing(["HotKey", "AskHotKey"], from: old, to: current)

        #expect(current.data(forKey: "HotKey") == Data([1]))
        #expect(current.object(forKey: "AskHotKey") == nil)
        #expect(current.object(forKey: "Other") == nil)
    }
}
