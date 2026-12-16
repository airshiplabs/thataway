import AppKit
import ApplicationServices
import os
import WieldCore

struct AXElementBox: @unchecked Sendable, Equatable {
    let element: AXUIElement

    /// The same element: Accessibility hands out a new reference per read.
    static func == (lhs: AXElementBox, rhs: AXElementBox) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

struct HoverTarget: Sendable {
    let element: AXElementBox
    let pid: pid_t
    let topLeftFrame: CGRect
    let role: String?
    let snippet: String?
    var paragraph: String?
    var pointedIndex: Int? = nil
    /// True when the target is the text selected before point mode started.
    var isSelection = false
}

/// The text range a `replace` writes over, in UTF-16 offsets of the element's value. A replace
/// runs only while `snapshot` still matches the field, so it needs no record of the steps or
/// the user's typing since the snapshot was read.
struct EditTarget: Sendable {
    let element: AXElementBox
    var location: Int
    var length: Int
    var original: String
    var snapshot: FieldSnapshot

    var range: NSRange { NSRange(location: location, length: length) }
}

/// A listed control as the scan saw it, before the card shortened its label.
struct ControlTarget: Sendable {
    let element: AXElementBox
    let role: String
    let fullLabel: String?
}

/// The AX handles that a run acts on. Only `ElementReader` reads the boxed elements.
struct ActionTargets: Sendable {
    let pid: pid_t
    var window: AXElementBox?
    var edit: EditTarget?
    var controls: [Int: ControlTarget] = [:]
}

struct PointCapture: Sendable {
    var context: PointContext
    var targets: ActionTargets?
    /// The app the user pointed at: the picked element's, or the window owner under a dragged
    /// area. Nil when no app owns that area. Typing into any other app asks first.
    let pointedPID: pid_t?

    /// An `.element` scope always comes with targets, so the prompt and the parser never
    /// offer a step that `ElementReader.run` cannot reach.
    init(context: PointContext, targets: ActionTargets?, pointedPID: pid_t?) {
        var context = context
        if case .element = context.actions, targets == nil {
            context.actions = .nothingToActOn
        }
        self.context = context
        self.targets = targets
        self.pointedPID = pointedPID
    }
}

enum HoverResult: Sendable {
    case target(HoverTarget)
    case nothing
    case timedOut
    case superseded
}

final class ElementReader: @unchecked Sendable {
    private struct WindowInfo {
        let pid: pid_t
        let bounds: CGRect
    }

    private static let messagingTimeout: Float = 0.5
    private static let windowListLifetime: Duration = .milliseconds(100)
    private static let textLimit = 4000
    private static let nodeLimit = 400
    private static let depthLimit = 15
    private static let emptyLeafParentLimit = 3
    private static let firstLayerAboveAppWindows = 20
    private static let paragraphSearchRadius = 2000
    private static let paragraphRowTolerance: CGFloat = 6
    private static let snippetLimit = 48
    private static let snippetNodeLimit = 12
    private static let snippetDepthLimit = 4
    private static let siblingFrameLimit = 12
    private static let labelChildLimit = 6
    private static let editAncestorLimit = 3
    private static let paragraphReadRadius = 2 * textLimit
    private static let controlLimit = 100
    private static let scanNodeLimit = 1500
    private static let scanTimeBudget: Duration = .milliseconds(300)
    private static let linkRole = "AXLink"
    private static let webAreaRole = "AXWebArea"
    private static let webAreaAncestorLimit = 100
    private static let focusPollCount = 20
    private static let focusPollInterval: Duration = .milliseconds(100)
    private static let nodeFieldNames = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute, kAXEnabledAttribute,
        kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute,
    ]

