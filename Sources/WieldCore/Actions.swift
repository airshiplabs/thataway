import Foundation

public struct PointControl: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case button
        case link
        case checkBox
        case radioButton
        case popUpButton
        case menuButton
        case textField
        case textArea
        case comboBox

        /// The word the card uses for this kind. No two kinds share one.
        public var noun: String {
            switch self {
            case .button: "button"
            case .link: "link"
            case .checkBox: "checkbox"
            case .radioButton: "radio button"
            case .popUpButton: "pop-up button"
            case .menuButton: "menu button"
            case .textField: "text field"
            case .textArea: "text area"
            case .comboBox: "combo box"
            }
        }

        /// The group of the kind for `ActionScope.canTarget`.
        public var takesText: Bool {
            switch self {
            case .textField, .textArea, .comboBox: true
            case .button, .link, .checkBox, .radioButton, .popUpButton, .menuButton: false
            }
        }
    }

    /// The longest label the card shows. A longer scanned label keeps its first 47 characters.
    public static let labelLimit = 48

    public var id: Int
    public var kind: Kind
    public var label: String?

    public init(id: Int, kind: Kind, label: String?) {
        self.id = id
        self.kind = kind
        self.label = label
    }
}

public enum EditableText: Sendable, Equatable {
    case readOnly
    case replaceable
    case tooLong
}

public enum ActionScope: Sendable, Equatable {
    case unavailable(reason: String)
    case element(text: EditableText, controls: [PointControl], listCut: Bool)

    public static let nothingToActOn = ActionScope.unavailable(reason: "Wield found nothing here that it can act on")
    /// The user pointed at a Wield window, such as Settings. It gets no edit target and no controls.
    public static let ownWindow = ActionScope.unavailable(reason: OwnWindows.refusal)

    /// True when a step may use the control: the scan did not cut the list, the control has a
    /// label, and no other control in its group has the same label. Each kind has its own noun
    /// and one group, so a true result means no other control gets the same card line.
    public func canTarget(control id: Int) -> Bool {
        guard
            case let .element(_, controls, listCut) = self, !listCut,
            let control = controls.first(where: { $0.id == id }),
            let label = control.label
        else { return false }
        return !controls.contains { other in
            other.id != id && other.label == label && other.kind.takesText == control.kind.takesText
        }
    }
}

public enum ActionStep: Sendable, Equatable {
    case replace(text: String)
    case press(control: Int)
    case type(text: String, control: Int?)
    /// A real click at a global top-left screen point.
    case click(at: CGPoint)
    /// Posts nothing. The loop takes a new screenshot after the batch.
    case look
    /// A real click at a global top-left screen point, then the text as key events once the
    /// field there has the keyboard.
    case typeAt(text: String, at: CGPoint)
    /// One key press, with modifiers held, into the app that has the keyboard.
    case key(ActionKey, modifiers: Set<ActionKey.Modifier>)
    /// A line-unit scroll at a global top-left screen point. Positive lines scroll down.
    case scroll(at: CGPoint, lines: Int)
}

/// The keys a step may press. Escape is left out: the run's Esc hotkey would stop the run.
public enum ActionKey: String, Sendable, CaseIterable {
    case `return`, tab, delete, forwardDelete, space, up, down, left, right, pageUp, pageDown, home, end

    public enum Modifier: String, Sendable, CaseIterable { case shift, command, option, control }

    /// The macOS virtual key code, the `kVK_` constant of Carbon's Events.h.
    public var keyCode: UInt16 {
        switch self {
        case .return: 36
        case .tab: 48
        case .delete: 51
        case .forwardDelete: 117
        case .space: 49
        case .up: 126
        case .down: 125
        case .left: 123
        case .right: 124
        case .pageUp: 116
        case .pageDown: 121
        case .home: 115
        case .end: 119
        }
    }

    /// The key as a card line and an ask name it, such as "Command-Return".
    public static func name(_ key: ActionKey, modifiers: Set<Modifier>) -> String {
        let held = [Modifier.control, .option, .shift, .command].filter(modifiers.contains).map { $0.rawValue.capitalized }
        return (held + [key.displayName]).joined(separator: "-")
    }

    private var displayName: String {
        switch self {
        case .return: "Return"
        case .tab: "Tab"
        case .delete: "Delete"
        case .forwardDelete: "Forward Delete"
        case .space: "Space"
        case .up: "Up Arrow"
        case .down: "Down Arrow"
        case .left: "Left Arrow"
        case .right: "Right Arrow"
        case .pageUp: "Page Up"
        case .pageDown: "Page Down"
        case .home: "Home"
        case .end: "End"
        }
    }
}

public struct KeyChord: Sendable, Hashable {
    public let keyCode: UInt16
    public let modifiers: Set<ActionKey.Modifier>

