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
    /// The label the card names: the first of `labels`, as the scan reads it.
    public let label: String?
    /// Every label source Wield read, in order, none of them blank: for a control that takes no
    /// text, its value, title, description, and first child text. The gate judges each one.
    public let labels: [String]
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
        labels: [String]? = nil,
        isSecure: Bool,
        takesText: Bool,
        frame: CGRect?,
        place: Place
    ) {
        self.appPID = appPID
        self.appName = appName
        self.kind = kind
        self.label = label
        self.labels = (labels ?? [label].compactMap { $0 }).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.isSecure = isSecure
        self.takesText = takesText
        self.frame = frame
        self.place = frame == nil ? .unread : place
    }

    /// A target in an app where Wield found no element it could read.
    public static func unread(appPID: Int32, appName: String) -> StepTarget {
        StepTarget(appPID: appPID, appName: appName, kind: nil, label: nil, isSecure: false, takesText: false, frame: nil, place: .unread)
    }

    /// True when `second`, read after the pointer arrived, is this target. A hover style can
    /// move or resize an element's box, so when `sameElement` says the point still hits the
    /// element read first, the frame may differ. Every other field must be equal.
    public func matchesAfterPointerArrived(_ second: StepTarget, sameElement: Bool) -> Bool {
        if self == second { return true }
        guard sameElement, (frame == nil) == (second.frame == nil) else { return false }
        return appPID == second.appPID && appName == second.appName && kind == second.kind && label == second.label
            && labels == second.labels && isSecure == second.isSecure && takesText == second.takesText && place == second.place
    }

    /// True when `focused`, the field that has the keyboard after a typeAt's click, is this
    /// field, the one the gate judged: the same element, or a read of it equal in every field.
    /// Another text field at the point, such as one a page script focused on the click, is not.
    public func isJudgedField(_ focused: StepTarget?, sameElement: Bool) -> Bool {
        sameElement || focused == self
    }

    /// True when a typeAt at `point`, whose target the gate read as this, may type into
    /// `focused`, the field that has the keyboard after its click. A target that takes text
    /// keeps `isJudgedField`. A target that does not reached the click only through Approve on
    /// the ask that Wield cannot tell the point is a text field, so the click can open a field
    /// there: `focused` must hold the point, be in the same app and place, take text, and not
    /// be a password field. In a web area the place is the page. A place Wield could not read,
    /// and a page that `StepRisk.approvable` cannot name, never match, since Wield cannot tell
    /// that the field is in the same one.
    public func typeAtMayType(into focused: StepTarget?, sameElement: Bool, at point: CGPoint) -> Bool {
        if takesText { return isJudgedField(focused, sameElement: sameElement) }
        guard let focused, focused.takesText, !focused.isSecure, focused.frame?.contains(point) == true else { return false }
        if place == .unread { return false }
        if case let .web(page) = place, StepRisk.approvable(page) == nil { return false }
        return focused.appPID == appPID && focused.place == place
    }

    /// Why `found`, read at this pressed control's centre, does not show this control, or nil
    /// when it does. A press that falls back to a click posts only where it does. The read must
    /// have found the scanned control itself, `sameControl`, so a control nested at the centre
    /// stops the click whatever it reads as. Every field but the frame must equal this one's.
    /// With the pointer at `pointerAt`, the frame must also keep that centre.
    public func pressMismatch(_ found: StepTarget?, sameControl: Bool, pointerAt centre: CGPoint?) -> String? {
        guard sameControl else { return "control" }
        guard let found, matchesAfterPointerArrived(found, sameElement: true) else { return "fields" }
        guard let centre else { return nil }
        return found.frame.map { CGPoint(x: $0.midX, y: $0.midY) } == centre ? nil : "centre"
    }

    /// The field an approval of text into it names: a web target on a page whose address can
    /// name the page. A `replace`, a `type`, and a `typeAt` into one field give the same field.
    public var webField: WebField? {
        guard case let .web(page) = place, let page = StepRisk.approvable(page), let frame else { return nil }
        return WebField(appPID: appPID, page: page, frame: frame, kind: kind, label: label)
    }
}

