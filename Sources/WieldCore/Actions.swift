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
}

public extension ActionStep {
    /// The card line for this step. `replacing` is the text that a `replace` writes over.
    func wording(controls: [PointControl], appName: String, replacing: String?) -> String {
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
        }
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

    /// The steps the reply proposes, checked against what Wield can act on.
    /// An empty array means the reply proposes nothing.
    public static func steps(in reply: String, scope: ActionScope?) throws -> [ActionStep] {
        guard let body = try blockBody(in: reply) else { return [] }
        let entries = try decode(body)
        guard !entries.isEmpty else { return [] }
        guard let scope, case let .element(text, controls, listCut) = scope else {
            if case let .unavailable(reason) = scope { throw ActionReplyError.cannotAct(reason: reason) }
            throw ActionReplyError.cannotAct(reason: noContextReason)
        }
        guard entries.count <= stepLimit else { throw ActionReplyError.tooManySteps }

        var steps: [ActionStep] = []
        for (index, entry) in entries.enumerated() {
            let number = index + 1
            guard let action = entry["action"] as? String else {
                throw ActionReplyError.malformed("step \(number) has no action")
            }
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
            default:
                throw ActionReplyError.unknownAction(action)
            }
        }
        return steps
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
        }
    }
}

public enum StepResult: Sendable, Equatable {
    case done
    case failed(reason: String)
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
        case done
        case failed(String)
        case skipped
    }

    public enum Phase: Sendable, Equatable {
        case proposed
        case running
        case stopping
        case waiting
        case finished
        case stopped
        case blocked(reason: String)
        case dismissed
    }

    public let steps: [ActionStep]
    public private(set) var states: [StepState]
    public private(set) var phase: Phase
    public let replacing: String?

    public init(steps: [ActionStep], replacing: String?) {
        self.steps = steps
        self.states = Array(repeating: .pending, count: steps.count)
        self.phase = .proposed
        self.replacing = replacing
    }

    public mutating func approve() {
        guard phase == .proposed || phase == .waiting else { return }
        phase = .running
    }

    public mutating func block(reason: String) {
        guard phase == .proposed || phase == .waiting else { return }
        phase = .blocked(reason: reason)
    }

    /// Sets the first pending step to the result. A failure skips every later pending step.
    public mutating func record(_ result: StepResult) {
        guard phase == .running || phase == .stopping, let index = states.firstIndex(of: .pending) else { return }
        switch result {
        case .done:
            states[index] = .done
        case let .failed(reason):
            states[index] = .failed(reason)
            for later in states.indices.dropFirst(index + 1) where states[later] == .pending {
                states[later] = .skipped
            }
        }
    }

    /// The run task's last call. It is the only exit from `stopping`, so a stopped run stays
    /// acting until the step in flight ends.
    public mutating func chunkEnded() {
        switch phase {
        case .running:
            let next = states.firstIndex(of: .pending)
            let waits = firstFailure == nil && next.map { Self.needsSecondApproval(before: $0, in: steps) } == true
            phase = waits ? .waiting : .finished
        case .stopping:
            phase = .stopped
        default:
            return
        }
    }

    public mutating func stop() {
        switch phase {
        case .running: phase = .stopping
        case .waiting: phase = .stopped
        default: return
        }
    }

    public mutating func dismiss() {
        guard phase == .proposed else { return }
        phase = .dismissed
    }

    public var summary: String? {
        switch phase {
        case .proposed, .running, .waiting:
            return nil
        case .finished:
            if let failure = firstFailure {
                return "Step \(failure.number) of \(steps.count) failed: \(failure.reason)"
            }
            return "Done. Ran \(doneCount) of \(stepCount)."
        case let .blocked(reason):
            return doneCount == 0 ? "Nothing ran. \(reason)" : "Ran \(doneCount) of \(stepCount). \(reason)"
        case .dismissed:
            return "Not run."
        case .stopping:
            return "Stopping after the current step."
        case .stopped:
            let stopped = "Stopped. Ran \(doneCount) of \(stepCount)."
            return firstFailure.map { "\(stopped) Step \($0.number) failed: \($0.reason)" } ?? stopped
        }
    }

    /// The line added after the proposing reply in later requests, so the model never reads
    /// a proposal as done when it did not run.
    public var historyNote: String {
        let ran = "Wield ran \(doneCount) of \(steps.count) proposed \(steps.count == 1 ? "step" : "steps")"
        switch phase {
        case .proposed, .dismissed:
            return "(The user did not run the proposed steps.)"
        case .finished:
            return firstFailure.map { "(\(ran). Step \($0.number) failed: \($0.reason))" } ?? "(\(ran).)"
        case .stopped:
            return "(\(ran), then the user stopped the run.)"
        case let .blocked(reason):
            return "(\(ran). \(reason))"
        case .running, .stopping, .waiting:
            return "(\(ran) so far.)"
        }
    }

    /// True for a press that comes after a type into a field that Wield finds only at run time.
    /// The card could not name that field, so the user looks at it before the click.
    public static func needsSecondApproval(before index: Int, in steps: [ActionStep]) -> Bool {
        guard steps.indices.contains(index), case .press = steps[index] else { return false }
        return steps[..<index].contains { step in
            if case .type(_, nil) = step { return true }
            return false
        }
    }

    private var doneCount: Int { states.filter { $0 == .done }.count }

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
        case .press: false
        }
    }
}