    public init(keyCode: UInt16, modifiers: Set<ActionKey.Modifier>) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public struct ActionPlan: Sendable, Equatable {
    public let steps: [ActionStep]
    /// The indexes of the steps the model marked `"consequential": true`.
    public let markedByModel: Set<Int>
    /// True for a reply with no list or an empty list: the model says the task is done.
    public let finishesTask: Bool

    public init(steps: [ActionStep], markedByModel: Set<Int>, finishesTask: Bool) {
        self.steps = steps
        self.markedByModel = markedByModel
        self.finishesTask = finishesTask
    }
}

public extension ActionStep {
    /// The text a `replace`, `type`, or `typeAt` puts into a field. Nil for any other step.
    var enteredText: String? {
        switch self {
        case let .replace(text), let .type(text, _), let .typeAt(text, _): text
        case .press, .click, .look, .key, .scroll: nil
        }
    }

    /// The card line for this step. `replacing` is the text that a `replace` writes over.
    /// `target` is what Wield read at a coordinate step's point, once it has read it.
    func wording(controls: [PointControl], appName: String, replacing: String?, target: StepTarget? = nil) -> String {
        switch self {
        case let .replace(text):
            let start = TextFlattening.snippet(replacing ?? "", limit: PointControl.labelLimit)
            return text.isEmpty ? "Delete \"\(start)\" in \(appName)." : "Replace \"\(start)\" in \(appName) with:"
        case let .press(id):
            return "Click \(Self.name(of: id, in: controls))."
        case let .type(_, id?):
            return "Add this text at the cursor in \(Self.name(of: id, in: controls)):"
        case .type(_, nil):
            return "Add this text at the cursor in the field with focus in \(appName):"
        case let .click(point):
            return "Click \(Self.place(point, target: target))."
        case .look:
            return "Look at the screen."
        case let .typeAt(_, point):
            let place = Self.place(point, target: target)
            return target?.kind != nil && target?.label != nil ? "Type this text into \(place):" : "Type this text \(place):"
        case let .key(key, modifiers):
            let keyName = ActionKey.name(key, modifiers: modifiers)
            return target.map { "Press \(keyName) in \($0.appName)." } ?? "Press \(keyName)."
        case let .scroll(point, lines):
            let count = abs(lines) == 1 ? "1 line" : "\(abs(lines)) lines"
            return "Scroll \(lines < 0 ? "up" : "down") \(count) \(Self.place(point, target: target))."
        }
    }

    private static func place(_ point: CGPoint, target: StepTarget?) -> String {
        guard let target else { return "at \(StepRisk.spot(point))" }
        guard let kind = target.kind, let label = target.label else { return "at \(StepRisk.spot(point)) in \(target.appName)" }
        return "the \(kind.noun) \"\(TextFlattening.snippet(label, limit: PointControl.labelLimit))\" in \(target.appName)"
    }

    private static func name(of id: Int, in controls: [PointControl]) -> String {
        guard let control = controls.first(where: { $0.id == id }) else { return "control \(id)" }
        return "the \(control.kind.noun) \"\(control.label ?? "")\""
    }
}

/// Reads the one `<wield_actions>` block that a model reply may end with.
public enum ActionReply {
    static let openTag = "<wield_actions>"
    static let openTagStart = "<wield_actions"
    static let closeTag = "</wield_actions>"
    private static let fence = "```"
    private static let stepTextLimit = 10_000
    private static let typedTextLimit = 1_000
    private static let stepLimit = 10
    private static let noContextReason = "you did not point at anything. Point at the element first"

    /// The reply as the chat bubble shows it: every block removed, with a code fence line
    /// directly around it, and everything from an open tag that has no close tag yet.
    public static func visibleText(_ reply: String) -> String {
        var visible = ""
        var rest = reply[...]
        while let open = rest.range(of: openTag) {
            visible += withoutTrailingFence(rest[..<open.lowerBound])
            guard let close = rest[open.upperBound...].range(of: closeTag) else { return visible }
            rest = withoutLeadingFence(rest[close.upperBound...])
        }
        return visible + rest
    }

