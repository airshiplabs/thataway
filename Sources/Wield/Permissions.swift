import AppKit
import ApplicationServices
@preconcurrency import ScreenCaptureKit

@MainActor
enum Permissions {
    static var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static var screenRecordingGranted: Bool {
        #if WIELD_TEST_HOOKS
        if Headless.isOn { return false }
        #endif
        return CGPreflightScreenCaptureAccess()
    }

    static func promptForAccessibility() {
        #if WIELD_TEST_HOOKS
        if Headless.isOn { return }
        #endif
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
