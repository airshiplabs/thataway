#if WIELD_TEST_HOOKS
import AppKit
@preconcurrency import ScreenCaptureKit

enum ScreenSnapshot {
    static func mainDisplayPNG(croppedTo topLeftRect: CGRect?) async throws -> Data {
        guard CGPreflightScreenCaptureAccess() else {
            throw ControlError("Screen Recording is off for Wield")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
            throw ControlError("ScreenCaptureKit did not list the main display")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let whole = CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let shown = topLeftRect.map { $0.intersection(whole) } ?? whole
        guard !shown.isEmpty else {
            throw ControlError("the screenshot area is outside the main display")
        }
        let pixelsPerPoint = topLeftRect == nil ? 1 : CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = shown
        configuration.width = Int(shown.width * pixelsPerPoint)
        configuration.height = Int(shown.height * pixelsPerPoint)
        configuration.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ControlError("could not encode the screenshot as PNG")
        }
        return png
    }
}
#endif