    /// True when the bubble would show more than white space. A reply of steps alone draws
    /// its step card and no bubble.
    public static func hasVisibleText(_ reply: String) -> Bool {
        !visibleText(reply).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The steps the reply proposes, checked against what Wield can act on. A reply with no
    /// list, or an empty list, finishes the task with no steps. `picture` is the screenshot the
    /// request carried, which a coordinate step's pixels refer to.
    public static func plan(in reply: String, scope: ActionScope?, picture: ScreenPicture?) throws -> ActionPlan {
        guard let body = try blockBody(in: reply) else { return finished }
        var entries = try decode(body)
        guard !entries.isEmpty else { return finished }
        // A final done finishes the task, so a lone done parses under every scope.
        if let last = entries.indices.last, let index = entries.firstIndex(where: { $0["action"] as? String == "look" }),
           index != last {
            throw ActionReplyError.malformed("look must be the last step")
        }
        let finishesTask = entries.last?["action"] as? String == "done"
        if finishesTask { entries.removeLast() }
        guard !entries.contains(where: { $0["action"] as? String == "done" }) else {
            throw ActionReplyError.malformed("done must be the last step")
        }
        guard !entries.isEmpty else { return finished }
        guard let scope else { throw ActionReplyError.cannotAct(reason: noContextReason) }
        guard entries.count <= stepLimit else { throw ActionReplyError.tooManySteps }
        // A dragged region has no element, so only coordinate steps and look can run there.
        let element: (text: EditableText, controls: [PointControl], listCut: Bool)? =
            if case let .element(text, controls, listCut) = scope { (text, controls, listCut) } else { nil }

        var steps: [ActionStep] = []
        var marked: Set<Int> = []
        for (index, entry) in entries.enumerated() {
            let number = index + 1
            guard let action = entry["action"] as? String else {
                throw ActionReplyError.malformed("step \(number) has no action")
            }
            if try isMarked(entry, step: number) { marked.insert(index) }
            let isCoordinateType = action == "type" && (entry["x"] != nil || entry["y"] != nil)
            if case let .unavailable(reason) = scope, ["replace", "press", "type"].contains(action), !isCoordinateType {
                throw ActionReplyError.elementStepUnavailable(reason: reason)
            }
            // Under a region the element steps threw above, so they never read these values.
            let (text, controls, listCut) = element ?? (.readOnly, [], false)
            switch action {
            case "replace":
                let newText = try stepText(of: entry, step: number).trimmingCharacters(in: .whitespacesAndNewlines)
                switch text {
                case .readOnly: throw ActionReplyError.notEditable
                case .tooLong: throw ActionReplyError.tooLong
                case .replaceable: break
                }
                guard !steps.contains(where: \.writesText) else { throw ActionReplyError.lateReplace(step: number) }
                steps.append(.replace(text: newText))
            case "press":
                let id = try controlID(of: entry, step: number)
                try checkTarget(id, in: scope, controls: controls, listCut: listCut)
                steps.append(.press(control: id))
            case "type" where entry["x"] != nil || entry["y"] != nil:
                guard entry["control"] == nil else {
                    throw ActionReplyError.malformed("step \(number) has both a control and x and y")
                }
                let typed = try stepText(of: entry, step: number)
                guard !typed.isEmpty else { throw ActionReplyError.missingText(step: number) }
                guard typed.count <= typedTextLimit else { throw ActionReplyError.typedTextTooLong(step: number) }
                steps.append(.typeAt(text: typed, at: try point(of: entry, step: number, in: picture)))
            case "type":
                let typed = try stepText(of: entry, step: number)
                guard !typed.isEmpty else { throw ActionReplyError.missingText(step: number) }
                let id = entry["control"] == nil ? nil : try controlID(of: entry, step: number)
                if let id {
                    guard let control = controls.first(where: { $0.id == id }) else {
                        throw ActionReplyError.unknownControl(id)
                    }
                    guard control.kind.takesText else { throw ActionReplyError.takesNoText(control: id) }
                    try checkTarget(id, in: scope, controls: controls, listCut: listCut)
                }
                steps.append(.type(text: typed, control: id))
            case "click":
                steps.append(.click(at: try point(of: entry, step: number, in: picture)))
            case "look":
                guard picture != nil else { throw ActionReplyError.noPicture }
                steps.append(.look)
            case "key":
                // A key goes wherever the keyboard is, so it needs the screenshot that shows it.
                guard picture != nil else { throw ActionReplyError.noPicture }
                steps.append(try key(of: entry, step: number))
            case "scroll":
                steps.append(try scroll(of: entry, step: number, in: picture))
            default:
                throw ActionReplyError.unknownAction(action)
            }
        }
        return ActionPlan(steps: steps, markedByModel: marked, finishesTask: finishesTask)
    }

    /// True when the reply holds a block, readable or not, that is more than an empty list or
    /// a lone done.
    static func proposesSteps(_ reply: String) -> Bool {
        guard reply.contains(openTagStart) else { return false }
        guard let body = try? blockBody(in: reply), let entries = try? decode(body) else { return true }
        return entries.contains { $0["action"] as? String != "done" }
    }

    private static let finished = ActionPlan(steps: [], markedByModel: [], finishesTask: true)
    private static let scrollLines = 1...25

    private static func key(of entry: [String: Any], step: Int) throws -> ActionStep {
        guard let name = entry["key"] as? String else { throw ActionReplyError.malformed("step \(step) has no key") }
        guard let key = ActionKey(rawValue: name) else { throw ActionReplyError.unknownKey(name) }
        let names = entry["modifiers"] ?? [String]()
        guard let list = names as? [String] else {
            throw ActionReplyError.malformed("step \(step) has modifiers that are not a list of names")
        }
        let modifiers = try list.map { name in
            guard let modifier = ActionKey.Modifier(rawValue: name) else {
                throw ActionReplyError.malformed("step \(step) has the unknown modifier \"\(name)\"")
            }
            return modifier
        }
        return .key(key, modifiers: Set(modifiers))
    }

    private static func scroll(of entry: [String: Any], step: Int, in picture: ScreenPicture?) throws -> ActionStep {
        let sign: Int
        switch entry["direction"] as? String {
        case "up": sign = -1
        case "down": sign = 1
        default: throw ActionReplyError.malformed("step \(step) needs a direction of up or down")
        }
        guard let amount = number(entry["amount"]).flatMap({ Int(exactly: $0) }), scrollLines.contains(amount) else {
            throw ActionReplyError.malformed("step \(step) needs a whole amount from 1 to 25 lines")
        }
        return .scroll(at: try point(of: entry, step: step, in: picture), lines: sign * amount)
    }

    private static func isMarked(_ entry: [String: Any], step: Int) throws -> Bool {
        guard let value = entry["consequential"] else { return false }
        guard isBoolean(value), let marked = value as? Bool else {
            throw ActionReplyError.malformed("step \(step) has a consequential that is not true or false")
        }
        return marked
    }

    /// Maps the step's `x` and `y`, pixels of the request's screenshot, to a screen point.
    private static func point(of entry: [String: Any], step: Int, in picture: ScreenPicture?) throws -> CGPoint {
        guard let picture else { throw ActionReplyError.noPicture }
        guard let x = number(entry["x"]), let y = number(entry["y"]) else {
            throw ActionReplyError.malformed("step \(step) needs numbers for x and y")
        }
        guard let point = picture.screenPoint(x: x, y: y) else { throw ActionReplyError.outsidePicture(step: step) }
        return point
    }

    // JSONSerialization reads true and false as NSNumber, so `as? Double` alone takes a Boolean
    // for 1 or 0.
    private static func number(_ value: Any?) -> Double? {
        guard let value, !isBoolean(value), let number = value as? NSNumber else { return nil }
        return number.doubleValue
    }

    private static func isBoolean(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }

    private static func stepText(of entry: [String: Any], step: Int) throws -> String {
        guard let text = entry["text"] as? String else { throw ActionReplyError.malformed("step \(step) has no text") }
        guard text.count <= stepTextLimit else { throw ActionReplyError.textTooLong(step: step) }
        return text
    }

    private static func controlID(of entry: [String: Any], step: Int) throws -> Int {
        guard let id = entry["control"] as? Int else {
            throw ActionReplyError.malformed("step \(step) has no control number")
        }
        return id
    }

    private static func checkTarget(_ id: Int, in scope: ActionScope, controls: [PointControl], listCut: Bool) throws {
        guard let control = controls.first(where: { $0.id == id }) else { throw ActionReplyError.unknownControl(id) }
        guard !scope.canTarget(control: id) else { return }
        if listCut { throw ActionReplyError.controlListCut }
        guard let label = control.label else { throw ActionReplyError.unlabeledControl }
        throw ActionReplyError.ambiguousControl(label: label)
    }

    private static func blockBody(in reply: String) throws -> Substring? {
        guard let open = reply.range(of: openTag) else { return nil }
        guard reply[open.upperBound...].range(of: openTag) == nil else { throw ActionReplyError.moreThanOneList }
        guard let close = reply[open.upperBound...].range(of: closeTag) else { throw ActionReplyError.unfinished }
        return reply[open.upperBound..<close.lowerBound]
    }

    private static func decode(_ body: Substring) throws -> [[String: Any]] {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: Data(body.utf8))
        } catch {
            throw ActionReplyError.malformed("the list is not valid JSON")
        }
        guard let list = parsed as? [Any] else { throw ActionReplyError.malformed("the block does not hold a list") }
        return try list.enumerated().map { index, item in
            guard let entry = item as? [String: Any] else {
                throw ActionReplyError.malformed("step \(index + 1) is not an object")
            }
            return entry
        }
    }

