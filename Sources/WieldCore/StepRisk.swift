import CoreGraphics
import Foundation

/// What Wield read at a step's target right before the step.
public struct StepTarget: Sendable, Equatable {
    public let appPID: Int32
    public let appName: String
    /// The nearest kind Wield knows within 3 parents of the element, nil for none.
    public let kind: PointControl.Kind?
    public let label: String?
    public let isSecure: Bool
    /// The element or one of its 3 nearest parents is editable and holds a string value or
    /// a selection.
    public let takesText: Bool
    /// The control's frame when `kind` is set, else the hit element's. Nil with no element.
    public let frame: CGRect?

    public init(
        appPID: Int32,
        appName: String,
        kind: PointControl.Kind?,
        label: String?,
        isSecure: Bool,
        takesText: Bool,
        frame: CGRect?
    ) {
        self.appPID = appPID
        self.appName = appName
        self.kind = kind
        self.label = label
        self.isSecure = isSecure
        self.takesText = takesText
        self.frame = frame
    }
}

/// Decides from Wield's own reading of a step's target, and the model's mark, whether the step
/// runs, waits for the user, or is refused. Screen text can add an ask through the model and
/// can never remove one.
public enum StepRisk {
    public enum Verdict: Sendable, Equatable {
        case run
        case ask(reason: String)
        case refuse(reason: String, check: String)
    }

    private static let outcomes: [(outcome: String, words: [String])] = [
        ("send or submit something", ["send", "submit", "post", "publish", "share"]),
        ("delete something", ["delete", "remove", "trash", "erase", "discard", "clear", "empty"]),
        ("buy or pay", ["buy", "purchase", "pay", "order", "checkout", "subscribe", "donate", "transfer"]),
        ("confirm something", ["confirm", "ok", "yes", "allow", "accept", "agree"]),
    ]

    /// The words that make a labeled control's click ask, when a word of its label starts with one.
    public static let words: [String] = outcomes.flatMap(\.words)

    static let typedSinceButtonReason = "It clicks a button after Wield typed, which can submit a form."
    static let unknownEffect = "Wield cannot tell what this does."

    /// The first rule that matches decides. A step whose target is in Wield's own process is
    /// refused whatever the model marked and whatever the user approved. In the app this is a
    /// second guard: capture gives Wield's own windows no targets, and a step at a point there
    /// pauses before the gate.
    public static func verdict(
        for step: ActionStep, target: StepTarget?, ownPID: Int32, markedByModel: Bool, typedSinceButton: Bool,
        heldShortcuts: Set<KeyChord>
    ) -> Verdict {
        if case .look = step { return .run }
        if target?.appPID == ownPID { return .refuse(reason: "\(OwnWindows.refusal).", check: "own-window") }
        if case let .key(key, modifiers) = step, heldShortcuts.contains(KeyChord(keyCode: key.keyCode, modifiers: modifiers)) {
            return .refuse(reason: "That key is a Wield shortcut, so Wield did not press it.", check: "wield-hotkey")
        }
        if case let .typeAt(_, point) = step, let refusal = typeAtRefusal(at: point, target: target) { return refusal }
        if markedByModel { return .ask(reason: "The model says this step sends, deletes, buys, or submits.") }
        switch step {
        case let .key(key, modifiers) where keyAsks(key, modifiers: modifiers):
            return .ask(reason: "\(ActionKey.name(key, modifiers: modifiers)) can send, submit, or delete.")
        case .key:
            return .run
        case let .type(text, _) where text.contains(where: \.isNewline),
             let .typeAt(text, _) where text.contains(where: \.isNewline):
            return .ask(reason: lineBreakReason)
        case let .type(text, _) where holdsKeyCharacter(text),
             let .typeAt(text, _) where holdsKeyCharacter(text):
            return .ask(reason: keyCharacterReason)
        case let .typeAt(_, point):
            guard let target, target.takesText else {
                return .ask(reason: "Wield cannot tell that \(spot(point))\(target.map { " in \($0.appName)" } ?? "") is a text field.")
            }
            return .run
        case .replace(text: ""):
            return .ask(reason: "It deletes the text.")
        case .replace, .type, .look:
            return .run
        case let .click(point):
            return pointerVerdict(at: point, target: target, typedSinceButton: typedSinceButton)
        case .press:
            return pointerVerdict(at: nil, target: target, typedSinceButton: typedSinceButton)
        case .scroll:
            return .run
        }
    }

    /// Rule 6: a key that can send, submit, or delete, or any chord with command, option, or control.
    private static func keyAsks(_ key: ActionKey, modifiers: Set<ActionKey.Modifier>) -> Bool {
        [.return, .delete, .forwardDelete, .space].contains(key) || !modifiers.isSubset(of: [.shift])
    }

    static let lineBreakReason = "The text ends a line, which can send or submit."
    static let keyCharacterReason = "The text holds a control character, which can act as a key such as Return or Delete."

    /// AppKit's private-use range for function keys, such as U+F728 forward delete.
    private static let functionKeyCharacters: ClosedRange<UInt32> = 0xF700...0xF8FF

    /// A typed character reaches the app as a key event, and AppKit's key bindings turn control
    /// characters such as U+0003 into Return and U+0008 into Delete, and function-key characters
    /// into their keys.
    private static func holdsKeyCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.properties.generalCategory == .control || functionKeyCharacters.contains(scalar.value)
        }
    }

    /// Rules 3 and 4: a typeAt that cannot reach a text field is refused before its click.
    private static func typeAtRefusal(at point: CGPoint, target: StepTarget?) -> Verdict? {
        guard let target else {
            return .refuse(reason: "Wield found no window at \(spot(point)), so Wield did not type there.", check: "no-window")
        }
        if target.isSecure { return .refuse(reason: "Wield does not type into password fields.", check: "secure-field") }
        if let kind = target.kind, !kind.takesText {
            let label = TextFlattening.snippet(target.label ?? "", limit: PointControl.labelLimit)
            return .refuse(
                reason: "\(spot(point)) in \(target.appName) is the \(kind.noun) \"\(label)\", not a text field, so Wield did not type there.",
                check: "not-a-field"
            )
        }
        return nil
    }

    /// A point as the card and the asks name it, in whole screen points.
    public static func spot(_ point: CGPoint) -> String {
        "\(Int(point.x.rounded())), \(Int(point.y.rounded()))"
    }

    private static func pointerVerdict(at point: CGPoint?, target: StepTarget?, typedSinceButton: Bool) -> Verdict {
        let place = point.map(spot) ?? "this spot"
        guard let target else { return .ask(reason: "Wield cannot tell what is at \(place).") }
        guard target.frame != nil else { return .ask(reason: "Wield cannot tell what is at \(place) in \(target.appName).") }
        if target.kind?.takesText == true || (target.kind == nil && target.takesText) { return .run }
        guard let kind = target.kind, let label = target.label, !label.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .ask(reason: unknownEffect)
        }
        if let outcome = outcome(of: label) {
            return .ask(reason: "The \(kind.noun) \"\(label)\" can \(outcome).")
        }
        if kind == .button && typedSinceButton { return .ask(reason: typedSinceButtonReason) }
        return .run
    }

    private static func outcome(of label: String) -> String? {
        let labelWords = label.lowercased().split { !$0.isLetter && !$0.isNumber }
        return outcomes.first { group in
            labelWords.contains { word in group.words.contains { word.hasPrefix($0) } }
        }?.outcome
    }
}
