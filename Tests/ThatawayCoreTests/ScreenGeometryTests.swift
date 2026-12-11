import CoreGraphics
import Testing
@testable import ThatawayCore

@Suite struct ScreenGeometryTests {
    @Test func topLeftRectBecomesBottomLeftRect() {
        let topLeft = CGRect(x: 100, y: 50, width: 200, height: 30)
        let bottomLeft = ScreenGeometry.flipped(topLeft, primaryScreenHeight: 1000)
        #expect(bottomLeft == CGRect(x: 100, y: 920, width: 200, height: 30))
    }

    @Test func flippingTwiceReturnsTheOriginal() {
        let rect = CGRect(x: -1440, y: -200, width: 320, height: 48)
        let roundTrip = ScreenGeometry.flipped(
            ScreenGeometry.flipped(rect, primaryScreenHeight: 1117),
            primaryScreenHeight: 1117
        )
        #expect(roundTrip == rect)
    }

    @Test func pointOnADisplayAboveThePrimaryHasNegativeTopLeftY() {
        let appKitPoint = CGPoint(x: 10, y: 1500)
        let topLeft = ScreenGeometry.flipped(appKitPoint, primaryScreenHeight: 1000)
        #expect(topLeft == CGPoint(x: 10, y: -500))
    }
}