    private static func withoutTrailingFence(_ text: Substring) -> Substring {
        let end = text.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? text.startIndex
        let kept = text[..<end]
        let lineStart = kept.lastIndex(where: \.isNewline).map { kept.index(after: $0) } ?? kept.startIndex
        guard kept[lineStart...].trimmingCharacters(in: .whitespaces).hasPrefix(fence) else { return text }
        return kept[..<lineStart]
    }

    private static func withoutLeadingFence(_ text: Substring) -> Substring {
        let start = text.firstIndex { !$0.isWhitespace } ?? text.endIndex
        let lineEnd = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
        guard text[start..<lineEnd].trimmingCharacters(in: .whitespaces) == fence else { return text }
        return text[lineEnd...]
    }
}

public enum ActionReplyError: LocalizedError, Equatable {
    case malformed(String)
    case unfinished
    case moreThanOneList
    case tooManySteps
    case textTooLong(step: Int)
    case missingText(step: Int)
    case unknownAction(String)
    case unknownControl(Int)
    case ambiguousControl(label: String)
    case unlabeledControl
    case controlListCut
    case lateReplace(step: Int)
    case notEditable
    case tooLong
    case takesNoText(control: Int)
    case cannotAct(reason: String)
    case noPicture
    case outsidePicture(step: Int)
    case elementStepUnavailable(reason: String)
    case typedTextTooLong(step: Int)
    case unknownKey(String)