/// A web field the user approved text into in a task: its app, page, frame, kind, and label.
public struct WebField: Sendable, Equatable {
    public let appPID: Int32
    public let page: String
    public let frame: CGRect
    public let kind: PointControl.Kind?
    public let label: String?
}

/// Decides from Wield's own reading of a step's target, and the model's mark, whether the step
/// runs, waits for the user, or is refused. Screen text can add an ask through the model and
/// can never remove one.
public enum StepRisk {
    public enum Verdict: Sendable, Equatable {
        case run
        /// `grants` is what Approve on this ask lets later steps in the task do with no ask.
        case ask(reason: String, grants: Grant? = nil)
        case refuse(reason: String, check: String)
    }

    /// What Approve on an ask covers for the rest of the task.
    public enum Grant: Sendable, Equatable {
        /// Clicks, scrolls, and keys on the page at this address.
        case page(String)
        /// Text into this web field.
        case field(WebField)

        var sentence: String {
            switch self {
            case .page: StepRisk.pageGrant
            case .field: StepRisk.fieldGrant
            }
        }
    }

    /// One of Wield's own reasons to ask, before it is shown.
    private struct Ask {
        let reason: String
        var grant: Grant?
    }

    /// One entry of the word list: a word, or a phrase of words in order. A label word matches
    /// an entry word when it starts with it, or, for a `whole` entry, when it is that word, so
    /// "Bid" asks and "Bidirectional" does not. `unlessNext` names the label words that, right
    /// after the entry, make it a harmless label: "Sign in" signs nothing. With `afterPrefix`,
    /// the label word where the match starts must start with "re" or "un", and the rest of it
    /// must match the entry word, so "Repost" and "Unsend" match, and "Reply" and "Unread" match
    /// nothing.
    private struct Entry {
        let parts: [Substring]
        let whole: Bool
        let unlessNext: Set<Substring>

        static func prefix(_ phrase: String) -> Entry {
            Entry(parts: phrase.split(separator: " "), whole: false, unlessNext: [])
        }

        static func word(_ word: String, unlessNext: Set<Substring> = []) -> Entry {
            Entry(parts: [Substring(word)], whole: true, unlessNext: unlessNext)
        }

        var text: String { parts.joined(separator: " ") }

        func matches(_ words: [Substring], at start: Int, afterPrefix: Bool) -> Bool {
            let end = start + parts.count
            guard end <= words.count else { return false }
            var labelWords = Array(words[start..<end])
            if afterPrefix {
                guard let first = labelWords.first, first.count > 2, first.hasPrefix("re") || first.hasPrefix("un") else { return false }
                labelWords[0] = first.dropFirst(2)
            }
            let partsMatch = zip(labelWords, parts).allSatisfy { word, part in whole ? word == part : word.hasPrefix(part) }
            return partsMatch && !(end < words.count && unlessNext.contains(words[end]))
        }
    }

    /// Apostrophes, Unicode format characters, and accents are dropped from a label first, so
    /// "Don't Save" reads as "dont save", a zero-width space cannot split "Send" in two, and a
    /// combining accent cannot hide it.
    private static let outcomes: [(outcome: String, entries: [Entry])] = [
        (
            "send or submit something",
            ["send", "submit", "post", "publish", "share", "merge", "upload"].map(Entry.prefix)
                + ["report", "forward", "tweet", "deploy", "promote"].map { .word($0) }
        ),
        ("delete something",
         ["delete", "remove", "trash", "erase", "discard", "clear", "empty", "dont save", "replace", "overwrite", "reset", "revert",
          "restore", "wipe", "destroy", "purge", "terminate", "roll back", "rollback"]
             .map(Entry.prefix)),
        ("buy or pay", ["buy", "purchase", "pay", "order", "checkout", "check out", "subscribe", "donate", "transfer"].map(Entry.prefix)),
        ("trade or move money", [.prefix("sell"), .prefix("withdraw"), .word("trade"), .word("bid")]),
        (
            "decide or sign something for you",
            [.prefix("approve"), .prefix("reject"), .prefix("decline"), .word("sign", unlessNext: ["in", "into", "out"])]
        ),
        ("book or reserve something", [.prefix("reserve"), .word("book")]),
        ("call someone or join something", [.word("call"), .word("join")]),
        ("change who can see or use something", [.word("public"), .prefix("make private"), .word("grant"), .prefix("invite"), .prefix("revoke")]),
        (
            "change your Mac or an account",
            [.prefix("unsubscribe"), .prefix("cancel subscription"), .prefix("shut down"), .prefix("restart"), .prefix("install"),
             .prefix("uninstall"), .prefix("log out"), .prefix("logout"),
             .prefix("log off"), .prefix("logoff"), .prefix("sign out"), .prefix("signout"), .word("disconnect"),
             .prefix("deactivate"), .prefix("close account"), .word("leave")]
        ),
    ]

