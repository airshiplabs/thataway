import AppKit
import Carbon.HIToolbox
import WieldCore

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
    private var chords: [UInt32: KeyChord] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false

    func register(_ combo: KeyCombo, action: @escaping () -> Void) throws -> Token {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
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
        chords[id] = Self.chord(of: combo)
        return Token(id: id)
    }

    func unregister(_ token: Token) {
        if let reference = references.removeValue(forKey: token.id) {
            UnregisterEventHotKey(reference)
        }
        actions[token.id] = nil
        chords[token.id] = nil
    }

    /// The chord of every registered hotkey. A key step that equals one would fire Wield's own
    /// action, so the gate refuses it.
    var heldChords: Set<KeyChord> { Set(chords.values) }

    private static func chord(of combo: KeyCombo) -> KeyChord {
        let carbon = Int(combo.carbonModifiers)
        let pairs: [(Int, ActionKey.Modifier)] = [(controlKey, .control), (optionKey, .option), (shiftKey, .shift), (cmdKey, .command)]
        return KeyChord(keyCode: UInt16(combo.keyCode), modifiers: Set(pairs.filter { carbon & $0.0 != 0 }.map(\.1)))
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