    public var errorDescription: String? {
        switch self {
        case let .malformed(detail):
            "Wield cannot read the actions in this reply: \(detail)."
        case .unfinished:
            "The reply ended before its list of actions was complete, so Wield shows none of them."
        case .moreThanOneList:
            "The reply holds more than one list of actions, so Wield shows none of them."
        case let .textTooLong(step):
            "Step \(step) holds more than 10,000 characters of text, which is more than Wield writes in one step."
        case let .unknownAction(name):
            "Wield cannot read the actions in this reply: it does not know the action \"\(name)\"."
        case let .lateReplace(step):
            "Step \(step) replaces text after an earlier step changed text, and Wield allows one replace, before any typing."
        case .notEditable:
            "The text you pointed at is not editable, so Wield cannot replace it."
        case .tooLong:
            "The text you pointed at is longer than Wield can replace, so select a shorter part and ask again."
        case let .cannotAct(reason):
            "Wield cannot act here: \(reason)."
        case .tooManySteps:
            "The reply asks for more than 10 steps, and Wield runs at most 10 at once."
        case let .unknownControl(id):
            "The reply names control \(id), which is not in the list of controls Wield found."
        case let .ambiguousControl(label):
            "More than one control here is labeled \"\(label)\", so point at the one you mean and ask again."
        case .unlabeledControl:
            "The control has no label, so Wield cannot show you which one it would use."
        case .controlListCut:
            "The area you pointed at has more controls than Wield lists, so point at a smaller area and ask again."
        case let .missingText(step):
            "Step \(step) types no text, so Wield shows none of the steps."
        case let .takesNoText(control):
            "Control \(control) does not take text, so Wield cannot type into it."
        case .noPicture:
            "Wield has no screenshot to place this step on. Screen Recording must be on, and the connection must accept images."
        case let .outsidePicture(step):
            "Step \(step) points outside the screenshot."
        case let .elementStepUnavailable(reason):
            "Wield cannot use replace, press, or type with a control here: \(reason)."
        case let .typedTextTooLong(step):
            "Step \(step) types more than 1,000 characters with the keyboard. Wield types at most 1,000 that way."
        case let .unknownKey(name):
            "Wield does not know the key \"\(name)\"."
        }
    }
}

/// How a done step reached the screen.
public enum StepVia: Sendable, Equatable {
    case accessibility, pointer, keyboard, pointerInstead, screen

    /// The result line the card shows under a done step.
    public var resultLine: String {
        switch self {
        case .accessibility: "Done through Accessibility."
        case .pointer: "Done with the pointer."
        case .keyboard: "Done with the keyboard."
        case .pointerInstead: "Done with the pointer, because Accessibility could not press it."
        case .screen: "Looked at the screen."
        }
    }
}

public enum StepResult: Sendable, Equatable {
    case done(via: StepVia)
    case failed(reason: String)
    /// Typing that stopped between characters on a pause or a stop. Not a failure.
    case interrupted(typed: Int, of: Int)
}

/// What a step that came back failed means for its run. The user's own input cancels a run,
/// and the same input can change what the step read right before it acted: the keyboard focus,
/// the field's text, the target, or the app in front. Such a failure of a step that did
/// nothing, in a run that was cancelled, is the pause: the run records no failure, so the task
/// pauses with Continue. Every other failure shows and ends the task, so a real failure, and a
/// step that acted in whole or in part, still show.
public enum FailedStep {
    /// The checks of a failure that a change by the user's input can cause before a step acts.
    public static let changeChecks: Set<String> = [
        // The keyboard focus or the app in front changed.
        "focus-changed", "other-window", "no-new-field", "key-app-changed",
        // The field's text changed.
        "stale-text", "changed-while-working",
        // The target changed.
        "role", "subrole", "label", "covered", "changed-under-pointer", "changed-after-approval",
    ]

    /// True when the run records the failure as its pause, whatever the step's kind.
    public static func isPause(check: String, acted: Bool, cancelled: Bool) -> Bool {
        cancelled && !acted && changeChecks.contains(check)
    }

    /// A failed text step's reason. `reason` stands while no write call returned success, and
    /// it can say that Wield changed nothing. Once one did, the app can still apply that write
    /// after Wield's last read, as Chrome does, so the step gives `cause`, which claims nothing
    /// about the text, and says that Wield may have changed it.
    public static func textReason(_ reason: String, cause: String, wrote: Bool, appName: String) -> String {
        wrote ? "\(cause) Wield may have changed the text in \(appName). Look at the field." : reason
    }
}

