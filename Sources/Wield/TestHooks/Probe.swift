#if WIELD_TEST_HOOKS
import AppKit
import WieldCore

@MainActor
enum Probe {
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    static func topLeft(appKitRect: CGRect) -> [String: Any] {
        json(ScreenGeometry.flipped(appKitRect, primaryScreenHeight: primaryScreenHeight))
    }

    static func json(_ rect: CGRect) -> [String: Any] {
        [
            "x": Double(rect.minX),
            "y": Double(rect.minY),
            "width": Double(rect.width),
            "height": Double(rect.height),
        ]
    }
}
#endif