    /// Words that agree to something without saying what. They name the outcome only when no
    /// word in `outcomes` does, so "Yes, delete it" can delete something.
    private static let confirmations: [(outcome: String, entries: [Entry])] = [
        ("confirm something", ["confirm", "ok", "yes", "allow", "accept", "agree", "proceed", "execute", "finalize"].map(Entry.prefix)),
    ]

    /// The words and phrases that make a labeled control's click ask.
    public static let words: [String] = (outcomes + confirmations).flatMap { $0.entries.map(\.text) }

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
        for step: ActionStep, target: StepTarget?, ownPID: Int32, markedByModel: Bool, formChangedThisTask: Bool,
        heldShortcuts: Set<KeyChord>, pointedPID: Int32?, approvedWebFields: [WebField],
        approvedPages: Set<String>
    ) -> Verdict {
        if case .look = step { return .run }
        if target?.appPID == ownPID { return .refuse(reason: "\(OwnWindows.refusal).", check: "own-window") }
        if case let .key(key, modifiers) = step, heldShortcuts.contains(KeyChord(keyCode: key.keyCode, modifiers: modifiers)) {
            return .refuse(reason: "That key is a Wield shortcut, so Wield did not press it.", check: "wield-hotkey")
        }
        if case let .typeAt(_, point) = step, let refusal = typeAtRefusal(at: point, target: target) { return refusal }
        let asks = [
            otherAppTextAsk(for: step, target: target, pointedPID: pointedPID),
            notShownAsk(for: step, target: target, pointedPID: pointedPID),
            stepAsk(for: step, target: target, formChangedThisTask: formChangedThisTask),
            placeAsk(for: step, target: target, approvedWebFields: approvedWebFields, approvedPages: approvedPages),
        ].compactMap { $0 }
        // Only the last rule's asks grant, so an ask that grants is Wield's one reason, and
        // Approve never covers a reason the card did not show. A model mark always asks and
        // grants nothing, and Wield's own reason, when it has one, says what the step does.
        guard let first = asks.first else { return markedByModel ? .ask(reason: markedReason) : .run }
        return shown(first, granting: !markedByModel)
    }

    static let markedReason = "The model says this step sends, deletes, buys, or submits."

    /// The ask as the card shows it: with the sentence that says what Approve covers.
    private static func shown(_ ask: Ask, granting: Bool) -> Verdict {
        guard let grant = ask.grant else { return .ask(reason: ask.reason) }
        guard granting else { return .ask(reason: "\(ask.reason) \(onlyThisStep)") }
        return .ask(reason: "\(ask.reason) \(grant.sentence)", grants: grant)
    }

    static let onlyThisStep = "Approve covers only this step."

    /// Rule 6 and the asks that depend on the step's kind. Nil when the step itself gives
    /// Wield no reason to ask.
    private static func stepAsk(for step: ActionStep, target: StepTarget?, formChangedThisTask: Bool) -> Ask? {
        switch step {
        case let .key(key, modifiers) where keyAsks(key, modifiers: modifiers):
            return Ask(reason: "\(ActionKey.name(key, modifiers: modifiers)) can send, submit, or delete.")
        case let .type(text, _) where text.contains(where: \.isNewline),
             let .typeAt(text, _) where text.contains(where: \.isNewline):
            return Ask(reason: lineBreakReason)
        case let .type(text, _) where holdsKeyCharacter(text),
             let .typeAt(text, _) where holdsKeyCharacter(text):
            return Ask(reason: keyCharacterReason)
        case let .typeAt(_, point):
            guard let target, target.takesText, target.place != .unread else {
                return Ask(reason: "Wield cannot tell that \(spot(point))\(target.map { " in \($0.appName)" } ?? "") is a text field.")
            }
            return nil
        case .replace(text: ""):
            return Ask(reason: "It deletes the text.")
        case .click, .press:
            return pointerAsk(for: step, target: target, formChangedThisTask: formChangedThisTask)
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
    /// not point at can send it, so a step that enters text there asks every time.
    private static func otherAppTextAsk(for step: ActionStep, target: StepTarget?, pointedPID: Int32?) -> Ask? {
        guard let text = step.enteredText, let target, target.appPID != pointedPID else { return nil }
        return Ask(reason: "\(target.appName) is not the app you pointed at, and it can read \"\(shown(text))\" as soon as Wield enters it.")
    }

    /// The positive rule, after every other rule: a step that acts runs only at a target Wield
    /// read and placed, outside any web area or on a page or in a field the user approved.
    private static func placeAsk(
        for step: ActionStep, target: StepTarget?, approvedWebFields: [WebField], approvedPages: Set<String>
    ) -> Ask? {
        guard let target, target.place != .unread else { return Ask(reason: unreadReason(for: step, target: target)) }
        guard case let .web(page) = target.place else { return nil }
        switch step {
        case .look: return nil
        case .click, .press, .scroll, .key: return pageAsk(page: page, approvedPages: approvedPages)
        case let .replace(text), let .type(text, _), let .typeAt(text, _): return fieldAsk(text: text, target: target, approvedWebFields: approvedWebFields)
        }
    }

    /// Rule 5a for web fields: a web page reads a field on every input event, so the first
    /// step in a task that enters text into a web field asks. Only Approve on this ask lets
    /// later text into that field run. A field on a page whose address Wield cannot name is
    /// never approved.
    private static func fieldAsk(text: String, target: StepTarget, approvedWebFields: [WebField]) -> Ask? {
        let reason = "The field is in a web page, and the page can read \"\(shown(text))\" as soon as Wield enters it."
        guard let field = target.webField else { return Ask(reason: "\(reason) \(onlyThisStep)") }
        if approvedWebFields.contains(field) { return nil }
        return Ask(reason: reason, grant: .field(field))
    }

    static let fieldGrant = "Approve also covers later text into this field until the task ends."

    private static func shown(_ text: String) -> String {
        TextFlattening.snippet(text, limit: PointControl.labelLimit)
    }

    /// Rule 7: a web page sees each click, scroll, and key on it, and can learn from them what
    /// the model sees. So in a task, the first such step on each page asks, and only Approve
    /// on this ask lets later ones on the page run. A page whose address Wield cannot read is
    /// never approved, so each step there asks.
    private static func pageAsk(page: String?, approvedPages: Set<String>) -> Ask? {
        guard let page = approvable(page) else {
            return Ask(reason: "Wield cannot read this web page's address, and \(pageSees) \(onlyThisStep)")
        }
        if approvedPages.contains(page) { return nil }
        let named = URL(string: page)?.host().map { "The web page at \(shownHost($0))" }
        return Ask(reason: "\(named ?? "This web page") can see each click, scroll, and key.", grant: .page(page))
    }

    /// A host cut to `PointControl.labelLimit` characters from its start, because its end names
    /// the site that owns it: "accounts.google.com.example" belongs to example.
    static func shownHost(_ host: String) -> String {
        guard host.count > PointControl.labelLimit else { return host }
        return "\u{2026}" + host.suffix(PointControl.labelLimit - 1)
    }

    private static let pageSees = "the page can see each click, scroll, and key."
    static let pageGrant = "Approve lets Wield click, scroll, and press keys on this page until the task ends."

    /// The page an approval can name: an address with a scheme other than `about`. Every
    /// `about:blank` and `about:srcdoc` frame has the same address, whatever page holds it.
    static func approvable(_ page: String?) -> String? {
        guard let page, let scheme = URL(string: page)?.scheme, scheme.lowercased() != "about" else { return nil }
        return page
    }

    /// Rule 5b: the model's screenshot shows only the windows of the app the user pointed at.
    /// A click, scroll, or key in another app acts where the model saw nothing, and a page
    /// there can read each one with no list word on screen. So any step in another app asks,
    /// every time. A step that enters text there already asked under rule 5a. A step with no
    /// target is left to the rules below.
    private static func notShownAsk(for step: ActionStep, target: StepTarget?, pointedPID: Int32?) -> Ask? {
        guard let target, target.appPID != pointedPID else { return nil }
        switch step {
        case .look:
            return nil
        case .key:
            return Ask(reason: "\(target.appName) has the keyboard, and it is not the app you pointed at. \(notShownReason)")
        case .click, .typeAt, .scroll, .press, .replace, .type:
            return Ask(reason: "\(target.appName) is not the app you pointed at. \(notShownReason)")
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

    /// Judges every label source Wield read, and names in the ask the source that decided it.
    private static func pointerAsk(for step: ActionStep, target: StepTarget?, formChangedThisTask: Bool) -> Ask? {
        guard let target, target.place != .unread else { return Ask(reason: unreadReason(for: step, target: target)) }
        if target.kind?.takesText == true || (target.kind == nil && target.takesText) { return nil }
        guard let kind = target.kind, let first = target.labels.first else { return Ask(reason: unknownEffect) }
        func shown(_ label: String) -> String { TextFlattening.snippet(label, limit: PointControl.labelLimit) }
        for label in target.labels {
            if let outcome = outcome(of: label) { return Ask(reason: "The \(kind.noun) \"\(shown(label))\" can \(outcome).") }
        }
        // The list holds English words only, so it cannot judge a label in another language,
        // or a label that spells a listed word with a letter from another alphabet.
        if let foreign = target.labels.first(where: { $0.contains { $0.isLetter && !$0.isASCII } }) {
            return Ask(reason: "The label of the \(kind.noun) \"\(shown(foreign))\" has letters outside English, so Wield cannot tell what it does.")
        }
        // A label of symbols only, such as an arrow or a bin, holds no word the list can judge.
        if !target.labels.contains(where: { $0.contains { $0.isLetter || $0.isNumber } }) {
            return Ask(reason: "The label of the \(kind.noun) \"\(shown(first))\" has no letter or digit, so Wield cannot tell what it does.")
        }
        if (kind == .button || kind == .link) && formChangedThisTask {
            return Ask(reason: "An earlier step in this task can change a form, so clicking this \(kind.noun) can submit it.")
        }
        return nil
    }

    private static func outcome(of label: String) -> String? {
        var kept = String.UnicodeScalarView()
        // Decomposed first, so an accent written as one letter is dropped too.
        kept.append(contentsOf: label.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .nonspacingMark
        })
        let labelWords = String(kept).lowercased().filter { $0 != "'" && $0 != "\u{2019}" }.split { !$0.isLetter && !$0.isNumber }
        // The first listed word in the label names the outcome, so "Delete post" can delete and
        // "Upload replacement" can send. A word as written wins over one read after a prefix, so
        // "Unsubscribe" is the entry "unsubscribe", not "subscribe" after "un".
        func firstOutcome(in groups: [(outcome: String, entries: [Entry])]) -> String? {
            for start in labelWords.indices {
                for afterPrefix in [false, true] {
                    if let group = groups.first(where: { group in
                        group.entries.contains { $0.matches(labelWords, at: start, afterPrefix: afterPrefix) }
                    }) { return group.outcome }
                }
            }
            return nil
        }
        return firstOutcome(in: outcomes) ?? firstOutcome(in: confirmations)
    }
}
