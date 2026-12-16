import AppKit
import ApplicationServices
@preconcurrency import ScreenCaptureKit

@MainActor
enum Permissions {
    nonisolated static let accessibilityNeededToAct =
        "Wield needs the Accessibility permission to act. Turn it on in Wield Settings."

    static var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static var screenRecordingGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// The grant that lets Wield post pointer and key events. System Settings lists it under
    /// Accessibility.
    static var inputPostingGranted: Bool {
        CGPreflightPostEventAccess()
    }

    static func promptForAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // On recent macOS, CGRequestScreenCaptureAccess can return without a prompt and without
    // listing Wield in System Settings. A real ScreenCaptureKit query does both.
    static func promptForScreenRecording() async {
        if CGRequestScreenCaptureAccess() { return }
        _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private static func open(_ settingsURL: String) {
        guard let url = URL(string: settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }
}
