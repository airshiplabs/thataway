import CoreGraphics

public enum ScreenGeometry {
    public static func flipped(_ point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    public static func wrapsAround(_ textFrame: CGRect, siblings: [CGRect]) -> Bool {
        siblings.contains { sibling in
            textFrame.contains(CGPoint(x: sibling.midX, y: sibling.midY))
                && textFrame.height >= sibling.height * 1.5
        }
    }

    public static func flipped(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}
