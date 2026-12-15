#if WIELD_TEST_HOOKS
import CoreGraphics
import Foundation

@MainActor
enum InputSynthesizer {
    private static let gap: Duration = .milliseconds(12)
    private static let dragSteps = 12

    static func flags(named names: [String]) throws -> CGEventFlags {
        try names.reduce(into: CGEventFlags()) { flags, name in
            switch name {
            case "control": flags.insert(.maskControl)
            case "option": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            case "command": flags.insert(.maskCommand)
            case "function": flags.insert(.maskSecondaryFn)
            default: throw ControlError("unknown modifier \"\(name)\"")
            }
        }
    }

    static func key(code: CGKeyCode, flags: CGEventFlags) async throws {
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: keyDown)
            event?.flags = flags
            try post(event)
            try await Task.sleep(for: gap)
        }
    }

    static func type(_ text: String) async throws {
        for character in text {
            let units = Array(String(character).utf16)
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                try post(event)
            }
            try await Task.sleep(for: gap)
        }
    }

    static func move(to point: CGPoint) async throws {
        try await mouse(.mouseMoved, at: CGPoint(x: point.x - 1, y: point.y - 1))
        try await mouse(.mouseMoved, at: point)
    }

    static func click(at point: CGPoint) async throws {
        try await move(to: point)
        try await mouse(.leftMouseDown, at: point)
        try await mouse(.leftMouseUp, at: point)
    }

    static func drag(from start: CGPoint, to end: CGPoint) async throws {
        try await move(to: start)
        try await mouse(.leftMouseDown, at: start)
        for step in 1...dragSteps {
            let progress = CGFloat(step) / CGFloat(dragSteps)
            try await mouse(.leftMouseDragged, at: CGPoint(
                x: start.x + (end.x - start.x) * progress,
                y: start.y + (end.y - start.y) * progress
            ))
        }
        try await mouse(.leftMouseUp, at: end)
    }

    static func scroll(deltaY: Int32) async throws {
        try post(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: deltaY,
            wheel2: 0,
            wheel3: 0
        ))
        try await Task.sleep(for: gap)
    }

    private static func mouse(_ type: CGEventType, at point: CGPoint) async throws {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = []
        if type == .leftMouseDown || type == .leftMouseUp {
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        try post(event)
        try await Task.sleep(for: gap)
    }

    private static func post(_ event: CGEvent?) throws {
        guard let event else { throw ControlError("macOS did not create the input event") }
        if Headless.isOn {
            try Headless.deliver(event)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }
}
#endif