    private let queue = DispatchQueue(label: "com.airshiplabs.wield.element-reader", qos: .userInteractive)
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let latestHoverTicket = OSAllocatedUnfairLock(initialState: 0)
    private var appElements: [pid_t: AXUIElement] = [:]
    private var windows: [WindowInfo] = []
    private var windowsReadAt: ContinuousClock.Instant?
    private let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, ElementReader.messagingTimeout)
        return element
    }()
    #if WIELD_TEST_HOOKS
    private let targetReadDelayLock = OSAllocatedUnfairLock(initialState: 0.0)

    /// Seconds `run` waits after each target read, so a check can stop or pause a run during
    /// the read. A cancel does not cut the wait short, as it cannot cut a slow Accessibility call short.
    var targetReadDelay: Double {
        get { targetReadDelayLock.withLock { $0 } }
        set { targetReadDelayLock.withLock { $0 = newValue } }
    }

    private let stepStartDelayLock = OSAllocatedUnfairLock(initialState: 0.0)

    /// Seconds `run` waits after its last cancel check and right before a step starts, so a
    /// check can change what the step reads after the run can no longer keep it from starting.
    var stepStartDelay: Double {
        get { stepStartDelayLock.withLock { $0 } }
        set { stepStartDelayLock.withLock { $0 = newValue } }
    }

    private let stepStartWaitsLock = OSAllocatedUnfairLock(initialState: 0)

    /// How many times `run` has started its `stepStartDelay` wait, so a check can post input
    /// once the run is inside that wait instead of after a guessed time.
    var stepStartWaits: Int { stepStartWaitsLock.withLock { $0 } }

    private let pausedChecksLock = OSAllocatedUnfairLock(initialState: [String]())

    /// The check of each failed step that `run` recorded as the pause of a cancelled run, in
    /// order, so a check can tell that rule from any other way a run pauses.
    var pausedChecks: [String] { pausedChecksLock.withLock { $0 } }
    #endif

    func hover(atTopLeft point: CGPoint) async -> HoverResult {
        let ticket = latestHoverTicket.withLock { latest in
            latest += 1
            return latest
        }
        return await onQueue {
            guard self.latestHoverTicket.withLock({ $0 }) == ticket else { return .superseded }
            let watch = Stopwatch("hover-read", quiet: true)
            defer { watch.stop() }
            return self.hit(at: point)
        }
    }

    func parent(of target: HoverTarget) async -> HoverTarget? {
        await onQueue {
            if target.paragraph != nil {
                return self.describe(target.element.element, pid: target.pid)
            }
            guard
                let parent = self.element(target.element.element, kAXParentAttribute),
                let described = self.describe(parent, pid: target.pid),
                described.role != kAXApplicationRole
            else { return nil }
            return described
        }
    }

    func ownerPID(atTopLeft point: CGPoint) async -> pid_t? {
        await onQueue { self.window(under: point)?.pid }
    }

    func capture(_ target: HoverTarget) async -> PointCapture {
        await onQueue {
            let element = target.element.element
            let window = self.element(element, kAXWindowAttribute)
            var context = PointContext(
                appName: NSRunningApplication(processIdentifier: target.pid)?.localizedName ?? "Unknown app",
                windowTitle: window.flatMap { self.string($0, kAXTitleAttribute) },
                documentURL: window.flatMap { self.string($0, kAXDocumentAttribute) },
                role: self.string(element, kAXRoleDescriptionAttribute) ?? target.role
            )
            // Wield never acts on its own windows, so the model gets no edit target or controls.
            guard target.pid != self.ownPID else {
                context.text = target.paragraph ?? self.readableText(of: element)
                context.actions = .ownWindow
                return PointCapture(context: context, targets: nil, pointedPID: target.pid)
            }
            var targets = ActionTargets(pid: target.pid, window: window.map(AXElementBox.init), edit: nil)
            let editable: EditableText
            switch self.findEdit(for: target) {
            // Chrome's web area reports an edit range with no text for a page selection.
            // A selection is editable only when its field gives the selected text back.
            case let .range(edit) where !target.isSelection
                || TextFlattening.flatten([edit.original], limit: Self.textLimit) == target.paragraph:
                context.text = edit.original
                editable = .replaceable
                targets.edit = edit
            case .tooLong:
                context.text = target.paragraph ?? self.readableText(of: element)
                editable = .tooLong
            case .notEditable, .range:
                context.text = target.paragraph ?? self.readableText(of: element)
                editable = .readOnly
            }
            let scan = self.scanControls(from: element)
            targets.controls = scan.targets
            let scope = ActionScope.element(text: editable, controls: scan.controls, listCut: scan.listCut)
            context.actions = scope
            let rejected = scan.controls.filter { !scope.canTarget(control: $0.id) }.count
            Log.app.notice("""
                control-scan nodes=\(scan.nodesVisited, privacy: .public) \
                controls=\(scan.controls.count, privacy: .public) \
                listCut=\(scan.listCut, privacy: .public) rejected=\(rejected, privacy: .public)
                """)
            return PointCapture(context: context, targets: targets, pointedPID: target.pid)
        }
    }

    func focusedSelection() async -> HoverTarget? {
        await onQueue {
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeout)
            guard let app = self.element(systemWide, kAXFocusedApplicationAttribute) else { return nil }
            var pid: pid_t = 0
            guard AXUIElementGetPid(app, &pid) == .success, pid != self.ownPID else { return nil }
            guard
                let focused = self.element(self.appElement(for: pid), kAXFocusedUIElementAttribute),
                let selected = self.selectedText(of: focused),
                let text = TextFlattening.flatten([selected], limit: Self.textLimit)
            else { return nil }

            guard let bounds = self.selectionBounds(of: focused) else { return nil }
            return HoverTarget(
                element: AXElementBox(element: focused),
                pid: pid,
                topLeftFrame: bounds,
                role: self.string(focused, kAXRoleAttribute),
                snippet: TextFlattening.snippet(text, limit: 48),
                paragraph: text,
                isSelection: true
            )
        }
    }

    // Safari's web area has no AXSelectedText; its selection is only a text-marker range.
    private func selectedText(of element: AXUIElement) -> String? {
        string(element, kAXSelectedTextAttribute)
            ?? copy(element, "AXSelectedTextMarkerRange")
                .flatMap { parameterized(element, "AXStringForTextMarkerRange", $0) as? String }
    }

    // Chrome answers AXBoundsForRange on a web area with an empty rect, so
    // fall back to the text-marker range that WebKit and Chromium expose.
    private func selectionBounds(of element: AXUIElement) -> CGRect? {
        let byRange = copy(element, kAXSelectedTextRangeAttribute)
            .flatMap { parameterized(element, kAXBoundsForRangeParameterizedAttribute, $0) }
        let byMarker = copy(element, "AXSelectedTextMarkerRange")
            .flatMap { parameterized(element, "AXBoundsForTextMarkerRange", $0) }
        for value in [byRange, byMarker] {
            var bounds = CGRect.zero
            if let value = value.flatMap(axValue), AXValueGetValue(value, .cgRect, &bounds),
               bounds.width > 0, bounds.height > 0 {
                return bounds
            }
        }
        return nil
    }

    /// The gate's answer before a step: go, end the chunk before the step, or fail the step.
    enum Gate: Sendable {
        case go
        case halt(ActionRun.Halt)
        case fail(reason: String, check: String)
    }

    /// The app's focused element right before a `press`. A `type` with no control right after
    /// that press types only into a field that took focus since.
    struct PressFocus: Sendable {
        let before: AXElementBox?
    }

    struct RunEnd: Sendable {
        var targets: ActionTargets?
        var halt: ActionRun.Halt?
        /// Set when the step the chunk ended before comes right after a `press`, so a chunk
        /// that starts at that step after an Approve checks it the same way.
        var afterPress: PressFocus?
    }

    /// Does the steps from index `first` in order and stops after the first failure. `record`
    /// is the one place that records a step's outcome, and it decides when a failure in a
    /// cancelled run is the pause instead (`FailedStep`). Before
    /// each step it reads the step's target and asks the gate. A Stop can land during either
    /// wait, so it checks for a cancel after each one, and no await comes between the last
    /// check and an Accessibility step. A step that posts input waits more on the way, so
    /// `InputPoster` checks for a cancel again right before each event, after its last wait.
    /// After a cancel it posts only the mouse up or key up that ends a press already down.
    /// Each Accessibility step sends its AX calls to the reader queue as
    /// one closure, so calls from two runs never interleave on one field. `afterPress` is the
    /// `RunEnd.afterPress` of the chunk that ended before step `first`.
    func run(
        _ steps: [ActionStep],
        from first: Int,
        on targets: ActionTargets?,
        afterPress: PressFocus?,
        appName: String,
        gate: @escaping @MainActor @Sendable (Int, ActionStep, StepTarget?, CGPoint?) async -> Gate,
        report: @escaping @MainActor @Sendable (Int, StepTarget?, StepResult) -> Void
    ) async -> RunEnd {
        var end = RunEnd(targets: targets)
        var notes: [StepNote] = []
        var cancelled = false
        var afterPress = afterPress
        /// The one place a step's outcome is recorded, for every step kind. A failure that
        /// `FailedStep.isPause` names the pause of a cancelled run is not reported, so the run
        /// ends paused, not failed. Returns false when the run stops after this step.
        func record(_ outcome: StepOutcome, at index: Int, target: StepTarget?) async -> Bool {
            if case .failed = outcome.result, let check = outcome.note.check,
               FailedStep.isPause(check: check, acted: outcome.acted, cancelled: Task.isCancelled) {
                var note = outcome.note
                note.pausedByCancel = true
                #if WIELD_TEST_HOOKS
                pausedChecksLock.withLock { $0.append(check) }
                #endif
                notes.append(note)
                cancelled = true
                return false
            }
            notes.append(outcome.note)
            await report(index, target, outcome.result)
            if case .failed = outcome.result { return false }
            return true
        }
        steps: for index in steps.indices.dropFirst(first) {
            let step = steps[index]
            guard !Task.isCancelled else {
                cancelled = true
                break
            }
            // The field a press opened is the target, so the wait for it comes before the read
            // that the gate and an approval check.
            if case .type(_, nil) = step, let press = afterPress, let targets = end.targets {
                switch await waitForNewField(after: press.before, targets: targets) {
                case .found:
                    break
                case .cancelled:
                    cancelled = true
                    break steps
                case .timedOut:
                    _ = await record(
                        StepOutcome(result: .failed(reason: "No new text field got focus after the click."),
                                    note: StepNote(kind: "type", check: "no-new-field")),
                        at: index, target: nil
                    )
                    break steps
                }
            }
            let read = if case .key = step { await keyboardTarget() } else {
                await readTarget(of: step, targets: end.targets, appName: appName)
            }
            #if WIELD_TEST_HOOKS
            let delay = targetReadDelay
            // An unstructured task, so the run's cancel does not reach the sleep.
            if delay > 0 { await Task { try? await Task.sleep(for: .seconds(delay)) }.value }
            #endif
            guard !Task.isCancelled else {
                cancelled = true
                break
            }
            let target: StepTarget?
            // The point goes to the gate's Wield window check only when the window server could
            // not say whose window is on top there.
            var windowCheckPoint: CGPoint?
            let focus: FocusPin? = if case let .focus(_, pin) = read { pin } else { nil }
            switch read {
            case let .target(found):
                target = found
            case let .focus(found, _):
                target = found
            case let .pointTarget(found, _, hitTestFailed):
                target = found
                windowCheckPoint = hitTestFailed ? step.point : nil
            case .wieldOnTop:
                end.halt = .pause(.wieldWindow)
                break steps
            case .wieldHasKeys:
                // The user is not asked to approve a key into Wield.
                end.halt = .pause(.wieldHasKeys)
                break steps
            case let .failed(failure):
                _ = await record(
                    StepOutcome(result: .failed(reason: failure.reason), note: StepNote(kind: step.logName, check: failure.check)),
                    at: index, target: nil
                )
                break steps
            }
            switch await gate(index, step, target, windowCheckPoint) {
            case .go:
                break
            case let .halt(halt):
                end.halt = halt
                break steps
            case let .fail(reason, check):
                _ = await record(
                    StepOutcome(result: .failed(reason: reason), note: StepNote(kind: step.logName, check: check)),
                    at: index, target: target
                )
                break steps
            }
            // A closure already on the queue runs even after a cancel, so the send is the
            // last point where a Stop can keep a step from starting.
            guard !Task.isCancelled else {
                cancelled = true
                break
            }
            // The control or element the point read found, which a coordinate step judges by.
            let element: AXElementBox? = if case let .pointTarget(_, element, _) = read { element } else { nil }
            if let point = step.point {
                switch await pointerArrived(at: point, step: step, index: index, read: target, at: element, gate: gate) {
                case .same:
                    break
                case let .halt(halt):
                    end.halt = halt
                    break steps
                case let .fail(reason, check):
                    _ = await record(
                        StepOutcome(result: .failed(reason: reason), note: StepNote(kind: step.logName, check: check)),
                        at: index, target: target
                    )
                    break steps
                case .cancelled:
                    cancelled = true
                    break steps
                }
            }
            #if WIELD_TEST_HOOKS
            let startDelay = stepStartDelay
            if startDelay > 0 {
                stepStartWaitsLock.withLock { $0 += 1 }
                // An unstructured task, so the run's cancel does not reach the sleep.
                await Task { try? await Task.sleep(for: .seconds(startDelay)) }.value
            }
            #endif
            let outcome: StepOutcome
            switch step {
            case let .replace(text):
                outcome = await onQueue(with: end.targets, kind: step.logName) { targets in
                    self.replace(with: text, edit: targets.edit, appName: appName)
                }
            case let .press(id):
                let judged = target?.labels ?? []
                var pressed = await onQueue(with: end.targets, kind: step.logName) { targets in
                    self.press(id, judged: judged, targets: targets, appName: appName)
                }
                if pressed.note.check == "press-action", await MainActor.run(body: { Permissions.inputPostingGranted }),
                   let targets = end.targets {
                    // The control lists no press action, or refused it: click its centre.
                    switch await clickInstead(
                        id, of: step, at: index, target: target, targets: targets, appName: appName, gate: gate
                    ) {
                    case let .done(clicked):
                        pressed = clicked
                    case let .halt(halt):
                        end.halt = halt
                        break steps
                    case .cancelled:
                        cancelled = true
                        break steps
                    }
                }
                outcome = pressed
            case let .type(text, id?):
                outcome = await onQueue(with: end.targets, kind: step.logName) { targets in
                    self.type(text, intoControl: id, targets: targets, appName: appName)
                }
            case let .type(text, nil):
                outcome = await onQueue(with: end.targets, kind: step.logName) { targets in
                    self.typeAtFocus(text, held: focus, targets: targets, appName: appName)
                }
            case let .click(point):
                guard let clicked = await Self.click(at: point) else {
                    cancelled = true
                    break steps
                }
                outcome = clicked
            case .look:
                // The loop takes the screenshot after the batch. The step posts nothing.
                outcome = StepOutcome(result: .done(via: .screen), note: StepNote(kind: "look").via(.screen))
            case let .typeAt(text, point):
                // The gate refuses a typeAt with no target, so this guard only keeps the type honest.
                guard let target else {
                    outcome = StepOutcome(
                        result: .failed(reason: "Wield found no window at \(StepRisk.spot(point)), so Wield did not type there."),
                        note: StepNote(kind: "typeAt", check: "no-window")
                    )
                    break
                }
                guard let clicked = await Self.click(at: point) else {
                    cancelled = true
                    break steps
                }
                guard case .done = clicked.result else {
                    outcome = StepOutcome(result: clicked.result, note: StepNote(kind: "typeAt", check: clicked.note.check))
                    break
                }
                switch await waitForFieldFocus(of: target, at: element, point: point, in: target.appPID) {
                case .found:
                    // The click posted, so a failure from here on comes after the step acted.
                    var typed = await Self.type(text, into: target.appPID)
                    typed.acted = true
                    outcome = typed
                case .cancelled:
                    outcome = Self.typingStopped(.cancelled, typed: 0, of: text.count)
                case .wieldHasKeys:
                    outcome = Self.typingStopped(.wieldHasKeys, typed: 0, of: text.count)
                case .timedOut:
                    // A field can have the keyboard and still fail the checks, such as one Wield
                    // cannot place at the point, so the reason claims only what Wield found.
                    let reason = """
                        Wield clicked \(StepRisk.spot(point)) in \(target.appName), but found no text field there that \
                        has the keyboard and that Wield may type into, so Wield did not type.
                        """
                    var failed = StepOutcome(result: .failed(reason: reason), note: StepNote(kind: "typeAt", check: "no-field-focus"))
                    failed.acted = true
                    _ = await record(failed, at: index, target: target)
                    break steps
                }
            case let .key(key, modifiers):
                var note = StepNote(kind: "key")
                // keyboardTarget reads the focus for every key step that reaches here.
                guard let focus else {
                    note.check = "no-key-app"
                    outcome = StepOutcome(result: .failed(reason: Self.noKeyApp), note: note)
                    break
                }
                if await !onQueue({ self.focusHeld(focus) }) {
                    note.check = "focus-changed"
                    outcome = StepOutcome(result: .failed(reason: Self.focusChanged), note: note)
                    break
                }
                do throws(InputPoster.Failure) {
                    switch try await InputPoster.press(key, modifiers: modifiers, into: focus.pid) {
                    case nil:
                        break
                    case .wieldHasKeys:
                        end.halt = .pause(.wieldHasKeys)
                        break steps
                    case .cancelled:
                        cancelled = true
                        break steps
                    }
                    outcome = StepOutcome(result: .done(via: .keyboard), note: note.via(.keyboard))
                } catch {
                    note.check = error.check
                    outcome = StepOutcome(result: .failed(reason: error.reason), note: note)
                }
            case let .scroll(point, lines):
                var note = StepNote(kind: "scroll")
                do throws(InputPoster.Failure) {
                    if try await InputPoster.scroll(at: point, lines: lines) == .cancelled {
                        cancelled = true
                        break steps
                    }
                    outcome = StepOutcome(result: .done(via: .pointer), note: note.via(.pointer))
                } catch {
                    note.check = error.check
                    outcome = StepOutcome(result: .failed(reason: error.reason), note: note)
                }
            }
            afterPress = if case .press = step { PressFocus(before: outcome.focusBeforePress) } else { nil }
            if let moved = outcome.movedEdit { end.targets?.edit = moved }
            guard await record(outcome, at: index, target: target) else { break }
            switch outcome.typingStop {
            case nil:
                break
            case .cancelled:
                cancelled = true
                break steps
            case .wieldHasKeys:
                end.halt = .pause(.wieldHasKeys)
                break steps
            }
        }
        end.afterPress = afterPress
        let kinds = steps[first...].map(\.logName).joined(separator: ",")
        // A step whose failure became the pause did not run.
        let ran = notes.filter { !$0.pausedByCancel }.count
        let outcome = notes.firstIndex { $0.failed }.map { "failed step \(first + $0 + 1)" }
            ?? (end.halt != nil ? "halted before step \(first + ran + 1)" : nil)
            ?? (cancelled ? "stopped before step \(first + ran + 1)" : "all done")
        let details = notes.map(\.logLine).joined(separator: " ")
        Log.app.notice("""
            action-run steps=\(steps.count - first, privacy: .public) kinds=\(kinds, privacy: .public) \
            outcome=\(outcome, privacy: .public) \(details, privacy: .public)
            """)
        return end
    }

    /// Runs an Accessibility step on the reader queue. A dragged region has no targets, and the
    /// parser refuses an Accessibility step there, so a nil fails the step as a missing control.
    private func onQueue(
        with targets: ActionTargets?, kind: String, _ body: @escaping @Sendable (ActionTargets) -> StepOutcome
    ) async -> StepOutcome {
        guard let targets else {
            return StepOutcome(result: .failed(reason: Self.noSuchControl), note: StepNote(kind: kind, check: "no-control-target"))
        }
        return await onQueue { body(targets) }
    }

    private enum Fallback {
        case done(StepOutcome)
        case halt(ActionRun.Halt)
        case cancelled
    }

    /// The pointer fallback for a press that Accessibility could not do. It judges the
    /// control's centre as a click judges its point: `pointRead` reads what is there, and the
    /// control that read finds must be the scanned control itself, read as the gate saw it.
    /// That read stops at the nearest control of a kind Wield knows, so a control nested at
    /// the centre, or a window over it, is what it finds, and the click does not post. Wield
    /// reads the centre before the pointer moves and again with the pointer there, and asks
    /// the gate before each: a control can change its label when the pointer arrives.
    private func clickInstead(
        _ id: Int, of step: ActionStep, at index: Int, target: StepTarget?, targets: ActionTargets, appName: String,
        gate: @MainActor @Sendable (Int, ActionStep, StepTarget?, CGPoint?) async -> Gate
    ) async -> Fallback {
        var note = StepNote(kind: "press")
        func failed(_ reason: String, check: String) -> Fallback {
            note.check = check
            return .done(StepOutcome(result: .failed(reason: reason), note: note))
        }
        guard let target, let control = targets.controls[id]?.element,
              let centre = await onQueue({ self.frame(of: control.element).map { CGPoint(x: $0.midX, y: $0.midY) } })
        else { return failed(Self.noSuchControl, check: "no-control-target") }
        func mismatch(_ found: PointerRead, pointerThere: Bool) -> String? {
            target.pressMismatch(found.target, sameControl: found.element == control, pointerAt: pointerThere ? centre : nil)
        }
        let before = await onQueue { PointerRead(self.pointRead(at: centre)) }
        guard !Task.isCancelled else { return .cancelled }
        if before.wieldOnTop { return .halt(.pause(.wieldWindow)) }
        if let why = mismatch(before, pointerThere: false) {
            Log.app.notice("pointer-press before=\(why, privacy: .public)")
            return failed(Self.notTheControl, check: "covered")
        }
        // The read matched the gate's target in every field but the frame, and the gate does
        // not judge a press by its frame, so the gate sees the target it judged, and an
        // approval of that target still holds.
        switch await gate(index, step, target, centre) {
        case .go:
            break
        case let .halt(halt):
            return .halt(halt)
        case let .fail(reason, check):
            return failed(reason, check: check)
        }
        // A type with no control after this press needs the focus from before the click, so it
        // types only into a field that the click focused.
        let focusBefore = await onQueue { self.focusedElement(in: targets.pid).map(AXElementBox.init) }
        do throws(InputPoster.Failure) {
            if try await InputPoster.move(to: centre) == .cancelled { return .cancelled }
        } catch {
            return failed(error.reason, check: error.check)
        }
        // Read the centre again with the pointer there, up to `rereadAttempts` times, and click
        // right after a read that still shows the control.
        try? await Task.sleep(for: Self.pointerSettle)
        let outcome = await Reread.untilMatch(
            attempts: Self.rereadAttempts,
            read: { await self.onQueue { PointerRead(self.pointRead(at: centre)) } },
            matches: { found in
                guard let why = mismatch(found, pointerThere: true) else { return true }
                Log.app.notice("pointer-reread press=\(why, privacy: .public)")
                return false
            },
            stops: \.wieldOnTop,
            isCancelled: { Task.isCancelled },
            pause: { try? await Task.sleep(for: Self.rereadGap) }
        )
        switch outcome {
        case .matched:
            break
        case .stopped:
            return .halt(.pause(.wieldWindow))
        case .changed:
            return failed(Self.changedUnderPointer(at: centre, verb: "click"), check: "changed-under-pointer")
        case .cancelled:
            return .cancelled
        }
        guard !Task.isCancelled else { return .cancelled }
        switch await gate(index, step, target, centre) {
        case .go:
            break
        case let .halt(halt):
            return .halt(halt)
        case let .fail(reason, check):
            return failed(reason, check: check)
        }
        guard let clicked = await Self.click(at: centre) else { return .cancelled }
        guard case .done = clicked.result else { return .done(clicked) }
        return .done(StepOutcome(
            result: .done(via: .pointerInstead), note: note.via(.pointerInstead), focusBeforePress: focusBefore
        ))
    }

    private static let notTheControl = "Something else is at the control's centre, so Wield did not click it."

    private static func type(_ text: String, into app: pid_t) async -> StepOutcome {
        var note = StepNote(kind: "typeAt")
        do throws(InputPoster.Failure) {
            let (typed, stop) = try await InputPoster.type(text, into: app)
            if let stop { return typingStopped(stop, typed: typed, of: text.count) }
            note.via = .keyboard
            return StepOutcome(result: .done(via: .keyboard), note: note)
        } catch {
            note.check = error.check
            return StepOutcome(result: .failed(reason: error.reason), note: note)
        }
    }

    /// A typeAt that a pause, a stop, or a Wield key window cut short. It is not a failure.
    private static func typingStopped(_ stop: InputPoster.Stop, typed: Int, of total: Int) -> StepOutcome {
        var note = StepNote(kind: "typeAt")
        note.typing = "stop=\(stop) typed=\(typed)/\(total)"
        var outcome = StepOutcome(result: .interrupted(typed: typed, of: total), note: note)
        outcome.typingStop = stop
        return outcome
    }

    /// How a coordinate step's point read after the pointer arrived there.
    private enum PointerCheck {
        /// The same target, and the gate still lets the step go.
        case same
        case halt(ActionRun.Halt)
        case fail(reason: String, check: String)
        case cancelled
    }

    /// Time for the app under the point to act on the pointer's arrival before Wield reads the
    /// point again.
    private static let pointerSettle: Duration = .milliseconds(50)
    /// How many times Wield reads the point after the pointer arrived, and the wait between
    /// reads, before it calls the point changed. A page can redraw for a moment as the
    /// pointer arrives, and one read can fail under load.
    private static let rereadAttempts = 3
    private static let rereadGap: Duration = .milliseconds(100)

    /// One read of a coordinate step's point after the pointer arrived.
    private struct PointerRead: Equatable {
        let target: StepTarget?
        let element: AXElementBox?
        let hitTestFailed: Bool
        let wieldOnTop: Bool

        init(_ read: TargetRead) {
            switch read {
            case let .pointTarget(found, element, hitTestFailed):
                (target, self.element, self.hitTestFailed, wieldOnTop) = (found, element, hitTestFailed, false)
            case .wieldOnTop: (target, element, hitTestFailed, wieldOnTop) = (nil, nil, false, true)
            case .wieldHasKeys, .target, .focus, .failed: (target, element, hitTestFailed, wieldOnTop) = (nil, nil, false, false)
            }
        }
    }

    /// Moves the pointer onto a coordinate step's point, then reads the point again and asks the
    /// gate again. A page can put something else under the pointer when the pointer arrives,
    /// so the step's button or wheel event posts only right after a read that matches `first`,
    /// within `rereadAttempts` reads. A read matches when it equals `first`, or when it found
    /// `firstElement` again and only the frame differs, as a hover style can make it. That
    /// element is the control the read found, so a hover that adds a child inside the control
    /// still matches, and a different control under the point never does. A Stop or a pause
    /// during the wait or the reads keeps the step from posting.
    private func pointerArrived(
        at point: CGPoint, step: ActionStep, index: Int, read first: StepTarget?, at firstElement: AXElementBox?,
        gate: @MainActor @Sendable (Int, ActionStep, StepTarget?, CGPoint?) async -> Gate
    ) async -> PointerCheck {
        do throws(InputPoster.Failure) {
            if try await InputPoster.move(to: point) == .cancelled { return .cancelled }
        } catch {
            return .fail(reason: error.reason, check: error.check)
        }
        try? await Task.sleep(for: Self.pointerSettle)
        let verb = if case .scroll = step { "scroll" } else { "click" }
        let outcome = await Reread.untilMatch(
            attempts: Self.rereadAttempts,
            read: { await self.onQueue { PointerRead(self.pointRead(at: point)) } },
            matches: { found in
                let matched = switch (first, found.target) {
                case (nil, nil): true
                case let (first?, second?):
                    first.matchesAfterPointerArrived(second, sameElement: firstElement != nil && found.element == firstElement)
                case (nil, _?), (_?, nil): false
                }
                guard !matched else { return true }
                Log.app.notice("""
                    pointer-reread changed=\(Self.changedFields(first, found.target), privacy: .public) \
                    hitTestFailed=\(found.hitTestFailed, privacy: .public)
                    """)
                return false
            },
            stops: \.wieldOnTop,
            isCancelled: { Task.isCancelled },
            pause: { try? await Task.sleep(for: Self.rereadGap) }
        )
        let windowCheckPoint: CGPoint?
        switch outcome {
        case let .matched(found):
            windowCheckPoint = found.hitTestFailed ? point : nil
        case .stopped:
            return .halt(.pause(.wieldWindow))
        case .changed:
            return .fail(reason: Self.changedUnderPointer(at: point, verb: verb), check: "changed-under-pointer")
        case .cancelled:
            return .cancelled
        }
        guard !Task.isCancelled else { return .cancelled }
        // The match leaves only the frame free, so the gate sees the target it approved.
        switch await gate(index, step, first, windowCheckPoint) {
        case .go:
            break
        case let .halt(halt):
            return .halt(halt)
        case let .fail(reason, check):
            return .fail(reason: reason, check: check)
        }
        return Task.isCancelled ? .cancelled : .same
    }

    /// The names of the fields that differ between two reads, for the log. It names no label.
    private static func changedFields(_ first: StepTarget?, _ second: StepTarget?) -> String {
        guard let first, let second else { return "read first=\(first != nil) second=\(second != nil)" }
        let fields: [(String, Bool)] = [
            ("app", first.appPID == second.appPID), ("kind", first.kind == second.kind), ("label", first.label == second.label),
            ("labels", first.labels == second.labels),
            ("secure", first.isSecure == second.isSecure), ("takesText", first.takesText == second.takesText),
            ("frame", first.frame == second.frame), ("place", first.place == second.place),
        ]
        let kinds = "kind \(first.kind.map { "\($0)" } ?? "none")>\(second.kind.map { "\($0)" } ?? "none")"
        let places = "place \(placeName(first.place))>\(placeName(second.place))"
        return fields.filter { !$0.1 }.map(\.0).joined(separator: ",") + " " + kinds + " " + places
    }

    private static func placeName(_ place: StepTarget.Place) -> String {
        switch place {
        case .unread: "unread"
        case .native: "native"
        case .web: "web"
        }
    }

    private static func changedUnderPointer(at point: CGPoint, verb: String) -> String {
        "What is at \(StepRisk.spot(point)) changed when the pointer moved there, so Wield did not \(verb)."
    }

    /// The click's outcome, or nil when a cancel kept the mouse down from posting.
    private static func click(at point: CGPoint) async -> StepOutcome? {
        var note = StepNote(kind: "click")
        do throws(InputPoster.Failure) {
            if try await InputPoster.click(at: point) == .cancelled { return nil }
            note.via = .pointer
            return StepOutcome(result: .done(via: .pointer), note: note)
        } catch {
            note.check = error.check
            return StepOutcome(result: .failed(reason: error.reason), note: note)
        }
    }

    /// Reads what a step will act on, right before the gate.
    private func readTarget(of step: ActionStep, targets: ActionTargets?, appName: String) async -> TargetRead {
        await onQueue {
            let watch = Stopwatch("target-read", quiet: true)
            defer { watch.stop() }
            switch step {
            case .replace:
                // The edit field, read as a text step at a point or at the focus reads it, so an
                // approval of one covers the others. Capture gives Wield's own windows no edit
                // target, so the gate's own-window rule is a second guard here.
                guard let targets else { return .target(nil) }
                guard let field = targets.edit?.element.element else {
                    return .target(StepTarget.unread(appPID: targets.pid, appName: appName))
                }
                return .target(self.describeTarget(field, pid: targets.pid, appName: appName).target)
            case let .press(id), let .type(_, id?):
                guard let targets else { return .failed(StepFailure(Self.noSuchControl, check: "no-control-target")) }
                return self.controlTarget(id, targets: targets, appName: appName)
            case .type(_, nil):
                guard let targets else { return .failed(StepFailure(Self.noSuchControl, check: "no-control-target")) }
                return self.focusRead(of: targets.pid)
            case let .click(point), let .typeAt(_, point), let .scroll(point, _):
                return self.pointRead(at: point)
            case .look:
                return .target(nil)
            case .key:
                // `run` reads a key's target with `keyboardTarget()`, which needs the main actor.
                return .target(nil)
            }
        }
    }

    /// A coordinate step's target read. The window server's hit test comes first. It skips
    /// windows that let clicks through, which the window list cannot tell apart: the tree
    /// print found screencaptureui keeping a full-screen window at layer 24, above every app
    /// window, that takes no clicks. Wield's own window on top of the point is its own answer:
    /// the gate pauses there, and a pop-up of another app above Wield's window is not
    /// mistaken for Wield. With no hit-test answer, the topmost other window in the window
    /// list names the app.
    private func pointRead(at point: CGPoint) -> TargetRead {
        var hit: AXUIElement?
        var pid: pid_t = 0
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
           let hit, AXUIElementGetPid(hit, &pid) == .success {
            guard pid != ownPID else { return .wieldOnTop }
            let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "the app"
            let (target, control) = describeTarget(hit, pid: pid, appName: appName)
            return .pointTarget(target, element: AXElementBox(element: control ?? hit), hitTestFailed: false)
        }
        let (target, element) = windowListTarget(at: point)
        return .pointTarget(target, element: element, hitTestFailed: true)
    }

    private func windowListTarget(at point: CGPoint) -> (StepTarget?, AXElementBox?) {
        guard let window = topWindow(at: point) else { return (nil, nil) }
        var found: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(appElement(for: window.pid), Float(point.x), Float(point.y), &found)
        guard error == .success, let found else { return (StepTarget.unread(appPID: window.pid, appName: window.name), nil) }
        let (target, control) = describeTarget(found, pid: window.pid, appName: window.name)
        return (target, AXElementBox(element: control ?? found))
    }

    /// The app's focused element and what Wield read there. A step that acts at the focus
    /// acts only while the same element still has it, so it never reaches an element the
    /// gate did not see.
    private func focusRead(of pid: pid_t) -> TargetRead {
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "the app"
        guard let focused = focusedElement(in: pid) else {
            return .focus(StepTarget.unread(appPID: pid, appName: appName), FocusPin(pid: pid, element: nil))
        }
        return .focus(describeTarget(focused, pid: pid, appName: appName).target, FocusPin(pid: pid, element: AXElementBox(element: focused)))
    }

    /// True while the app's focused element is the one `pin` holds. Two failed reads match, so
    /// a step the user approved with no element read still runs at no element.
    private func focusHeld(_ pin: FocusPin) -> Bool {
        let now = focusedElement(in: pin.pid)
        switch (now, pin.element) {
        case (nil, nil): return true
        case let (now?, held?): return CFEqual(now, held.element)
        default: return false
        }
    }

    /// Walks up from the hit element to the nearest kind Wield knows, within `editAncestorLimit`
    /// parents, and reads its label the way the scan does. Returns that control's element too,
    /// nil when the walk found none or a read failed.
    ///
    /// A failed read on that walk of an attribute the gate uses makes the target `unread`: a
    /// role, subrole, or label that Wield could not read could hide a password field or a
    /// Delete button. `NodeFields.gateUnread(asControlOf:)` names those attributes, and
    /// `controlLabels` fails on a failed read of the control's child text.
    private func describeTarget(_ hit: AXUIElement, pid: pid_t, appName: String) -> (target: StepTarget, control: AXUIElement?) {
        beginFailedReads()
        let unread = (target: StepTarget.unread(appPID: pid, appName: appName), control: AXUIElement?.none)
        guard let hitFields = readFields(of: hit).fields, !hitFields.kindUnread else {
            logUnread("hit-fields")
            return unread
        }
        var control: (element: AXUIElement, kind: PointControl.Kind, fields: NodeFields)?
        var current = hit
        var fields = hitFields
        for _ in 0...Self.editAncestorLimit {
            if let role = fields.role, let kind = Self.kind(ofRole: role) {
                guard !fields.gateUnread(asControlOf: kind) else {
                    logUnread("control-fields")
                    return unread
                }
                control = (current, kind, fields)
                break
            }
            let parent: AXUIElement?
            switch read(current, kAXParentAttribute).map(Self.axElement) {
            case .failed:
                logUnread("kind-walk-parent")
                return unread
            case .none: parent = nil
            case let .value(found): parent = found
            }
            guard
                let parent,
                string(parent, kAXRoleAttribute) != kAXWindowRole,
                string(parent, kAXRoleAttribute) != kAXApplicationRole
            else { break }
            current = parent
            guard let parentFields = readFields(of: parent).fields, !parentFields.failed.contains(kAXRoleAttribute) else {
                logUnread("kind-walk-fields")
                return unread
            }
            fields = parentFields
        }
        let isSecure = hitFields.subrole == kAXSecureTextFieldSubrole || control?.fields.subrole == kAXSecureTextFieldSubrole
        var labels: [String] = []
        if let control {
            guard let read = controlLabels(of: control.element, kind: control.kind, fields: control.fields) else {
                logUnread("child-text")
                return unread
            }
            labels = read
        }
        let target = StepTarget(
            appPID: pid,
            appName: appName,
            kind: control?.kind,
            label: labels.first,
            labels: labels,
            isSecure: isSecure,
            takesText: editableElement(from: hit).map(takesText) ?? false,
            frame: control.map { frame(of: $0.element) } ?? frame(of: hit),
            place: place(of: hit)
        )
        return (target, control?.element)
    }

    /// Where the element sits: in a web page, outside any, or `unread` when a read on the
    /// way failed. `TargetPlace` holds the walk.
    private func place(of element: AXUIElement) -> StepTarget.Place {
        let place = TargetPlace.place(
            of: element, limit: Self.webAreaAncestorLimit,
            role: { self.read($0, kAXRoleAttribute).map { $0 as? String } },
            parent: { self.read($0, kAXParentAttribute).map(Self.axElement) },
            children: { self.read($0, kAXChildrenAttribute).map { $0 as? [AXUIElement] } },
            page: pageAddress(of:)
        )
        if place == .unread { logUnread("place") }
        return place
    }

    /// The web area's address with no fragment. WebKit reports a URL; a string is taken too.
    private func pageAddress(of webArea: AXUIElement) -> String? {
        switch copy(webArea, kAXURLAttribute) {
        case let url as URL: StepTarget.page(from: url)
        case let text as String: URL(string: text).map(StepTarget.page(from:))
        default: nil
        }
    }

    /// The scanned control, read again: a change since the scan fails the step here.
    private func controlTarget(_ id: Int, targets: ActionTargets, appName: String) -> TargetRead {
        beginFailedReads()
        guard let control = targets.controls[id], let kind = Self.kind(ofRole: control.role) else {
            return .failed(StepFailure(Self.noSuchControl, check: "no-control-target"))
        }
        let labels: [String]
        do throws(StepFailure) {
            labels = try checkedFields(of: control, kind: kind, name: Self.cardName(of: control, kind: kind), appName: appName).labels
        } catch {
            return .failed(error)
        }
        let element = control.element.element
        return .target(StepTarget(
            appPID: targets.pid,
            appName: appName,
            kind: kind,
            label: control.fullLabel,
            labels: labels,
            isSecure: false,
            takesText: takesText(element),
            frame: frame(of: element),
            place: place(of: element)
        ))
    }

    /// True for an editable element that holds typed text: a string value or a selection.
    /// A slider's value is settable too, but it is a number with no selection.
    private func takesText(_ element: AXUIElement) -> Bool {
        isEditable(element) && (copy(element, kAXValueAttribute) is String || copy(element, kAXSelectedTextRangeAttribute) != nil)
    }

    /// The topmost window at the point, at any layer, from a fresh window list. It skips
    /// Wield's own windows and never touches the cache `hit(at:)` keeps for hover, because a
    /// step can open a window less than that cache's lifetime before the next step.
    private func topWindow(at point: CGPoint) -> (pid: pid_t, name: String)? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard
                let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0.01,
                let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                bounds.contains(point)
            else { continue }
            let name = info[kCGWindowOwnerName as String] as? String
                ?? NSRunningApplication(processIdentifier: pid)?.localizedName ?? "the app"
            return (pid, name)
        }
        return nil
    }

    /// Polls the app's focused element after a press, one short read closure per poll, so the
    /// reader queue stays free between polls.
    private func waitForNewField(after before: AXElementBox?, targets: ActionTargets) async -> FocusWait {
        for poll in 1...Self.focusPollCount {
            guard !Task.isCancelled else { return .cancelled }
            if await onQueue({ self.hasNewFocusedField(after: before, targets: targets) }) { return .found }
            if poll < Self.focusPollCount { try? await Task.sleep(for: Self.focusPollInterval) }
        }
        // A timeout after a cancel during the last poll is the run's pause: `run` records it.
        return .timedOut
    }

    /// Polls until the app that gets key events is the target app and its focused element is
    /// a field the typeAt at `point`, judged as `judged` and read at `element`, may type into.
    /// A field that already had focus passes on the first poll.
    private func waitForFieldFocus(
        of judged: StepTarget, at element: AXElementBox?, point: CGPoint, in pid: pid_t
    ) async -> FieldFocusWait {
        for poll in 1...Self.focusPollCount {
            guard !Task.isCancelled else { return .cancelled }
            let holder = await keyboardApp()
            if holder == ownPID { return .wieldHasKeys }
            if holder == pid, await onQueue({ self.focusTakesTypeAt(judged, at: element, point: point, in: pid) }) { return .found }
            if poll < Self.focusPollCount { try? await Task.sleep(for: Self.focusPollInterval) }
        }
        return Task.isCancelled ? .cancelled : .timedOut
    }

    private static let noKeyApp = "Wield cannot tell which app has the keyboard, so Wield did not press the key."

    /// A key step's target: the focused element of the app that gets key events. With Wield
    /// holding the keyboard the run pauses, and with no app the step fails before the gate.
    private func keyboardTarget() async -> TargetRead {
        guard let pid = await keyboardApp() else {
            return .failed(StepFailure(Self.noKeyApp, check: "no-key-app"))
        }
        if pid == ownPID { return .wieldHasKeys }
        return await onQueue { self.focusRead(of: pid) }
    }

    /// The app that gets key events: Wield while one of its windows is key, else the frontmost
    /// app. E4 found that the system-wide focused application read fails with cannotComplete
    /// at once, while the frontmost app was named, so this reads the frontmost app.
    private func keyboardApp() async -> pid_t? {
        let own = ownPID
        return await MainActor.run {
            if NSApp.windows.contains(where: \.isKeyWindow) { return own }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
    }

    /// True when the app's focused element takes text and `StepTarget.typeAtMayType` lets the
    /// typeAt type into it. `sameElement` is true when it is the editable element the point read
    /// found, which `describeTarget` judged `takesText` by. That element needs no second read for
    /// a target that takes text, and any other target judges the focused element's read. For a
    /// target that takes no text, a hit test at the point must also find the focused field, or
    /// an element in its window, as `FieldAtPoint` decides.
    private func focusTakesTypeAt(_ judged: StepTarget, at element: AXElementBox?, point: CGPoint, in pid: pid_t) -> Bool {
        guard let focused = focusedElement(in: pid), takesText(focused) else { return false }
        let field = element.flatMap { editableElement(from: $0.element) }
        let sameElement = field.map { CFEqual($0, focused) } ?? false
        let read = sameElement && judged.takesText ? nil : describeTarget(focused, pid: pid, appName: judged.appName).target
        guard judged.typeAtMayType(into: read, sameElement: sameElement, at: point) else { return false }
        return judged.takesText || fieldAtPoint(focused, at: point)
    }

    /// True when the window server's hit test at `point` finds `focused`, or an element in its
    /// window. A failed hit test is no match, so Wield never falls back to the app's own hit
    /// test, which can find a field under another app's window.
    private func fieldAtPoint(_ focused: AXUIElement, at point: CGPoint) -> Bool {
        var hit: AXUIElement?
        let found = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success ? hit : nil
        return FieldAtPoint.holds(
            focused, hit: found, field: editableElement(from:), window: { self.element($0, kAXWindowAttribute) },
            same: { CFEqual($0, $1) }
        )
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// Picks the range a `replace` writes over: a selection that overlaps the pointed paragraph,
    /// else that paragraph, else the whole value. `pointedIndex` counts offsets in the pointed
    /// element's value, so an ancestor edit element never gets a paragraph.
    private func findEdit(for target: HoverTarget) -> EditFinding {
        let pointed = target.element.element
        guard let element = editableElement(from: pointed), let count = characterCount(of: element) else {
            return .notEditable
        }
        let paragraph = CFEqual(element, pointed)
            ? target.pointedIndex.flatMap { self.paragraph(around: $0, in: element, valueLength: count) }
            : nil
        let selection = range(copy(element, kAXSelectedTextRangeAttribute))
            .map { NSRange(location: $0.location, length: $0.length) }
            .flatMap { $0.length > 0 ? $0 : nil }

        let editRange: NSRange
        switch (paragraph, selection) {
        case let (nil, selected?):
            editRange = selected
        case let (.range(found)?, selected?) where NSIntersectionRange(found, selected).length > 0,
             let (.cut(found)?, selected?) where NSIntersectionRange(found, selected).length > 0:
            editRange = selected
        case let (.range(found)?, _):
            editRange = found
        case (.cut?, _):
            return .tooLong
        case (nil, nil):
            guard count <= Self.textLimit else { return .tooLong }
            editRange = NSRange(location: 0, length: count)
        }

        let around = FieldSnapshot.readRange(around: editRange, fieldLength: count)
        guard
            let read = text(of: element, in: around),
            let snapshot = FieldSnapshot(read: read, in: around, around: editRange, fieldLength: count),
            let text = snapshot.text(in: editRange)
        else { return .notEditable }
        let trimmed = TextFlattening.trimmedRange(text, location: editRange.location)
        let length = trimmed.text.utf16.count
        guard length <= Self.textLimit else { return .tooLong }
        return .range(EditTarget(
            element: AXElementBox(element: element),
            location: trimmed.location,
            length: length,
            original: trimmed.text,
            snapshot: snapshot
        ))
    }

    private func paragraph(around index: Int, in element: AXUIElement, valueLength: Int) -> EditRange.Paragraph? {
        let start = max(0, index - Self.paragraphReadRadius)
        let end = min(valueLength, index + Self.paragraphReadRadius)
        guard end > start, let read = text(of: element, in: NSRange(location: start, length: end - start)) else {
            return nil
        }
        return EditRange.paragraph(around: index, in: read, textStart: start, valueLength: valueLength)
    }

    /// Lists the controls in the pointed element's subtree, the pointed element included,
    /// depth first. The limits are checked between AX calls, and a stop cuts the list.
    private func scanControls(from root: AXUIElement) -> ControlScan {
        let watch = Stopwatch("control-scan")
        defer { watch.stop() }
        let started = ContinuousClock.now
        var scan = ControlScan()
        var pending = [root]
        while let node = pending.popLast() {
            guard
                scan.controls.count < Self.controlLimit,
                scan.nodesVisited < Self.scanNodeLimit,
                ContinuousClock.now - started < Self.scanTimeBudget
            else {
                scan.listCut = true
                break
            }
            scan.nodesVisited += 1
            guard let fields = readFields(of: node).fields else { continue }
            if let role = fields.role, let kind = Self.kind(ofRole: role), fields.subrole != kAXSecureTextFieldSubrole {
                let fullLabel = controlLabel(of: node, kind: kind, fields: fields)
                let id = scan.controls.count + 1
                scan.controls.append(PointControl(
                    id: id,
                    kind: kind,
                    label: fullLabel.map { TextFlattening.snippet($0, limit: PointControl.labelLimit) }
                ))
                scan.targets[id] = ControlTarget(element: AXElementBox(element: node), role: role, fullLabel: fullLabel)
            }
            pending.append(contentsOf: fields.children.reversed())
        }
        return scan
    }

    /// Every label source of a control, in the order `controlLabel` takes its label from, none
    /// blank, so the first is that label. The gate judges each, because a control can show one
    /// word and name its effect in another source, such as an arrow titled "Send". Nil when the
    /// read of the child text failed, since that text could name a Delete.
    private func controlLabels(of element: AXUIElement, kind: PointControl.Kind, fields: NodeFields) -> [String]? {
        var sources = kind.takesText
            ? [fields.title, fields.description, fields.placeholder]
            : [fields.value, fields.title, fields.description]
        if !kind.takesText {
            switch firstChildText(of: element) {
            case .failed: return nil
            case let .value(text): sources.append(text)
            case .none: break
            }
        }
        return sources.compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The scan's label rule, which `controlLabels` also follows for its first label, so the
    /// check before a control step compares the same label. A control that takes text never
    /// gets a label from its value or child text, because a type changes both. A failed read of
    /// the child text gives no label.
    private func controlLabel(of element: AXUIElement, kind: PointControl.Kind, fields: NodeFields) -> String? {
        let own = (kind.takesText
            ? [fields.title, fields.description, fields.placeholder]
            : [fields.value, fields.title, fields.description])
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if kind.takesText { return own }
        if let own { return own }
        guard case let .value(text) = firstChildText(of: element) else { return nil }
        return text
    }

    private func readFields(of element: AXUIElement) -> (error: AXError, fields: NodeFields?) {
        var raw: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element,
            Self.nodeFieldNames as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &raw
        )
        guard error == .success, let values = raw as? [Any], values.count == Self.nodeFieldNames.count else {
            return (error, nil)
        }
        var failed: Set<String> = []
        for (name, value) in zip(Self.nodeFieldNames, values) {
            guard let failure = Self.failedRead(value) else { continue }
            noteFailedRead(name, failure)
            failed.insert(name)
        }
        return (error, NodeFields(
            role: values[0] as? String,
            subrole: values[1] as? String,
            children: values[2] as? [AXUIElement] ?? [],
            enabled: values[3] as? Bool,
            value: values[4] as? String,
            title: values[5] as? String,
            description: values[6] as? String,
            placeholder: values[7] as? String,
            failed: failed
        ))
    }

    /// The error a multiple-attribute read puts in place of an attribute whose read failed.
    /// Nil for a value, and for an attribute the element does not have or that holds no value.
    private static func failedRead(_ value: Any) -> AXError? {
        let reference = value as CFTypeRef
        guard CFGetTypeID(reference) == AXValueGetTypeID() else { return nil }
        let boxed = reference as! AXValue
        var error = AXError.success
        guard AXValueGetType(boxed) == .axError, AXValueGetValue(boxed, .axError, &error) else { return nil }
        return error != .attributeUnsupported && error != .noValue ? error : nil
    }

    private static func kind(ofRole role: String) -> PointControl.Kind? {
        switch role {
        case kAXButtonRole: .button
        case linkRole: .link
        case kAXCheckBoxRole: .checkBox
        case kAXRadioButtonRole: .radioButton
        case kAXPopUpButtonRole: .popUpButton
        case kAXMenuButtonRole: .menuButton
        case kAXTextFieldRole: .textField
        case kAXTextAreaRole: .textArea
        case kAXComboBoxRole: .comboBox
        default: nil
        }
    }

    /// `judged` holds the label sources the gate judged, which must read the same right before
    /// the press.
    private func press(_ id: Int, judged: [String], targets: ActionTargets, appName: String) -> StepOutcome {
        var note = StepNote(kind: "press")
        guard let control = targets.controls[id], let kind = Self.kind(ofRole: control.role) else {
            note.check = "no-control-target"
            return StepOutcome(result: .failed(reason: Self.noSuchControl), note: note)
        }
        let name = Self.cardName(of: control, kind: kind)
        let element = control.element.element
        let focusBefore = focusedElement(in: targets.pid).map(AXElementBox.init)
        do throws(StepFailure) {
            // The fields come first, so a control that changed or turned disabled never gets
            // the pointer fallback that a missing press action leads to.
            let fields = try checkedFields(of: control, kind: kind, name: name, appName: appName, judged: judged).fields
            guard fields.enabled != false else {
                throw StepFailure("The \(name) is disabled in \(appName), so Wield did not click it.", check: "enabled")
            }
            guard try listsPress(element, appName: appName) else {
                throw StepFailure("The \(name) cannot be clicked by Wield.", check: "press-action")
            }
            let error = AXUIElementPerformAction(element, kAXPressAction as CFString)
            try stopOnFatal(error, appName: appName)
            switch error {
            case .success:
                return StepOutcome(result: .done(via: .accessibility), note: note.via(.accessibility), focusBeforePress: focusBefore)
            case .actionUnsupported:
                throw StepFailure("The \(name) cannot be clicked by Wield.", check: "press-action")
            default:
                throw StepFailure("\(appName) does not let Wield change this.", check: "press-refused")
            }
        } catch {
            note.check = error.check
            return StepOutcome(result: .failed(reason: error.reason), note: note)
        }
    }

    private func type(_ text: String, intoControl id: Int, targets: ActionTargets, appName: String) -> StepOutcome {
        var note = StepNote(kind: "type")
        guard let control = targets.controls[id], let kind = Self.kind(ofRole: control.role) else {
            note.check = "no-control-target"
            return StepOutcome(result: .failed(reason: Self.noSuchControl), note: note)
        }
        let field = control.element.element
        do throws(StepFailure) {
            _ = try checkedFields(of: control, kind: kind, name: Self.cardName(of: control, kind: kind), appName: appName)
            let typed = try typeText(text, into: field, appName: appName, note: &note)
            return StepOutcome(result: .done(via: .accessibility), note: note.via(.accessibility), movedEdit: Self.movedEdit(targets.edit, by: typed, in: field))
        } catch {
            return Self.textStepFailed(error, note: note, appName: appName)
        }
    }

    /// Types into the field that has focus in the pointed window. Wield never searches for a
    /// field, because the card could not name one it found that way.
    private func typeAtFocus(_ text: String, held: FocusPin?, targets: ActionTargets, appName: String) -> StepOutcome {
        var note = StepNote(kind: "type")
        do throws(StepFailure) {
            guard let held, focusHeld(held) else { throw StepFailure(Self.focusChanged, check: "focus-changed") }
            guard let field = held.element?.element, isEditable(field) else {
                throw StepFailure("No text field has focus in \(appName).", check: "no-focused-field")
            }
            guard
                let window = targets.window,
                let fieldWindow = element(field, kAXWindowAttribute),
                CFEqual(fieldWindow, window.element)
            else {
                throw StepFailure("The field with focus is in another window.", check: "other-window")
            }
            let typed = try typeText(text, into: field, appName: appName, note: &note)
            return StepOutcome(result: .done(via: .accessibility), note: note.via(.accessibility), movedEdit: Self.movedEdit(targets.edit, by: typed, in: field))
        } catch {
            return Self.textStepFailed(error, note: note, appName: appName)
        }
    }

    /// A text step's failure. Once a write call returned success, which `note.path` records,
    /// the step counts as acted, and its reason says that Wield may have changed the text: an
    /// app such as Chrome applies the write after the call returns, so a later read can find
    /// the field changed by Wield's own write.
    private static func textStepFailed(_ error: StepFailure, note: StepNote, appName: String) -> StepOutcome {
        var failed = note
        failed.check = error.check
        let wrote = note.path != nil
        let reason = FailedStep.textReason(error.reason, cause: error.cause, wrote: wrote, appName: appName)
        var outcome = StepOutcome(result: .failed(reason: reason), note: failed)
        outcome.acted = wrote
        return outcome
    }

    /// Adds text at the cursor. When the field has selected text, the cursor is its end, so a
    /// field that selects all its text on focus keeps that text.
    private func typeText(
        _ text: String,
        into element: AXUIElement,
        appName: String,
        note: inout StepNote
    ) throws(StepFailure) -> AppliedWrite {
        focus(element)
        let selection = range(copy(element, kAXSelectedTextRangeAttribute))
        let before = try readValue(element, appName: appName)
        let cursor = selection.map { $0.location + $0.length } ?? (before.isEmpty ? 0 : nil)
        guard let cursor, cursor <= before.utf16.count else { throw StepFailure.cursorRefused(appName) }
        let write = NSRange(location: cursor, length: 0)
        let value = try writeText(text, over: write, in: element, before: before, kind: .type, appName: appName, note: &note)
        return AppliedWrite(range: write, length: text.utf16.count, before: before, value: value)
    }

    /// The edit range after a done text step, so a follow-up request edits the text that is in
    /// the field now. Returns nil, which leaves the edit as it was, for a write into another
    /// element or into a field that no longer matched the edit's snapshot before the write. A
    /// `type` never checks the snapshot, so the user can have changed the field since the read,
    /// and the old snapshot then fails the next replace.
    private static func movedEdit(_ edit: EditTarget?, by write: AppliedWrite, in element: AXUIElement) -> EditTarget? {
        guard let edit, CFEqual(edit.element.element, element), edit.snapshot.isHeld(by: write.before) else { return nil }
        let range = EditRange.afterWrite(edit: edit.range, write: write.range, newLength: write.length)
        let value = write.value as NSString
        guard NSMaxRange(range) <= value.length else { return nil }
        let trimmed = TextFlattening.trimmedRange(value.substring(with: range), location: range.location)
        let trimmedRange = NSRange(location: trimmed.location, length: trimmed.text.utf16.count)
        guard let snapshot = FieldSnapshot(of: write.value, around: trimmedRange) else { return nil }
        return EditTarget(
            element: edit.element,
            location: trimmed.location,
            length: trimmed.text.utf16.count,
            original: trimmed.text,
            snapshot: snapshot
        )
    }

    private func hasNewFocusedField(after before: AXElementBox?, targets: ActionTargets) -> Bool {
        guard
            let field = focusedElement(in: targets.pid), isEditable(field),
            let window = targets.window,
            let fieldWindow = element(field, kAXWindowAttribute), CFEqual(fieldWindow, window.element)
        else { return false }
        return before.map { !CFEqual($0.element, field) } ?? true
    }

    private func focusedElement(in pid: pid_t) -> AXUIElement? {
        element(appElement(for: pid), kAXFocusedUIElementAttribute)
    }

    private static let noSuchControl = "Wield found no such control here. Point at it again."
    private static let focusChanged = "What has the keyboard changed after Wield read it, so Wield did not do the step."

    private static func cardName(of control: ControlTarget, kind: PointControl.Kind) -> String {
        "\(kind.noun) \"\(TextFlattening.snippet(control.fullLabel ?? "", limit: PointControl.labelLimit))\""
    }

    /// Reads the control again and throws when its role, subrole, or label differs from the
    /// scan, so a step never uses a control that became another one since the user pointed.
    /// With `judged`, every label source must also read as the gate judged it. Returns its
    /// fields and every label source the gate judges.
    private func checkedFields(
        of control: ControlTarget,
        kind: PointControl.Kind,
        name: String,
        appName: String,
        judged: [String]? = nil
    ) throws(StepFailure) -> (fields: NodeFields, labels: [String]) {
        let element = control.element.element
        let (error, read) = readFields(of: element)
        try stopOnFatal(error, appName: appName)
        let changed = { (part: String) in
            StepFailure("The \(name) in \(appName) changed since you pointed at it, so Wield did not use it.", check: part)
        }
        let unread = StepFailure("Wield could not read the \(name) in \(appName), so Wield did not use it.", check: "unread-control")
        guard let fields = read, !fields.gateUnread(asControlOf: kind) else { throw unread }
        guard let labels = controlLabels(of: element, kind: kind, fields: fields) else { throw unread }
        guard fields.role == control.role else { throw changed("role") }
        guard fields.subrole != kAXSecureTextFieldSubrole else { throw changed("subrole") }
        // The first label source is the scan's label, so one read of the child text serves both.
        guard labels.first == control.fullLabel else { throw changed("label") }
        if let judged, labels != judged { throw changed("label") }
        return (fields, labels)
    }

    // Chrome answers AXPress with success on a web control that lists no press action, and
    // nothing happens. Reading the action names first turns that into a named failure.
    private func listsPress(_ element: AXUIElement, appName: String) throws(StepFailure) -> Bool {
        var names: CFArray?
        let error = AXUIElementCopyActionNames(element, &names)
        try stopOnFatal(error, appName: appName)
        return (names as? [String] ?? []).contains(kAXPressAction)
    }

    private func editableElement(from pointed: AXUIElement) -> AXUIElement? {
        var current = pointed
        for _ in 0...Self.editAncestorLimit {
            if isEditable(current) { return current }
            guard
                let parent = element(current, kAXParentAttribute),
                string(parent, kAXRoleAttribute) != kAXWindowRole,
                string(parent, kAXRoleAttribute) != kAXApplicationRole
            else { return nil }
            current = parent
        }
        return nil
    }

    /// A field whose subrole Wield could not read is not editable here, since it could be a
    /// password field.
    private func isEditable(_ element: AXUIElement) -> Bool {
        isNotSecure(element) && (isSettable(element, kAXValueAttribute) || isSettable(element, kAXSelectedTextAttribute))
    }

    /// True when a fresh read of the subrole shows no password field. A failed read is false,
    /// since the field could be one.
    private func isNotSecure(_ element: AXUIElement) -> Bool {
        switch read(element, kAXSubroleAttribute) {
        case let .value(subrole): return (subrole as? String) != kAXSecureTextFieldSubrole
        case .none: return true
        case .failed:
            logUnread("editable-subrole")
            return false
        }
    }

    private func characterCount(of element: AXUIElement) -> Int? {
        copy(element, kAXNumberOfCharactersAttribute) as? Int ?? string(element, kAXValueAttribute)?.utf16.count
    }

    private func text(of element: AXUIElement, in range: NSRange) -> String? {
        var wanted = CFRange(location: range.location, length: range.length)
        if
            let wantedValue = AXValueCreate(.cfRange, &wanted),
            let text = parameterized(element, kAXStringForRangeParameterizedAttribute, wantedValue) as? String
        {
            return text
        }
        guard let value = string(element, kAXValueAttribute) as NSString?, NSMaxRange(range) <= value.length else {
            return nil
        }
        return value.substring(with: range)
    }

    private func replace(with text: String, edit: EditTarget?, appName: String) -> StepOutcome {
        var note = StepNote(kind: "replace")
        guard let edit else {
            note.check = "no-edit-target"
            return StepOutcome(result: .failed(reason: "Wield found no text to replace here. Point at it again."), note: note)
        }
        let element = edit.element.element
        do throws(StepFailure) {
            // The field can have become a password field since the user pointed at it.
            guard isNotSecure(element) else {
                throw StepFailure("Wield does not change a password field, or a field it cannot tell is not one.", check: "secure-field")
            }
            focus(element)
            let before = try readValue(element, appName: appName)
            guard edit.snapshot.isHeld(by: before) else {
                throw StepFailure("The text changed after you pointed at it. Point at it again.", check: "stale-text")
            }
            if text.utf16.elementsEqual(edit.original.utf16) {
                return StepOutcome(result: .done(via: .accessibility), note: note.via(.accessibility))
            }
            let value = try writeText(
                text,
                over: edit.range,
                in: element,
                before: before,
                kind: .replace(original: edit.original),
                appName: appName,
                note: &note
            )
            let written = AppliedWrite(range: edit.range, length: text.utf16.count, before: before, value: value)
            return StepOutcome(result: .done(via: .accessibility), note: note.via(.accessibility), movedEdit: Self.movedEdit(edit, by: written, in: element))
        } catch {
            return Self.textStepFailed(error, note: note, appName: appName)
        }
    }

    /// Writes `text` over `write` and judges the whole field after each write. Path 1 moves the
    /// selection and writes the selected text. Path 2 writes the whole value, and runs only when
    /// path 1 wrote nothing or changed nothing. A type uses path 2 only in an empty field,
    /// because a value write drops formatting such as a quoted reply. Returns the value that
    /// read as applied.
    private func writeText(
        _ text: String,
        over write: NSRange,
        in element: AXUIElement,
        before: String,
        kind: TextWrite,
        appName: String,
        note: inout StepNote
    ) throws(StepFailure) -> String {
        let expected: String? = switch kind {
        case let .replace(original): original
        case .type: nil
        }
        let valueWriteAllowed = switch kind {
        case .replace: true
        case .type: before.isEmpty
        }
        var path1ChangedNothing = false
        let placed = try selectionPlaced(at: write, in: element, reading: expected, appName: appName)
        if placed {
            let error = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
            try stopOnFatal(error, appName: appName)
            if error == .success {
                note.path = 1
                let after = try readValue(element, appName: appName)
                let verdict = WriteVerdict.compare(before: before, after: after, write: write, text: text)
                note.verdict = verdict
                switch verdict {
                case .applied: return after
                case .unexpected: throw StepFailure.unexpectedResult(appName)
                case .unchanged: path1ChangedNothing = true
                }
            }
        }

        guard valueWriteAllowed, isSettable(element, kAXValueAttribute) else {
            if path1ChangedNothing { throw StepFailure.notTaken(appName) }
            if case .type = kind, !placed { throw StepFailure.cursorRefused(appName) }
            throw StepFailure("\(appName) does not let Wield change this.", check: "not-settable")
        }
        let fresh = try readValue(element, appName: appName)
        guard fresh.utf16.elementsEqual(before.utf16) else { throw StepFailure.changedWhileWorking(appName) }
        var units = Array(before.utf16)
        units.replaceSubrange(write.location..<NSMaxRange(write), with: text.utf16)
        let error = AXUIElementSetAttributeValue(
            element,
            kAXValueAttribute as CFString,
            String(decoding: units, as: UTF16.self) as CFString
        )
        try stopOnFatal(error, appName: appName)
        guard error == .success else {
            // After a path 1 write call returned success, the step failed because the text did
            // not show the change.
            throw StepFailure(
                "\(appName) does not let Wield change this.", check: "value-write-refused",
                cause: StepFailure.notTaken(appName).reason
            )
        }
        note.path = 2
        let after = try readValue(element, appName: appName)
        let verdict = WriteVerdict.compare(before: before, after: after, write: write, text: text)
        note.verdict = verdict
        switch verdict {
        case .applied: return after
        case .unchanged: throw StepFailure.notTaken(appName)
        case .unexpected: throw StepFailure.unexpectedResult(appName)
        }
    }

    /// True when the app moved its selection to `write`, so a selected-text write lands there.
    /// For a non-empty range, the selected text must also read `expected`.
    private func selectionPlaced(
        at write: NSRange,
        in element: AXUIElement,
        reading expected: String?,
        appName: String
    ) throws(StepFailure) -> Bool {
        var wanted = CFRange(location: write.location, length: write.length)
        guard let wantedValue = AXValueCreate(.cfRange, &wanted) else { return false }
        let moved = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, wantedValue)
        try stopOnFatal(moved, appName: appName)
        guard moved == .success else { return false }

        let names = [kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute]
        var raw: CFArray?
        let read = AXUIElementCopyMultipleAttributeValues(
            element,
            names as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &raw
        )
        try stopOnFatal(read, appName: appName)
        guard
            read == .success,
            let values = raw as? [Any], values.count == names.count,
            let placed = range(values[0] as CFTypeRef),
            placed.location == write.location, placed.length == write.length
        else { return false }
        guard let expected, write.length > 0 else { return true }
        guard let selected = values[1] as? String else { return false }
        guard selected.utf16.elementsEqual(expected.utf16) else { throw StepFailure.changedWhileWorking(appName) }
        return true
    }

    private func readValue(_ element: AXUIElement, appName: String) throws(StepFailure) -> String {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        try stopOnFatal(error, appName: appName)
        guard error == .success, let text = value as? String else {
            throw StepFailure(
                "\(appName) does not let Wield read this field, so Wield changed nothing.", check: "value-not-string",
                cause: "\(appName) does not let Wield read this field."
            )
        }
        return text
    }

    // A focus write that the app refuses is not a failure: many fields take a selection and a
    // value without it, and the reads that follow report a real failure.
    private func focus(_ element: AXUIElement) {
        guard isSettable(element, kAXFocusedAttribute) else { return }
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    /// Throws for the AX errors that end a step whatever path it is on. Other errors only
    /// mean that the app does not support one attribute, and the caller decides what follows.
    private func stopOnFatal(_ error: AXError, appName: String) throws(StepFailure) {
        switch error {
        case .apiDisabled:
            throw StepFailure(Permissions.accessibilityNeededToAct, check: "ax-api-disabled")
        case .invalidUIElement:
            throw StepFailure("The element is gone. Point at it again.", check: "ax-element-gone")
        case .cannotComplete:
            throw StepFailure("\(appName) did not respond. The change can still happen.", check: "ax-no-response", cause: "\(appName) did not respond.")
        default:
            return
        }
    }

    private func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private func hit(at point: CGPoint) -> HoverResult {
        guard let window = window(under: point) else { return .nothing }
        var found: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(
            appElement(for: window.pid),
            Float(point.x),
            Float(point.y),
            &found
        )
        if error == .cannotComplete { return .timedOut }
        guard error == .success, let found, let target = describe(found, pid: window.pid) else {
            return .nothing
        }
        return .target(paragraphTarget(in: target, at: point) ?? containerOfWrappedText(target) ?? target)
    }

    // The frame of text that wraps across lines is its bounding box, which also covers
    // the siblings it wraps around. Outlining that box would show more than the text holds.
    private func containerOfWrappedText(_ target: HoverTarget) -> HoverTarget? {
        guard
            target.role == kAXStaticTextRole,
            let parent = element(target.element.element, kAXParentAttribute)
        else { return nil }
        let siblingFrames = children(of: parent)
            .prefix(Self.siblingFrameLimit)
            .filter { !CFEqual($0, target.element.element) }
            .compactMap(frame)
        guard ScreenGeometry.wrapsAround(target.topLeftFrame, siblings: siblingFrames) else { return nil }
        return describe(parent, pid: target.pid)
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard
            let position = copy(element, kAXPositionAttribute).flatMap(axValue),
            AXValueGetValue(position, .cgPoint, &origin),
            let extent = copy(element, kAXSizeAttribute).flatMap(axValue),
            AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func paragraphTarget(in target: HoverTarget, at point: CGPoint) -> HoverTarget? {
        guard target.role == kAXTextAreaRole else { return nil }
        let element = target.element.element
        var location = point
        guard
            let position = AXValueCreate(.cgPoint, &location),
            let hit = range(parameterized(element, kAXRangeForPositionParameterizedAttribute, position)),
            let characterCount = copy(element, kAXNumberOfCharactersAttribute) as? Int,
            characterCount > 0
        else { return nil }

        let searchStart = max(0, hit.location - Self.paragraphSearchRadius)
        let searchEnd = min(characterCount, hit.location + Self.paragraphSearchRadius)
        var search = CFRange(location: searchStart, length: searchEnd - searchStart)
        guard
            let searchValue = AXValueCreate(.cfRange, &search),
            let nearby = parameterized(element, kAXStringForRangeParameterizedAttribute, searchValue) as? NSString,
            nearby.length > 0
        else { return nil }

        let hitInNearby = min(max(hit.location - searchStart, 0), nearby.length - 1)
        let paragraphRange = nearby.paragraphRange(for: NSRange(location: hitInNearby, length: 0))
        let paragraph = nearby.substring(with: paragraphRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let paragraphWithLineEnd = nearby.substring(with: paragraphRange) as NSString
        let lineEndLength = paragraphWithLineEnd.length
            - paragraphWithLineEnd.rangeOfCharacter(from: CharacterSet.newlines.inverted, options: .backwards).upperBound
        var absolute = CFRange(
            location: searchStart + paragraphRange.location,
            length: paragraphRange.length - lineEndLength
        )
        var bounds = CGRect.zero
        guard
            !paragraph.isEmpty,
            let absoluteValue = AXValueCreate(.cfRange, &absolute),
            let boundsValue = parameterized(element, kAXBoundsForRangeParameterizedAttribute, absoluteValue)
                .flatMap(axValue),
            AXValueGetValue(boundsValue, .cgRect, &bounds),
            !bounds.intersection(target.topLeftFrame).isEmpty,
            point.y >= bounds.minY - Self.paragraphRowTolerance,
            point.y <= bounds.maxY + Self.paragraphRowTolerance
        else { return nil }

        return HoverTarget(
            element: target.element,
            pid: target.pid,
            topLeftFrame: bounds.intersection(target.topLeftFrame),
            role: target.role,
            snippet: TextFlattening.snippet(paragraph, limit: Self.snippetLimit),
            paragraph: paragraph,
            pointedIndex: hit.location
        )
    }

    private func appElement(for pid: pid_t) -> AXUIElement {
        if let known = appElements[pid] { return known }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        // Electron builds its accessibility tree only after a client sets this attribute:
        // https://www.electronjs.org/docs/latest/tutorial/accessibility#macos
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        appElements[pid] = app
        return app
    }

    private func window(under point: CGPoint) -> WindowInfo? {
        let now = ContinuousClock.now
        if windowsReadAt.map({ now - $0 > Self.windowListLifetime }) ?? true {
            windows = readWindows()
            windowsReadAt = now
        }
        return windows.first { $0.bounds.contains(point) }
    }

    private func readWindows() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info in
            guard
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let layer = info[kCGWindowLayer as String] as? Int,
                (0..<Self.firstLayerAboveAppWindows).contains(layer),
                OwnWindows.isPointable(ownerPID: pid, ownPID: ownPID, layer: layer),
                let alpha = info[kCGWindowAlpha as String] as? Double,
                alpha > 0.01,
                let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary)
            else { return nil }
            return WindowInfo(pid: pid, bounds: bounds)
        }
    }

    private func describe(_ element: AXUIElement, pid: pid_t) -> HoverTarget? {
        let names = [
            kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute,
            kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        ]
        var raw: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element,
            names as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &raw
        )
        guard error == .success, let values = raw as? [Any], values.count == names.count else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard
            let position = axValue(values[1]), AXValueGetValue(position, .cgPoint, &origin),
            let extent = axValue(values[2]), AXValueGetValue(extent, .cgSize, &size),
            size.width > 0, size.height > 0
        else { return nil }
        let ownTexts = [values[3], values[4], values[5]]
            .compactMap { $0 as? String }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var fragments = Array(ownTexts.prefix(1))
        if !fragments.contains(where: TextFlattening.hasWords) {
            var visited = 0
            for child in children(of: element) {
                collectSnippetFragments(from: child, depth: 1, visited: &visited, into: &fragments)
            }
        }
        return HoverTarget(
            element: AXElementBox(element: element),
            pid: pid,
            topLeftFrame: CGRect(origin: origin, size: size),
            role: values[0] as? String,
            snippet: TextFlattening.snippet(joining: fragments, limit: Self.snippetLimit)
        )
    }

    private func ownText(of element: AXUIElement) -> String? {
        [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            .lazy
            .compactMap { self.string(element, $0) }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        copy(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func collectSnippetFragments(
        from element: AXUIElement,
        depth: Int,
        visited: inout Int,
        into fragments: inout [String]
    ) {
        guard
            depth <= Self.snippetDepthLimit,
            visited < Self.snippetNodeLimit,
            fragments.reduce(0, { $0 + $1.count }) < Self.snippetLimit * 2
        else { return }
        visited += 1
        if let text = ownText(of: element) {
            fragments.append(text)
            return
        }
        for child in children(of: element) {
            collectSnippetFragments(from: child, depth: depth + 1, visited: &visited, into: &fragments)
        }
    }

    /// The text of the first child that has some, `failed` when a read on the way failed.
    /// `ChildText.first` holds the walk.
    private func firstChildText(of element: AXUIElement) -> AttributeRead<String> {
        ChildText.first(
            in: read(element, kAXChildrenAttribute).map { $0 as? [AXUIElement] },
            limit: Self.labelChildLimit,
            attributes: [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute],
            read: { self.read($0, $1).map { $0 as? String } }
        )
    }

    private func readableText(of element: AXUIElement) -> String? {
        if let selected = string(element, kAXSelectedTextAttribute), !selected.isEmpty {
            return TextFlattening.flatten([selected], limit: Self.textLimit)
        }
        var current = element
        for _ in 0...Self.emptyLeafParentLimit {
            var fragments: [String] = []
            var visited = 0
            collectText(from: current, depth: 0, visited: &visited, into: &fragments)
            if let text = TextFlattening.flatten(fragments, limit: Self.textLimit) { return text }
            guard
                let parent = self.element(current, kAXParentAttribute),
                string(parent, kAXRoleAttribute) != kAXWindowRole,
                string(parent, kAXRoleAttribute) != kAXApplicationRole
            else { return nil }
            current = parent
        }
        return nil
    }

    private func collectText(
        from element: AXUIElement,
        depth: Int,
        visited: inout Int,
        into fragments: inout [String]
    ) {
        guard depth <= Self.depthLimit, visited < Self.nodeLimit else { return }
        visited += 1
        for attribute in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            if let text = string(element, attribute) { fragments.append(text) }
        }
        guard let children = copy(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
        for child in children {
            collectText(from: child, depth: depth + 1, visited: &visited, into: &fragments)
        }
    }

    private func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private func parameterized(
        _ element: AXUIElement,
        _ attribute: String,
        _ parameter: CFTypeRef
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(
            element,
            attribute as CFString,
            parameter,
            &value
        )
        return error == .success ? value : nil
    }

    private func range(_ value: CFTypeRef?) -> CFRange? {
        var result = CFRange()
        guard let value, let boxed = axValue(value), AXValueGetValue(boxed, .cfRange, &result) else {
            return nil
        }
        return result
    }

    /// One attribute read that tells a failure from an element with no such attribute or no
    /// value. Only a read that failed is `failed`.
    private func read(_ element: AXUIElement, _ attribute: String) -> AttributeRead<CFTypeRef> {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        switch error {
        case .success: return value.map { .value($0) } ?? .none
        case .attributeUnsupported, .noValue: return .none
        default:
            noteFailedRead(attribute, error)
            return .failed
        }
    }

    #if WIELD_TEST_HOOKS
    /// The failed attribute reads of the target read in progress on the reader queue, so the
    /// log can name the reads that made a target `unread`.
    private var failedReads: [String] = []
    #endif

    private func noteFailedRead(_ attribute: String, _ error: AXError) {
        #if WIELD_TEST_HOOKS
        failedReads.append("\(attribute):\(error.rawValue)")
        #endif
    }

    /// Starts a target read's list of failed reads, in the hooked build only.
    private func beginFailedReads() {
        #if WIELD_TEST_HOOKS
        failedReads = []
        #endif
    }

    /// Logs, in the hooked build only, which step of a target read gave `unread`, and every
    /// failed read of that target read so far.
    private func logUnread(_ step: String) {
        #if WIELD_TEST_HOOKS
        let reads = failedReads.isEmpty ? "none" : failedReads.joined(separator: ",")
        Log.app.notice("target-unread at=\(step, privacy: .public) failed=\(reads, privacy: .public)")
        #endif
    }

    private static func axElement(_ value: CFTypeRef) -> AXUIElement? {
        CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copy(element, attribute) as? String
    }

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private func axValue(_ value: Any) -> AXValue? {
        let reference = value as CFTypeRef
        guard CFGetTypeID(reference) == AXValueGetTypeID() else { return nil }
        return (reference as! AXValue)
    }
}

private struct ControlScan {
    var controls: [PointControl] = []
    var targets: [Int: ControlTarget] = [:]
    var listCut = false
    var nodesVisited = 0
}

private struct NodeFields {
    let role: String?
    let subrole: String?
    let children: [AXUIElement]
    let enabled: Bool?
    let value: String?
    let title: String?
    let description: String?
    let placeholder: String?
    /// The attributes whose read failed, so a nil for one of them may hide a value.
    var failed: Set<String> = []

    /// True when Wield could not read the role, or the subrole that marks a password field.
    var kindUnread: Bool {
        failed.contains(kAXRoleAttribute) || failed.contains(kAXSubroleAttribute)
    }

    /// True when Wield could not read an attribute here that the gate uses at a control of
    /// `kind`: its role or subrole, and for a kind that takes no text, the value, title, or
    /// description its label comes from, because a list word there decides an ask. A text
    /// control's label decides no ask, so its failed reads leave the control read, as do the
    /// enabled flag, which the gate never reads, and the children list. The gate's child text
    /// comes from a read of its own, and `controlLabels` reports that read's failure.
    func gateUnread(asControlOf kind: PointControl.Kind) -> Bool {
        kindUnread || (!kind.takesText && !failed.isDisjoint(with: [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]))
    }
}

private enum TextWrite {
    case replace(original: String)
    case type
}

/// The app and element that had keyboard focus when Wield read a step's target. Nil
/// `element` when Wield could not read the focused element.
private struct FocusPin: Sendable {
    let pid: pid_t
    let element: AXElementBox?
}

private enum TargetRead {
    case target(StepTarget?)
    /// A step that acts at the keyboard focus: what Wield read there, and the element.
    case focus(StepTarget, FocusPin)
    /// A coordinate step's target, and the control `describeTarget` found from the point's
    /// hit element, or the hit element itself where it found none. `hitTestFailed` is true
    /// when the window list named it.
    case pointTarget(StepTarget?, element: AXElementBox?, hitTestFailed: Bool)
    /// The window server found one of Wield's own windows on top at the point.
    case wieldOnTop
    /// One of Wield's windows holds the keyboard, so a key step would type into Wield.
    case wieldHasKeys
    case failed(StepFailure)
}

private enum FocusWait {
    case found
    case timedOut
    case cancelled
}

/// The typeAt focus wait's answer.
private enum FieldFocusWait {
    case found
    case timedOut
    case cancelled
    /// A Wield window holds the keyboard.
    case wieldHasKeys
}

private enum EditFinding {
    case range(EditTarget)
    case tooLong
    case notEditable
}

private struct StepFailure: Error, Equatable {
    let reason: String
    let check: String
    /// What went wrong, with no claim about whether Wield changed the text. A text step shows
    /// it once a write call returned success, through `FailedStep.textReason`.
    let cause: String

    init(_ reason: String, check: String, cause: String? = nil) {
        self.reason = reason
        self.check = check
        self.cause = cause ?? reason
    }

    static func changedWhileWorking(_ appName: String) -> StepFailure {
        StepFailure(
            "The text in \(appName) changed while Wield worked, so Wield changed nothing.", check: "changed-while-working",
            cause: "The text in \(appName) changed while Wield worked."
        )
    }

    /// Raised only after a write call returned success, so the step adds that Wield may have
    /// changed the text and that the user should look at it.
    static func unexpectedResult(_ appName: String) -> StepFailure {
        StepFailure("The text in \(appName) changed, but not as Wield expected.", check: "unexpected-result")
    }

    /// Raised only after a write call returned success, as `unexpectedResult` is.
    static func notTaken(_ appName: String) -> StepFailure {
        StepFailure("\(appName) did not show the change.", check: "not-taken")
    }

    static func cursorRefused(_ appName: String) -> StepFailure {
        StepFailure("\(appName) did not let Wield place the cursor.", check: "cursor")
    }
}

/// What the run log records about one step. It holds no text, labels, or app content.
private struct StepNote {
    let kind: String
    /// The text write path whose write call returned success last, nil while none did.
    var path: Int?
    var verdict: WriteVerdict?
    var check: String?
    var via: StepVia?
    /// For typing cut short: `stop=<cancelled|wieldHasKeys> typed=<n>/<m>`.
    var typing: String?
    /// The check failed in a cancelled run, and `run` recorded it as the pause.
    var pausedByCancel = false

    var failed: Bool { check != nil && !pausedByCancel }

    func via(_ how: StepVia) -> StepNote {
        var note = self
        note.via = how
        return note
    }

    var logLine: String {
        let fields = [
            "path=\(path.map(String.init) ?? "-")",
            "verdict=\(verdict.map { "\($0)" } ?? "-")",
            "check=\(check ?? "-")",
            "via=\(via.map { "\($0)" } ?? "-")",
        ] + (typing.map { [$0] } ?? []) + (pausedByCancel ? ["paused=cancel"] : [])
        return "\(kind)[\(fields.joined(separator: " "))]"
    }
}

private struct StepOutcome {
    let result: StepResult
    let note: StepNote
    var focusBeforePress: AXElementBox?
    var movedEdit: EditTarget?
    var typingStop: InputPoster.Stop?
    /// True when the step posted input or wrote before it failed, so its failure shows.
    var acted = false
}

/// A text write that read as applied: the range it wrote over, the UTF-16 length it wrote,
/// and the field value before and after it.
private struct AppliedWrite {
    let range: NSRange
    let length: Int
    let before: String
    let value: String
}

private extension ActionStep {
    var logName: String {
        switch self {
        case .replace: "replace"
        case .press: "press"
        case .type: "type"
        case .click: "click"
        case .look: "look"
        case .typeAt: "typeAt"
        case .key: "key"
        case .scroll: "scroll"
        }
    }

    /// The screen point a coordinate step acts at, for the gate's Wield-window check.
    var point: CGPoint? {
        switch self {
        case let .click(point), let .typeAt(_, point), let .scroll(point, _): point
        case .replace, .press, .type, .look, .key: nil
        }
    }
}

#if WIELD_TEST_HOOKS
/// One element of Wield's Settings window, as Accessibility reports it to another app.
struct SettingsElement: Sendable {
    let role: String
    let label: String?
    let value: String?
    let frame: CGRect
}

extension ElementReader {
    private static let settingsElementLimit = 400

    /// The elements of Wield's Settings window, breadth first, so a check can point at one of
    /// them. It reads on the reader queue, as the hover read does for that window.
    func settingsElements() async -> [SettingsElement] {
        await onQueue {
            guard
                let windows = self.copy(self.appElement(for: self.ownPID), kAXWindowsAttribute) as? [AXUIElement],
                let window = windows.first(where: { self.string($0, kAXTitleAttribute) == "Wield Settings" })
            else { return [] }
            var found: [SettingsElement] = []
            var pending = [window]
            while !pending.isEmpty, found.count < Self.settingsElementLimit {
                let node = pending.removeFirst()
                if let role = self.string(node, kAXRoleAttribute), let frame = self.frame(of: node) {
                    found.append(SettingsElement(
                        role: role,
                        label: self.string(node, kAXTitleAttribute) ?? self.string(node, kAXDescriptionAttribute),
                        value: self.copy(node, kAXValueAttribute) as? String,
                        frame: frame
                    ))
                }
                pending += self.copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            return found
        }
    }
}
#endif
