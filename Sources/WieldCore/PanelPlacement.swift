import CoreGraphics

public enum PanelPlacement {
    public enum Side: Sendable, Equatable {
        case below
        case above
    }

    public static func side(
        tallestPanelHeight: CGFloat,
        anchor: CGRect,
        visibleFrame: CGRect,
        gap: CGFloat = 8
    ) -> Side {
        let roomBelow = anchor.minY - gap - visibleFrame.minY
        let roomAbove = visibleFrame.maxY - anchor.maxY - gap
        if roomBelow >= tallestPanelHeight { return .below }
        return roomAbove > roomBelow ? .above : .below
    }

    public static func frame(
        panelSize: CGSize,
        anchor: CGRect,
        visibleFrame: CGRect,
        side: Side,
        gap: CGFloat = 8
    ) -> CGRect {
        let wantedY: CGFloat = switch side {
        case .below: anchor.minY - gap - panelSize.height
        case .above: anchor.maxY + gap
        }
        return CGRect(
            x: clamp(anchor.minX, visibleFrame.minX + gap, visibleFrame.maxX - panelSize.width - gap),
            y: clamp(wantedY, visibleFrame.minY + gap, visibleFrame.maxY - panelSize.height - gap),
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        max(lower, min(value, max(lower, upper)))
    }
}
