import AppKit
import WieldCore

/// Watches for the user's own pointer and key input in other apps while a task can act. A
/// global monitor sees only events that go to other apps, so typing in the panel never
/// reaches it. The handler reads the event type, and for a pointer move its location. It
/// never reads which key.
@MainActor
final class InputWatcher {
    private var monitor: Any?

    private static let watched: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown,
    ]

    func start(onInput: @escaping @MainActor (TaskLoop.Pause) -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: Self.watched) { event in
            // A global monitor's handler runs on the main thread.
            MainActor.assumeIsolated {
                guard let why = Self.pause(for: event) else { return }
                onInput(why)
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Nil for Wield's own events, which carry the marker, and for a move over a Wield window.
    private static func pause(for event: NSEvent) -> TaskLoop.Pause? {
        let marked = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == InputPoster.marker
        #if WIELD_TEST_HOOKS
        Log.app.debug("input-watch type=\(event.type.rawValue, privacy: .public) marked=\(marked, privacy: .public)")
        #endif
        if marked { return nil }
        if event.type == .keyDown { return .keyboard }
        if event.type == .mouseMoved, overWieldWindow() { return nil }
        return .pointer
    }

    private static func overWieldWindow() -> Bool {
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return NSApp.windows.contains { $0.windowNumber == number && $0.isVisible && !$0.ignoresMouseEvents }
    }
}
