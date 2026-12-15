import AppKit
import CoreGraphics

/// Posts real pointer and key events for a step. Every event carries `marker`, so the input
/// watcher can tell Wield's own input from the user's.
enum InputPoster {
    struct Failure: Error {
        let reason: String
        let check: String
    }

    /// Set in `.eventSourceUserData` on every event Wield posts.
    static let marker: Int64 = 0x5749_454C_44

    private static let gap: Duration = .milliseconds(12)

    /// Moves the pointer to the point, then clicks it. Once the mouse down posts, the mouse up
    /// posts too, so a cancel never leaves the button held.
    static func click(at point: CGPoint) async throws(Failure) {
        let events = try [
            mouse(.mouseMoved, at: CGPoint(x: point.x - 1, y: point.y - 1)),
            mouse(.mouseMoved, at: point),
            mouse(.leftMouseDown, at: point),
            mouse(.leftMouseUp, at: point),
        ]
        for event in events {
            event.post(tap: .cghidEventTap)
            try? await Task.sleep(for: gap)
        }
    }

    /// Why typing stopped before the last character.
    enum TypeStop: Sendable {
        case cancelled
        /// A Wield window holds the keyboard, so the next key would land in it.
        case wieldHasKeys
    }

    /// Types the text one character per key event pair, as a keyboard would, with key code 0
    /// and the character as the event's string. Before each character it checks for a cancel
    /// and for a Wield key window, and stops there.
    static func type(_ text: String) async throws(Failure) -> (typed: Int, stop: TypeStop?) {
        var typed = 0
        for character in text {
            if Task.isCancelled { return (typed, .cancelled) }
            if await MainActor.run(body: { NSApp.windows.contains(where: \.isKeyWindow) }) { return (typed, .wieldHasKeys) }
            let units = Array(String(character).utf16)
            for keyDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown) else {
                    throw Failure(reason: "macOS did not create the input event.", check: "no-event")
                }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.setIntegerValueField(.eventSourceUserData, value: marker)
                event.post(tap: .cghidEventTap)
            }
            typed += 1
            try? await Task.sleep(for: gap)
        }
        return (typed, nil)
    }

    private static func mouse(_ type: CGEventType, at point: CGPoint) throws(Failure) -> CGEvent {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            throw Failure(reason: "macOS did not create the input event.", check: "no-event")
        }
        event.flags = []
        if type == .leftMouseDown || type == .leftMouseUp {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        return event
    }
}