public enum EditRange {
    public enum Paragraph: Sendable, Equatable {
        case range(NSRange)
        case cut(NSRange)
    }

    /// The paragraph around `index`, without its line end, in UTF-16 offsets of the whole value.
    /// `text` is a read of the value that starts at `textStart`. A paragraph that reaches an edge
    /// of the read that is not an edge of the value is `.cut`, with the part inside the read.
    public static func paragraph(around index: Int, in text: String, textStart: Int, valueLength: Int) -> Paragraph {
        let read = text as NSString
        let pointed = min(max(index - textStart, 0), max(read.length - 1, 0))
        let withLineEnd = read.paragraphRange(for: NSRange(location: pointed, length: 0))
        var end = NSMaxRange(withLineEnd)
        while end > withLineEnd.location, isLineEnd(read.character(at: end - 1)) { end -= 1 }
        let found = NSRange(location: textStart + withLineEnd.location, length: end - withLineEnd.location)
        let cutAtStart = withLineEnd.location == 0 && textStart > 0
        let cutAtEnd = end == read.length && textStart + read.length < valueLength
        return cutAtStart || cutAtEnd ? .cut(found) : .range(found)
    }

    private static func isLineEnd(_ unit: unichar) -> Bool {
        Unicode.Scalar(unit).map(CharacterSet.newlines.contains) ?? false
    }

    /// The edit range after a write of `newLength` UTF-16 units. `write` is the edit range
    /// itself (a replace) or an empty range (a type at the cursor).
    public static func afterWrite(edit: NSRange, write: NSRange, newLength: Int) -> NSRange {
        if write == edit { return NSRange(location: edit.location, length: newLength) }
        if write.location < edit.location { return NSRange(location: edit.location + newLength, length: edit.length) }
        if write.location <= NSMaxRange(edit) { return NSRange(location: edit.location, length: edit.length + newLength) }
        return edit
    }
}

/// What Wield read of a field around the text a `replace` writes over: the field's UTF-16
/// length, and its text from `contextRadius` units before that range to `contextRadius` units
/// after it. A field of up to `contextRadius` units fits in the window whole, so a replace of a
/// whole short field compares the whole value. The check runs on a fresh read right before the
/// write, so it covers any change since the read, by the user or by an earlier step.
public struct FieldSnapshot: Sendable, Equatable {
    public static let contextRadius = 4_000

    public let fieldLength: Int
    public let window: NSRange
    public let text: String

    /// The part of a field of `fieldLength` units that a snapshot around `range` holds.
    public static func window(around range: NSRange, fieldLength: Int) -> NSRange {
        let start = max(0, range.location - contextRadius)
        let end = min(fieldLength, NSMaxRange(range) + contextRadius)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// `text` is the field's text in `window`. Nil when its length does not match the window,
    /// so a snapshot never holds a read that the app cut short.
    public init?(window: NSRange, text: String, fieldLength: Int) {
        guard window.location >= 0, NSMaxRange(window) <= fieldLength, text.utf16.count == window.length else {
            return nil
        }
        self.fieldLength = fieldLength
        self.window = window
        self.text = text
    }

    /// A snapshot around `range` cut from the whole value of the field.
    public init?(of value: String, around range: NSRange) {
        let length = value.utf16.count
        self.init(read: value, in: NSRange(location: 0, length: length), around: range, fieldLength: length)
    }

    /// The part of the field to read for a snapshot around `range`: its window and one more
    /// unit on each side the field has one, so the window can take the other half of a
    /// surrogate pair at its edge.
    public static func readRange(around range: NSRange, fieldLength: Int) -> NSRange {
        let window = window(around: range, fieldLength: fieldLength)
        let start = max(0, window.location - 1)
        return NSRange(location: start, length: min(fieldLength, NSMaxRange(window) + 1) - start)
    }

    /// A snapshot around `range` from `text`, the field's text in `read`, a range that holds
    /// `readRange(around:fieldLength:)`. Where the window's edge would split a surrogate pair,
    /// the window takes the pair's other unit, because a half pair decodes to U+FFFD and would
    /// never match the field again. Nil when the text does not fit `read`.
    public init?(read text: String, in read: NSRange, around range: NSRange, fieldLength: Int) {
        let units = Array(text.utf16)
        guard
            range.location >= 0, NSMaxRange(range) <= fieldLength, read.location >= 0, NSMaxRange(read) <= fieldLength,
            units.count == read.length
        else { return nil }
        let window = Self.window(around: range, fieldLength: fieldLength)
        var start = window.location
        var end = NSMaxRange(window)
        guard start >= read.location, end <= NSMaxRange(read) else { return nil }
        if start > read.location, start < end, UTF16.isTrailSurrogate(units[start - read.location]) { start -= 1 }
        if end < NSMaxRange(read), end > start, UTF16.isLeadSurrogate(units[end - 1 - read.location]) { end += 1 }
        let kept = String(decoding: units[(start - read.location)..<(end - read.location)], as: UTF16.self)
        self.init(window: NSRange(location: start, length: end - start), text: kept, fieldLength: fieldLength)
    }

    /// The snapshot's text in `range`, which must lie inside the window.
    public func text(in range: NSRange) -> String? {
        let units = Array(text.utf16)
        let start = range.location - window.location
        guard start >= 0, range.length >= 0, start + range.length <= units.count else { return nil }
        return String(decoding: units[start..<(start + range.length)], as: UTF16.self)
    }

    /// True when `value` has the snapshot's length and the same UTF-16 units in its window.
    public func isHeld(by value: String) -> Bool {
        let units = Array(value.utf16)
        guard units.count == fieldLength else { return false }
        return units[window.location..<NSMaxRange(window)].elementsEqual(text.utf16)
    }
}

public enum WriteVerdict: Sendable, Equatable {
    case applied
    case unchanged
    case unexpected

