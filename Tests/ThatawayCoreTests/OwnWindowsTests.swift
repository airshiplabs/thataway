import Testing
@testable import ThatawayCore

@Suite struct OwnWindowsTests {
    @Test func otherAppsArePointableAtAnyLayer() {
        #expect(OwnWindows.isPointable(ownerPID: 7, ownPID: 1, layer: 0))
        #expect(OwnWindows.isPointable(ownerPID: 7, ownPID: 1, layer: 3))
    }

    @Test func ownSettingsWindowIsPointable() {
        #expect(OwnWindows.isPointable(ownerPID: 1, ownPID: 1, layer: 0))
    }

    @Test func ownPanelAndOverlayAreSkipped() {
        #expect(!OwnWindows.isPointable(ownerPID: 1, ownPID: 1, layer: 3))
        #expect(!OwnWindows.isPointable(ownerPID: 1, ownPID: 1, layer: 1000))
    }
}
