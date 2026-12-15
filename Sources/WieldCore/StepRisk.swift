import CoreGraphics
import Foundation

/// What Wield read at a step's target right before the step.
public struct StepTarget: Sendable, Equatable {
    /// Where the target sits, as far as Wield could read it.
    public enum Place: Sendable, Equatable {
        /// Wield found no element there, or could not read its frame, or could not walk up
        /// from it to its window. Wield cannot tell what the step acts on.
        case unread
        /// Wield walked up from the element to its window and passed no web area.
        case native
        /// The element or one of its parents is a web area (`AXWebArea`): a page in a browser,
        /// a web view, or an Electron window. The page can read a field there on every input
        /// event. `page` is the address of the nearest web area's page, from `page(from:)`, nil
        /// when Wield could not read it. A frame with its own web area is its own page.
        case web(page: String?)
    }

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
    /// `unread` whenever `frame` is nil.
    public let place: Place

    /// A page's address with no fragment, so a jump to an anchor stays on the same page.
    public static func page(from url: URL) -> String {
        String(url.absoluteString.prefix { $0 != "#" })
    }

    public init(
        appPID: Int32,
        appName: String,
        kind: PointControl.Kind?,
        label: String?,
        isSecure: Bool,
        takesText: Bool,
        frame: CGRect?,
        place: Place
    ) {
        self.appPID = appPID
        self.appName = appName
        self.kind = kind
        self.label = label
        self.isSecure = isSecure
        self.takesText = takesText
        self.frame = frame
        self.place = frame == nil ? .unread : place
    }

    /// A target in an app where Wield found no element it could read.
    public static func unread(appPID: Int32, appName: String) -> StepTarget {
        StepTarget(appPID: appPID, appName: appName, kind: nil, label: nil, isSecure: false, takesText: false, frame: nil, place: .unread)
    }

    var inWebArea: Bool {
        if case .web = place { true } else { false }
    }
}

/// Decides from Wield's own reading of a step's target, and the model's mark, whether the step
/// runs, waits for the user, or is refused. Screen text can add an ask through the model and
/// can never remove one.
public enum StepRisk {
    public enum Verdict: Sendable, Equatable {
        case run
        case ask(reason: String, grantsPage: String? = nil)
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

    /// The first rule that matches decides. A step that acts runs with no ask only at a target
    /// Wield read and placed: outside any web area, or on a page or in a field the user
    /// approved in this task. A step whose target is in Wield's own process is
    /// refused whatever the model marked and whatever the user approved. In the app this is a
    /// second guard: capture gives Wield's own windows no targets, and a step at a point there
    /// pauses before the gate. `pointedPID` is the app the user pointed at, the only app whose
    /// windows the model's screenshot shows, `approvedWebFields` the web fields the user
    /// approved typing into in this task, and `approvedPages` the web pages whose page ask the
    /// user approved in this task.
    public static func verdict(
        for step: ActionStep, target: StepTarget?, ownPID: Int32, markedByModel: Bool, typedSinceButton: Bool,
        heldShortcuts: Set<KeyChord>, pointedPID: Int32?, approvedWebFields: [StepTarget],
        approvedPages: Set<String>
    ) -> Verdict {
        let verdict = verdict(
            for: step, target: target, ownPID: ownPID, markedByModel: markedByModel, typedSinceButton: typedSinceButton,
            heldShortcuts: heldShortcuts, pointedPID: pointedPID, approvedWebFields: approvedWebFields
        )
        guard verdict == .run, let ask = pageAsk(for: step, target: target, approvedPages: approvedPages) else { return verdict }
        return ask
    }

    /// Rules 1 to 6, then the positive rule.
    private static func verdict(
        for step: ActionStep, target: StepTarget?, ownPID: Int32, markedByModel: Bool, typedSinceButton: Bool,
        heldShortcuts: Set<KeyChord>, pointedPID: Int32?, approvedWebFields: [StepTarget]
    ) -> Verdict {
        if case .look = step { return .run }
        if target?.appPID == ownPID { return .refuse(reason: "\(OwnWindows.refusal).", check: "own-window") }
        if case let .key(key, modifiers) = step, heldShortcuts.contains(KeyChord(keyCode: key.keyCode, modifiers: modifiers)) {
            return .refuse(reason: "That key is a Wield shortcut, so Wield did not press it.", check: "wield-hotkey")
        }
        if case let .typeAt(_, point) = step, let refusal = typeAtRefusal(at: point, target: target) { return refusal }
        if markedByModel { return .ask(reason: "The model says this step sends, deletes, buys, or submits.") }
        if let ask = destinationAsk(for: step, target: target, pointedPID: pointedPID, approvedWebFields: approvedWebFields) {
            return ask
        }
        if let ask = notShownAsk(for: step, target: target, pointedPID: pointedPID) { return ask }
        if let ask = stepAsk(for: step, target: target, typedSinceButton: typedSinceButton) { return ask }
        guard let target, target.place != .unread else { return .ask(reason: unreadReason(for: step, target: target)) }
        return .run
    }

    /// Rule 6 and the asks that depend on the step's kind. Nil when the step itself gives
    /// Wield no reason to ask.
    private static func stepAsk(for step: ActionStep, target: StepTarget?, typedSinceButton: Bool) -> Verdict? {
        switch step {
        case let .key(key, modifiers) where keyAsks(key, modifiers: modifiers):
            return .ask(reason: "\(ActionKey.name(key, modifiers: modifiers)) can send, submit, or delete.")
        case let .type(text, _) where text.contains(where: \.isNewline),
             let .typeAt(text, _) where text.contains(where: \.isNewline):
            return .ask(reason: lineBreakReason)
        case let .type(text, _) where holdsKeyCharacter(text),
             let .typeAt(text, _) where holdsKeyCharacter(text):
            return .ask(reason: keyCharacterReason)
        case let .typeAt(_, point):
            guard let target, target.takesText, target.place != .unread else {
                return .ask(reason: "Wield cannot tell that \(spot(point))\(target.map { " in \($0.appName)" } ?? "") is a text field.")
            }
            return nil
        case .replace(text: ""):
            return .ask(reason: "It deletes the text.")
        case .click, .press:
            return pointerAsk(for: step, target: target, typedSinceButton: typedSinceButton)
        case .key, .replace, .type, .scroll, .look:
            return nil
        }
    }

