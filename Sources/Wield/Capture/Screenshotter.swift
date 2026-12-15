import AppKit
import WieldCore
@preconcurrency import ScreenCaptureKit

enum Screenshotter {
    private static let longestSidePixels: CGFloat = 1568

    /// A picture of the part of `rect` on the display that holds most of it, with the pixel
    /// size and screen area a click's pixels map through.
    static func capture(ofTopLeftRect rect: CGRect) async -> ScreenPicture? {
        await capture(holding: rect, coverage: .pointedArea)
    }

    /// The whole display that holds most of `rect`, for the look after a batch.
    static func captureDisplay(holding rect: CGRect) async -> ScreenPicture? {
        await capture(holding: rect, coverage: .wholeDisplay)
    }

    private static func capture(holding rect: CGRect, coverage: ScreenPicture.Coverage) async -> ScreenPicture? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            let display = content.displays.max { first, second in
                area(first.frame.intersection(rect)) < area(second.frame.intersection(rect))
            }
            guard let display else { return nil }
            let visible = coverage == .wholeDisplay ? display.frame : rect.intersection(display.frame)
            guard !visible.isEmpty, !display.frame.intersection(rect).isNull else { return nil }

            let ownPID = ProcessInfo.processInfo.processIdentifier
            let filter = SCContentFilter(
                display: display,
                excludingWindows: content.windows.filter { window in
                    guard let owner = window.owningApplication?.processID else { return false }
                    return !OwnWindows.isPointable(ownerPID: owner, ownPID: ownPID, layer: window.windowLayer)
                }
            )
            let pixelsPerPoint = CGFloat(filter.pointPixelScale)
            let longest = max(visible.width, visible.height) * pixelsPerPoint
            let scale = pixelsPerPoint * min(1, longestSidePixels / longest)

            let configuration = SCStreamConfiguration()
            configuration.sourceRect = visible.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            configuration.width = max(1, Int(visible.width * scale))
            configuration.height = max(1, Int(visible.height * scale))
            configuration.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
            return ScreenPicture(
                png: png, pixelWidth: image.width, pixelHeight: image.height, topLeftRect: visible, coverage: coverage
            )
        } catch {
            Log.app.error("screenshot failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}
