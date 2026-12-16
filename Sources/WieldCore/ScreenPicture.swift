import CoreGraphics
import Foundation

/// One screenshot and the screen area it shows, so a pixel the model names maps back to a
/// screen point.
public struct ScreenPicture: Sendable, Equatable {
    /// The area the picture covers: the pointed area at pointing time, or the whole display after
    /// a batch. Either way it shows only the windows of the app the user pointed at.
    public enum Coverage: Sendable, Equatable { case pointedArea, wholeDisplay }

    public let png: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// The screen area shown, in global top-left points.
    public let topLeftRect: CGRect
    public let coverage: Coverage

    public init(png: Data, pixelWidth: Int, pixelHeight: Int, topLeftRect: CGRect, coverage: Coverage) {
        self.png = png
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.topLeftRect = topLeftRect
        self.coverage = coverage
    }

    /// The global top-left point that pixel `x`, `y` shows. Nil for a pixel outside the picture.
    public func screenPoint(x: Double, y: Double) -> CGPoint? {
        guard
            x.isFinite, y.isFinite, x >= 0, y >= 0,
            x < Double(pixelWidth), y < Double(pixelHeight)
        else { return nil }
        return CGPoint(
            x: topLeftRect.minX + x * topLeftRect.width / Double(pixelWidth),
            y: topLeftRect.minY + y * topLeftRect.height / Double(pixelHeight)
        )
    }

    /// The pixels that show the part of `rect` inside the picture, in whole pixels.
    /// Nil when `rect` misses the picture.
    public func pixelRect(of rect: CGRect) -> CGRect? {
        let shown = rect.intersection(topLeftRect)
        guard !shown.isNull, !shown.isEmpty, topLeftRect.width > 0, topLeftRect.height > 0 else { return nil }
        let xScale = Double(pixelWidth) / topLeftRect.width
        let yScale = Double(pixelHeight) / topLeftRect.height
        let left = ((shown.minX - topLeftRect.minX) * xScale).rounded(.down)
        let top = ((shown.minY - topLeftRect.minY) * yScale).rounded(.down)
        let right = min(((shown.maxX - topLeftRect.minX) * xScale).rounded(.up), Double(pixelWidth))
        let bottom = min(((shown.maxY - topLeftRect.minY) * yScale).rounded(.up), Double(pixelHeight))
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
