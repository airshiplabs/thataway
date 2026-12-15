import AppKit
import Carbon.HIToolbox

struct KeyCombo: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var display: String

    static let standard = KeyCombo(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(controlKey | optionKey),
        display: "⌃⌥Space"
    )

    static let standardAsk = KeyCombo(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(controlKey | optionKey | shiftKey),
        display: "⌃⌥⇧Space"
    )

    static let escape = KeyCombo(keyCode: UInt32(kVK_Escape), carbonModifiers: 0, display: "Esc")

    init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return nil }
        var modifiers = 0
        var symbols = ""
        if flags.contains(.control) { modifiers |= controlKey; symbols += "⌃" }
        if flags.contains(.option) { modifiers |= optionKey; symbols += "⌥" }
        if flags.contains(.shift) { modifiers |= shiftKey; symbols += "⇧" }
        if flags.contains(.command) { modifiers |= cmdKey; symbols += "⌘" }
        let key: String = switch Int(event.keyCode) {
        case kVK_Space: "Space"
        case kVK_Return: "Return"
        case kVK_Tab: "Tab"
        default: event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
        }
        self.init(keyCode: UInt32(event.keyCode), carbonModifiers: UInt32(modifiers), display: symbols + key)
    }
}

struct HotKeyError: LocalizedError {
    let combo: KeyCombo
    let status: OSStatus

    var errorDescription: String? {
        "macOS refused the shortcut \(combo.display) (error \(status)). Another app may own it. Pick a different one in Settings."
    }
}

@MainActor
final class HotKeyCenter {
    struct Token: Hashable {
        fileprivate let id: UInt32
    }

    static let shared = HotKeyCenter()

    private static let signature: OSType = 0x5448_5741
    private var actions: [UInt32: () -> Void] = [:]
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1
    #if WIELD_TEST_HOOKS
    private var combos: [UInt32: KeyCombo] = [:]
    #endif
    private var handlerInstalled = false

    func register(_ combo: KeyCombo, action: @escaping () -> Void) throws -> Token {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        #if WIELD_TEST_HOOKS
        combos[id] = combo
        // Registering Esc would take it from the person at the Mac.
        if Headless.isOn, combo == .escape {
            actions[id] = action
            return Token(id: id)
        }
        #endif
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(),
            0,
            &reference
        )
        guard status == noErr, let reference else {
            throw HotKeyError(combo: combo, status: status)
        }
        references[id] = reference
        actions[id] = action
        return Token(id: id)
    }

    func unregister(_ token: Token) {
        if let reference = references.removeValue(forKey: token.id) {
            UnregisterEventHotKey(reference)
        }
        actions[token.id] = nil
        #if WIELD_TEST_HOOKS
        combos[token.id] = nil
        #endif
    }

    fileprivate func fire(_ id: UInt32) {
        actions[id]?()
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let id = hotKeyID.id
                MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
                return noErr
            },
            1,
            &eventType,
            nil,
            nil
        )
    }
}

#if WIELD_TEST_HOOKS
extension HotKeyCenter {
    /// Runs the shortcut that `event` presses, if one is registered.
    func press(_ event: NSEvent) -> Bool {
        let modifiers: [(NSEvent.ModifierFlags, Int)] = [
            (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey),
        ]
        let pressed = modifiers.filter { event.modifierFlags.contains($0.0) }.reduce(0) { $0 | $1.1 }
        let match = combos.first {
            $0.value.keyCode == UInt32(event.keyCode) && $0.value.carbonModifiers == UInt32(pressed)
        }
        guard let match else { return false }
        if event.type == .keyDown { fire(match.key) }
        return true
    }
}
#endif
