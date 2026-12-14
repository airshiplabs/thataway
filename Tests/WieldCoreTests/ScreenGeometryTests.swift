import CoreGraphics
import Testing
@testable import WieldCore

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

    @Test func wrappedTextFrameEnclosesTheSiblingItWrapsAround() {
        let wrappedText = CGRect(x: 80, y: 100, width: 600, height: 48)
        let inlineCode = CGRect(x: 200, y: 102, width: 70, height: 20)
        let listMarker = CGRect(x: 60, y: 102, width: 12, height: 20)
        #expect(ScreenGeometry.wrapsAround(wrappedText, siblings: [listMarker, inlineCode]))
        #expect(!ScreenGeometry.wrapsAround(wrappedText, siblings: [listMarker]))
        #expect(!ScreenGeometry.wrapsAround(wrappedText, siblings: []))
    }

    @Test func oneLineLabelOverlappingAnotherLabelDoesNotWrapAroundIt() {
        let label = CGRect(x: 20, y: 300, width: 85, height: 16)
        let overlappingLabel = CGRect(x: 20, y: 300, width: 54, height: 16)
        #expect(!ScreenGeometry.wrapsAround(label, siblings: [overlappingLabel]))
    }

    @Test func pointOnADisplayAboveThePrimaryHasNegativeTopLeftY() {
        let appKitPoint = CGPoint(x: 10, y: 1500)
        let topLeft = ScreenGeometry.flipped(appKitPoint, primaryScreenHeight: 1000)
        #expect(topLeft == CGPoint(x: 10, y: -500))
    }
}
