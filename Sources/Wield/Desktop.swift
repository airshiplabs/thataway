import AppKit

/// Where Wield meets the pointer, the keyboard, and the screen. A headless check run
/// replaces each of these, so it never touches the desktop of the person at the Mac.
@MainActor
enum Desktop {
    static var pointer: CGPoint {
        #if WIELD_TEST_HOOKS
        if Headless.isOn { return Headless.pointer }
        #endif
        return NSEvent.mouseLocation
    }

    static func show(_ window: NSWindow) {
        #if WIELD_TEST_HOOKS
        if Headless.isOn {
            window.level = Headless.level
            window.ignoresMouseEvents = true
        }
        #endif
        window.orderFrontRegardless()
    }

    static func giveKeys(to window: NSWindow) {
        #if WIELD_TEST_HOOKS
        if Headless.isOn {
            (window as? ChatPanel)?.onBecomeKey?()
            return
        }
        #endif
        window.makeKey()
    }

    static func activateApp() {
        #if WIELD_TEST_HOOKS
        if Headless.isOn { return }
        #endif
        NSApp.activate(ignoringOtherApps: true)
    }
}