    private static let noBreakSpace: UTF16.CodeUnit = 0x00A0
    private static let space: UTF16.CodeUnit = 0x0020

    /// Judges a field value read after a write against the value read before it.
    /// Compares UTF-16 code units, because Swift `String ==` calls canonically equivalent
    /// text of different lengths equal, and every AX range counts UTF-16 units.
    public static func compare(before: String, after: String, write: NSRange, text: String) -> WriteVerdict {
        var expected = Array(before.utf16)
        guard write.location >= 0, write.length >= 0, NSMaxRange(write) <= expected.count else { return .unexpected }
        expected.replaceSubrange(write.location..<NSMaxRange(write), with: text.utf16)
        let found = comparable(Array(after.utf16))
        if found == comparable(expected) { return .applied }
        if found == comparable(Array(before.utf16)) { return .unchanged }
        return .unexpected
    }

    // Web text turns spaces into U+00A0. One unit maps to one unit, so every offset holds.
    private static func comparable(_ units: [UTF16.CodeUnit]) -> [UTF16.CodeUnit] {
        units.map { $0 == noBreakSpace ? space : $0 }
    }
}

public struct ActionRun: Sendable, Equatable {
    public enum StepState: Sendable, Equatable {
        case pending
        case done(StepVia)
        case failed(String)
        case skipped
        case interrupted(typed: Int, of: Int)
    }

    public enum StopReason: Sendable, Equatable {
        case user
        /// The task reached `TaskLoop.stepLimit` before this run's last step.
        case limit
        case paused(TaskLoop.Pause)
    }

    /// Why a chunk ended before its last step.
    public enum Halt: Sendable, Equatable {
        case ask(reason: String, target: StepTarget?)
        case limit
        case pause(TaskLoop.Pause)
    }

    /// The user's yes to one step and the target Wield showed in the ask.
    public struct Approval: Sendable, Equatable {
        public let step: Int
        public let target: StepTarget?
    }

    public enum Phase: Sendable, Equatable {
        case running
        case stopping(StopReason)
        /// Wield asks the user before step `step`, an index into `steps`.
        case waiting(step: Int, reason: String, target: StepTarget?)
        case finished
        case stopped(StopReason)
        case blocked(reason: String)
    }

    public let steps: [ActionStep]
    public let markedByModel: Set<Int>
    public let replacing: String?
    public private(set) var states: [StepState]
    /// What Wield read at each step right before it, or nil before that read.
    public private(set) var targets: [StepTarget?]
    public private(set) var phase: Phase
    /// Set by `approve()`, cleared when that step records a result or the run stops.
    public private(set) var approval: Approval?

    public init(plan: ActionPlan, replacing: String?) {
        steps = plan.steps
        markedByModel = plan.markedByModel
        self.replacing = replacing
        states = Array(repeating: .pending, count: plan.steps.count)
        targets = Array(repeating: nil, count: plan.steps.count)
        phase = .running
    }

    /// From waiting only: runs again and binds the approval to the step and target it asked about.
    public mutating func approve() {
        guard case let .waiting(step, _, target) = phase else { return }
        approval = Approval(step: step, target: target)
        phase = .running
    }

    public mutating func setTarget(_ target: StepTarget?, at index: Int) {
        guard targets.indices.contains(index) else { return }
        targets[index] = target
    }

    /// Sets the first pending step to the result. A failure skips every later pending step.
    public mutating func record(_ result: StepResult) {
        guard isActing, let index = states.firstIndex(of: .pending) else { return }
        if approval?.step == index { approval = nil }
        switch result {
        case let .done(via):
            states[index] = .done(via)
        case let .failed(reason):
            states[index] = .failed(reason)
            for later in states.indices.dropFirst(index + 1) where states[later] == .pending {
                states[later] = .skipped
            }
        case let .interrupted(typed, total):
            states[index] = .interrupted(typed: typed, of: total)
        }
    }

