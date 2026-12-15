import AppKit
import WieldCore
@preconcurrency import ScreenCaptureKit

/// Every picture Wield sends shows only the windows of the app the user pointed at. Other apps,
/// the desktop, and Wield's panel and overlay are left out, so the model never sees what the
/// user did not point at.
enum Screenshotter {
    enum Failure: Error, Equatable {
        /// The pointed app has no window on screen in the area, or no app was pointed at.
        case noAppWindow
        case failed
    }

    private static let longestSidePixels: CGFloat = 1568

    /// A picture of the part of `rect` on the display that holds most of it, with the pixel
    /// size and screen area a click's pixels map through. Nil when the app `pid` has no window
    /// there.
    static func capture(ofTopLeftRect rect: CGRect, showing pid: pid_t?) async -> ScreenPicture? {
        try? await capture(holding: rect, coverage: .pointedArea, showing: pid).get()
    }

    /// The whole display that holds most of `rect`, for the look after a batch, with only the
    /// windows of the app `pid`.
    static func captureDisplay(holding rect: CGRect, showing pid: pid_t?) async -> Result<ScreenPicture, Failure> {
        await capture(holding: rect, coverage: .wholeDisplay, showing: pid)
    }

    private static func capture(
        holding rect: CGRect, coverage: ScreenPicture.Coverage, showing pid: pid_t?
    ) async -> Result<ScreenPicture, Failure> {
        guard CGPreflightScreenCaptureAccess() else { return .failure(.failed) }
        guard let pid else { return .failure(.noAppWindow) }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                true,
                onScreenWindowsOnly: true
            )
            let display = content.displays.max { first, second in
                area(first.frame.intersection(rect)) < area(second.frame.intersection(rect))
            }
            guard let display else { return .failure(.failed) }
            let visible = coverage == .wholeDisplay ? display.frame : rect.intersection(display.frame)
            guard !visible.isEmpty, !display.frame.intersection(rect).isNull else { return .failure(.failed) }

            // The picture holds only the windows listed here, by window, not by app: a window
            // that comes on screen after this list was read, such as Wield's selection outline,
            // stays out. When the user pointed at Wield's Settings, only that window is listed.
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let windows = content.windows.filter { window in
                window.owningApplication?.processID == pid
                    && OwnWindows.isPointable(ownerPID: pid, ownPID: ownPID, layer: window.windowLayer)
                    && window.frame.intersects(visible)
            }
            guard !windows.isEmpty else { return .failure(.noAppWindow) }
            let filter = SCContentFilter(display: display, including: windows)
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
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                return .failure(.failed)
            }
            return .success(ScreenPicture(
                png: png, pixelWidth: image.width, pixelHeight: image.height, topLeftRect: visible, coverage: coverage
            ))
        } catch {
            Log.app.error("screenshot failed: \(error.localizedDescription, privacy: .public)")
            return .failure(.failed)
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}