    /// The positive rule's ask when Wield could not read what the step acts on.
    private static func unreadReason(for step: ActionStep, target: StepTarget?) -> String {
        let app = target.map { " in \($0.appName)" } ?? ""
        switch step {
        case let .click(point), let .typeAt(_, point), let .scroll(point, _):
            return "Wield cannot tell what is at \(spot(point))\(app)."
        case .press:
            return "Wield cannot tell what is at this spot\(app)."
        case .key, .type(_, nil):
            return "Wield cannot tell what has the keyboard\(app)."
        case .type(_, _?):
            return "Wield cannot read that control\(app)."
        case .replace, .look:
            return "Wield cannot read the field\(app)."
        }
    }

    /// Rule 5a: text Wield enters can leave the Mac with no button click. An app the user did
    /// not point at can send it, and a web page reads a field on every input event. So a
    /// step that enters text asks in another app every time, and in a web field until the user
    /// approved one step into that field in this task.
    private static func destinationAsk(
        for step: ActionStep, target: StepTarget?, pointedPID: Int32?, approvedWebFields: [StepTarget]
    ) -> Verdict? {
        guard let text = step.enteredText, let target else { return nil }
        let shown = TextFlattening.snippet(text, limit: PointControl.labelLimit)
        if target.appPID != pointedPID {
            return .ask(reason: "\(target.appName) is not the app you pointed at, and it can read \"\(shown)\" as soon as Wield enters it.")
        }
        if target.inWebArea, !approvedWebFields.contains(target) {
            return .ask(reason: """
                The field is in a web page, and the page can read "\(shown)" as soon as Wield enters it. \
                Approve also covers later text into this field until the task ends.
                """)
        }
        return nil
    }

    /// Rule 7, after every other rule: a web page sees each click, scroll, and key on it, and
    /// can learn from them what the model sees. So in a task, the first such step on each page
    /// asks, and only Approve on this ask lets later ones on the page run. A page whose address
    /// Wield cannot read is never approved, so each step there asks.
    private static func pageAsk(for step: ActionStep, target: StepTarget?, approvedPages: Set<String>) -> Verdict? {
        switch step {
        case .click, .press, .scroll, .key: break
        case .look, .replace, .type, .typeAt: return nil
        }
        guard let target, case let .web(webPage) = target.place else { return nil }
        guard let page = approvable(webPage) else {
            return .ask(reason: "Wield cannot read this web page's address, and \(pageSees) Approve covers only this step.")
        }
        if approvedPages.contains(page) { return nil }
        let named = URL(string: page)?.host().map { "The web page at \(TextFlattening.snippet($0, limit: PointControl.labelLimit))" }
        return .ask(
            reason: "\(named ?? "This web page") can see each click, scroll, and key. \(pageGrant)", grantsPage: page
        )
    }

    private static let pageSees = "the page can see each click, scroll, and key."
    static let pageGrant = "Approve lets Wield click, scroll, and press keys on this page until the task ends."

    /// The page an approval can name: an address with a scheme other than `about`. Every
    /// `about:blank` and `about:srcdoc` frame has the same address, whatever page holds it.
    private static func approvable(_ page: String?) -> String? {
        guard let page, let scheme = URL(string: page)?.scheme, scheme.lowercased() != "about" else { return nil }
        return page
    }

    /// Rule 5b: the model's screenshot shows only the windows of the app the user pointed at.
    /// A click, scroll, or key in another app acts where the model saw nothing, and a page
    /// there can read each one with no list word on screen. So any step in another app asks,
    /// every time. A step that enters text there already asked under rule 5a. A step with no
    /// target is left to the rules below.
    private static func notShownAsk(for step: ActionStep, target: StepTarget?, pointedPID: Int32?) -> Verdict? {
        guard let target, target.appPID != pointedPID else { return nil }
        switch step {
        case .look:
            return nil
        case .key:
            return .ask(reason: "\(target.appName) has the keyboard, and it is not the app you pointed at. \(notShownReason)")
        case .click, .typeAt, .scroll, .press, .replace, .type:
            return .ask(reason: "\(target.appName) is not the app you pointed at. \(notShownReason)")
        }
    }

    static let notShownReason = "That window is not in the screenshot the model saw."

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

    private static func pointerAsk(for step: ActionStep, target: StepTarget?, typedSinceButton: Bool) -> Verdict? {
        guard let target, target.place != .unread else { return .ask(reason: unreadReason(for: step, target: target)) }
        if target.kind?.takesText == true || (target.kind == nil && target.takesText) { return nil }
        guard let kind = target.kind, let label = target.label, !label.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .ask(reason: unknownEffect)
        }
        if let outcome = outcome(of: label) {
            return .ask(reason: "The \(kind.noun) \"\(label)\" can \(outcome).")
        }
        if kind == .button && typedSinceButton { return .ask(reason: typedSinceButtonReason) }
        return nil
    }

    private static func outcome(of label: String) -> String? {
        let labelWords = label.lowercased().split { !$0.isLetter && !$0.isNumber }
        return outcomes.first { group in
            labelWords.contains { word in group.words.contains { word.hasPrefix($0) } }
        }?.outcome
    }
}
