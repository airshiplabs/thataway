import CoreGraphics

public enum ScreenGeometry {
    public static func flipped(_ point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    public static func enclosesCenter(of others: [CGRect], in frame: CGRect) -> Bool {
        others.contains { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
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