    /// The run task's last call. It is the only exit from `stopping`, so a stopped run stays
    /// acting until the step in flight ends. An ask waits at the first pending step. A failed
    /// step ends the run finished even when a pause landed after it, so the failure shows and
    /// ends the task.
    public mutating func chunkEnded(halt: Halt?) {
        switch (phase, halt) {
        case let (.running, .ask(reason, target)?):
            guard let next = states.firstIndex(of: .pending) else {
                phase = .finished
                return
            }
            phase = .waiting(step: next, reason: reason, target: target)
        case (.running, .limit?):
            phase = .stopped(.limit)
        case let (.running, .pause(why)?):
            phase = .stopped(.paused(why))
        case (.running, nil):
            phase = .finished
        case (.stopping(.paused), _) where firstFailure != nil:
            phase = .finished
        case let (.stopping(reason), _):
            phase = .stopped(reason)
        default:
            return
        }
    }

    public mutating func stop(_ reason: StopReason) {
        approval = nil
        switch phase {
        case .running: phase = .stopping(reason)
        case .waiting: phase = .stopped(reason)
        default: return
        }
    }

    /// Ends the run with no step taken, before any step ran or while it waits.
    public mutating func block(reason: String) {
        switch phase {
        case .running where states.allSatisfy({ $0 == .pending }), .waiting:
            phase = .blocked(reason: reason)
        default:
            return
        }
    }

    public var summary: String? {
        switch phase {
        case .running, .waiting:
            return nil
        case .finished:
            if let failure = firstFailure {
                return "Step \(failure.number) of \(steps.count) failed: \(failure.reason)"
            }
            return "Done. Ran \(doneCount) of \(stepCount)."
        case let .blocked(reason):
            return doneCount == 0 ? "Nothing ran. \(reason)" : "Ran \(doneCount) of \(stepCount). \(reason)"
        case .stopping:
            return "Stopping after the current step."
        case .stopped(.user):
            let stopped = "Stopped. Ran \(doneCount) of \(stepCount)."
            return firstFailure.map { "\(stopped) Step \($0.number) failed: \($0.reason)" }
                ?? interruption.map { "\(stopped) \($0)" } ?? stopped
        case .stopped(.limit):
            return "Stopped at the limit. Ran \(doneCount) of \(stepCount)."
        case .stopped(.paused):
            let paused = "Paused. Ran \(doneCount) of \(stepCount)."
            return interruption.map { "\(paused) \($0)" } ?? paused
        }
    }

    /// The line added after the reply in later requests, so the model never reads a step as
    /// done when it did not run.
    public var historyNote: String {
        let ran = "Wield ran \(doneCount) of \(steps.count) proposed \(steps.count == 1 ? "step" : "steps")"
        switch phase {
        case .finished:
            return firstFailure.map { "(\(ran). Step \($0.number) failed: \(PromptComposer.failureTagged($0.reason)))" } ?? "(\(ran).)"
        case .stopped(.user):
            return "(\(ran), then the user stopped the run.\(interruption.map { " \($0)" } ?? ""))"
        case .stopped(.limit):
            return "(\(ran), then Wield stopped at its limit of \(TaskLoop.stepLimit) steps.)"
        case let .stopped(.paused(why)):
            return "(\(ran), then the run paused because \(Self.pauseCause(why)).\(interruption.map { " \($0)" } ?? ""))"
        case let .blocked(reason):
            return "(\(ran). \(reason))"
        case .running, .stopping, .waiting:
            return "(\(ran) so far.)"
        }
    }

    /// "Step N stopped after typing T of M characters." for the interrupted step, if any.
    private var interruption: String? {
        for (index, state) in states.enumerated() {
            if case let .interrupted(typed, total) = state {
                return "Step \(index + 1) stopped after typing \(typed) of \(total) characters."
            }
        }
        return nil
    }

    private static func pauseCause(_ why: TaskLoop.Pause) -> String {
        switch why {
        case .pointer: "the user moved the pointer"
        case .keyboard: "the user pressed a key"
        case .wieldWindow: "a Wield window covered the spot the next step needed"
        case .wieldHasKeys: "Wield's panel had keyboard focus and the next step types"
        }
    }

    private var isActing: Bool {
        switch phase {
        case .running, .stopping: true
        default: false
        }
    }

    private var doneCount: Int {
        states.filter { if case .done = $0 { true } else { false } }.count
    }

    private var stepCount: String { steps.count == 1 ? "1 step" : "\(steps.count) steps" }

    private var firstFailure: (number: Int, reason: String)? {
        for (index, state) in states.enumerated() {
            if case let .failed(reason) = state { return (index + 1, reason) }
        }
        return nil
    }
}

private extension ActionStep {
    var writesText: Bool {
        switch self {
        case .replace, .type: true
        case .press, .click, .typeAt, .key, .scroll, .look: false
        }
    }
}
