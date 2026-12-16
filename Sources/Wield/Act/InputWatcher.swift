import AppKit
import Carbon
import WieldCore

/// Watches for the user's own pointer and key input in other apps while a task can act. A
/// global monitor sees only events that go to other apps, so typing in the panel never
/// reaches it. macOS sends some pointer moves to Wield though the pointer is over another
/// app's window, so a local monitor watches pointer moves too, with the same filter. The
/// handlers read the event type, and for a pointer move its location. They never read which
/// key.
///
/// While another app holds secure keyboard entry, macOS sends the global monitor no key
/// presses at all, so the watcher also checks for secure keyboard entry, four times a second,
/// and reports each change.
@MainActor
final class InputWatcher {
    private var monitor: Any?
    private var localMonitor: Any?
    private var secureInputTimer: Timer?
    /// True while another app holds secure keyboard entry, as of the last check.
    private(set) var keysHidden = false

    private static let secureInputCheck: TimeInterval = 0.25

    private static let watched: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown,
    ]

    /// Adds each monitor that is not in place yet. The loop calls this on every change while
    /// it watches input, so a monitor already in place is kept, never added twice.
    func start(onInput: @escaping @MainActor (TaskLoop.Pause) -> Void, onKeysHidden: @escaping @MainActor (Bool) -> Void) {
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: Self.watched) { event in
                // A global monitor's handler runs on the main thread.
                MainActor.assumeIsolated {
                    guard let why = Self.pause(for: event) else { return }
                    onInput(why)
                }
            }
        }
        if localMonitor == nil {
            // Only moves: a click or a key that reaches Wield is the user working in the panel.
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                MainActor.assumeIsolated {
                    if let why = Self.pause(for: event) { onInput(why) }
                }
                return event
            }
        }
        if secureInputTimer == nil {
            let timer = Timer(timeInterval: Self.secureInputCheck, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkSecureInput(onKeysHidden) }
            }
            RunLoop.main.add(timer, forMode: .common)
            // Set before the first check: a change it reports can call `start` again, which
            // then finds this timer, where it would otherwise add a second one that `stop` never ends.
            secureInputTimer = timer
            checkSecureInput(onKeysHidden)
        }
    }

    func stop() {
        for watching in [monitor, localMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(watching) }
        monitor = nil
        localMonitor = nil
        secureInputTimer?.invalidate()
        secureInputTimer = nil
    }

    private func checkSecureInput(_ onKeysHidden: @MainActor (Bool) -> Void) {
        let hidden = IsSecureEventInputEnabled()
        guard hidden != keysHidden else { return }
        keysHidden = hidden
        Log.app.notice("secure-input on=\(hidden, privacy: .public)")
        onKeysHidden(hidden)
    }

    /// Nil for Wield's own events, which carry the marker, and for a move over a Wield window.
    private static func pause(for event: NSEvent) -> TaskLoop.Pause? {
        let marked = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == InputPoster.marker
        #if WIELD_TEST_HOOKS
        // A key press is kept in the log, so a run where a key did not pause shows whether one arrived.
        if event.type == .keyDown {
            Log.app.notice("input-watch type=\(event.type.rawValue, privacy: .public) marked=\(marked, privacy: .public)")
        } else {
            Log.app.debug("input-watch type=\(event.type.rawValue, privacy: .public) marked=\(marked, privacy: .public)")
        }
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
