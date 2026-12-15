import Foundation

/// One task's state across the replies that carry it out. The view model builds it when the
/// reply to a user message has steps. A phase change that the current phase does not allow
/// changes nothing, as in `ActionRun`. `stepTaken` and `approvedAsk` act in every phase,
/// because a step that ended after a pause or a Stop did run, and an approval holds.
public struct TaskLoop: Sendable, Equatable {
    /// The most steps one task takes, counted across turns. A `look` counts.
    public static let stepLimit = 20

    /// Why a task paused: the user's own pointer or key input, a Wield window over the point
    /// a step needs, or Wield's panel holding the keyboard before a typing step.
    public enum Pause: Sendable, Equatable { case pointer, keyboard, wieldWindow, wieldHasKeys }

    /// Why Wield cannot look at the screen after a batch.
    public enum LookBlocker: Sendable, Equatable { case screenRecording, connection }
    public enum End: Sendable, Equatable { case done, stepLimit, stopped, failed(String), cannotLook(LookBlocker) }
    public enum Phase: Sendable, Equatable {
        case acting, asking, looking, thinking, paused(Pause), ended(End)
    }

    public private(set) var phase: Phase = .acting
    public private(set) var stepsTaken = 0
    /// True once a step in this task finished that can change a form value, and true until the
    /// task ends. Every later button or link click then asks, because that is how a form gets
    /// submitted. A button click does not clear it. `stepTaken` lists the steps known to change
    /// no form value; every other step sets it.
    public private(set) var formChangedThisTask = false
    /// The web fields whose field ask the user approved in this task. Later text into them
    /// runs with no field ask.
    public private(set) var approvedWebFields: [WebField] = []
    /// The web pages whose page ask the user approved in this task. Later clicks, scrolls, and
    /// keys on them run with no page ask.
    public private(set) var approvedPages: Set<String> = []

    /// True while another app holds secure keyboard entry. macOS then sends no key press to
    /// Wield's input monitor, so a key press cannot pause the task. Esc still stops it, and a
    /// pointer move still pauses it.
    public var keysHidden = false

    /// Starts acting, or paused when the user's input came while the first reply streamed.
    public init(heldInput: Pause? = nil) {
        if let heldInput { phase = .paused(heldInput) }
    }

    public var stepsLeft: Int { max(0, Self.stepLimit - stepsTaken) }

    /// True while a step, a look, or a request can run, so input from the user pauses it.
    public var watchesInput: Bool {
        switch phase {
        case .acting, .looking, .thinking: true
        case .asking, .paused, .ended: false
        }
    }

    /// True while Wield holds Esc in every app to stop the task. A paused task holds none.
    public var holdsEsc: Bool {
        switch phase {
        case .acting, .asking, .looking, .thinking: true
        case .paused, .ended: false
        }
    }

    /// The line under the transcript. While the task watches input and Wield cannot see key
    /// presses, it says so, and names the two ways to halt the task that still work.
    public var status: String {
        guard watchesInput, keysHidden else { return phaseStatus }
        return phaseStatus + " " + Self.keysHiddenNotice
    }

    static let keysHiddenNotice =
        "Another app turned on secure keyboard entry, so Wield cannot see your key presses. Move the pointer to pause, or press Esc to stop."

    private var phaseStatus: String {
        let took = "Wield took \(stepsTaken) \(stepsTaken == 1 ? "step" : "steps")"
        switch phase {
        case .acting: return "Working. \(took)."
        case .asking: return "Waiting for you. \(took)."
        case .looking: return "Looking at the screen. \(took)."
        case .thinking: return "Thinking. \(took)."
        case .paused(.pointer): return "Paused because you moved the pointer."
        case .paused(.keyboard): return "Paused because you pressed a key."
        case .paused(.wieldWindow): return "A Wield window covers the spot Wield needs. Move it, then click Continue."
        case .paused(.wieldHasKeys): return "Paused because Wield's panel has keyboard focus and the next step types."
        case .ended(.done): return "Done. \(took)."
        case .ended(.stepLimit): return "Wield stopped at its limit of \(Self.stepLimit) steps."
        case .ended(.stopped): return "Stopped. \(took)."
        case let .ended(.failed(reason)): return "Failed after \(stepsTaken) \(stepsTaken == 1 ? "step" : "steps"): \(reason)"
        case .ended(.cannotLook(.screenRecording)):
            return "\(took). Turn on Screen Recording so Wield can look at the screen and go on."
        case .ended(.cannotLook(.connection)):
            return """
                \(took). This connection does not send screenshots, so Wield cannot look at the screen and go on. \
                Turn on "Model accepts images" for it in Settings if its model reads images.
                """
        }
    }

    /// Counts a step that started, and sets `formChangedThisTask` unless the step is known to
    /// change no form value.
    public mutating func stepTaken(_ step: ActionStep, target: StepTarget?) {
        stepsTaken += 1
        if !Self.changesNoFormValue(step, target: target) { formChangedThisTask = true }
    }

    /// The steps known to change no form value: a look, a scroll, Tab with or without Shift, a
    /// click or press on a button or a link, and a click into a text field. Any other step, and
    /// any step at a target of no known kind, such as a slider or a stepper, can change one.
    static func changesNoFormValue(_ step: ActionStep, target: StepTarget?) -> Bool {
        switch step {
        case .look, .scroll:
            return true
        case let .key(key, modifiers):
            return key == .tab && modifiers.isSubset(of: [.shift])
        case .click where target?.kind == .textField || target?.kind == .textArea:
            return true
        case .click where target != nil && target?.kind == nil && target?.takesText == true:
            return true
        case .click, .press:
            return target?.kind == .button || target?.kind == .link
        case .replace, .type, .typeAt:
            return false
        }
    }

    /// Acting to asking: a step waits for the user.
    public mutating func asked() {
        if phase == .acting { phase = .asking }
    }

    /// Asking to acting: the user approved the step Wield asked about.
    public mutating func approved() {
        if phase == .asking { phase = .acting }
    }

    /// The user approved a step that asked with `verdict`. Only Approve on a page ask approves
    /// its page, and only Approve on a field ask approves its field, for the rest of the task.
    /// Any other ask covers its own step only.
    public mutating func approvedAsk(_ verdict: StepRisk.Verdict) {
        switch verdict {
        case let .ask(_, .page(page)?):
            approvedPages.insert(page)
        case let .ask(_, .field(field)?) where !approvedWebFields.contains(field):
            approvedWebFields.append(field)
        case .ask, .run, .refuse:
            break
        }
    }

    /// Rule B, from acting. The first match wins. `finishesTask` is true only when the plan
    /// finishes the task and the limit cut no step from the batch. A failed step also ends a
    /// task that a pause reached after the step began, because a pause must not hide it.
    public mutating func batchEnded(finishesTask: Bool, failure: String?, lookBlocker: LookBlocker?) {
        if case .paused = phase, let failure {
            phase = .ended(.failed(failure))
            return
        }
        guard phase == .acting else { return }
        if let failure {
            phase = .ended(.failed(failure))
        } else if finishesTask {
            phase = .ended(.done)
        } else if stepsLeft == 0 {
            phase = .ended(.stepLimit)
        } else if let lookBlocker {
            phase = .ended(.cannotLook(lookBlocker))
        } else {
            phase = .looking
        }
    }

    /// Looking to thinking: the screenshot is taken and the next request goes out.
    public mutating func looked() {
        if phase == .looking { phase = .thinking }
    }

    /// Thinking to acting with steps, or to done with none.
    public mutating func planArrived(_ plan: ActionPlan) {
        guard phase == .thinking else { return }
        phase = plan.steps.isEmpty ? .ended(.done) : .acting
    }

    /// Acting, looking, or thinking to paused. Asking watches no input, and the first reason
    /// of a paused loop stays.
    public mutating func pause(_ why: Pause) {
        switch phase {
        case .acting, .looking, .thinking: phase = .paused(why)
        case .asking, .paused, .ended: return
        }
    }

    /// True when Continue may start the next turn: the loop is paused, the reply the pause cut
    /// off has stopped streaming, and no run is still stopping. A cancel cannot cut short a
    /// step in flight, and that step's end must not land in the next turn.
    public func canContinue(streaming: Bool, runs: some Sequence<ActionRun>) -> Bool {
        guard case .paused = phase, !streaming else { return false }
        return !runs.contains { if case .stopping = $0.phase { true } else { false } }
    }

    /// Continue, rule C from paused. The first match wins.
    public mutating func resume(lookBlocker: LookBlocker?) {
        guard case .paused = phase else { return }
        if stepsLeft == 0 {
            phase = .ended(.stepLimit)
        } else if let lookBlocker {
            phase = .ended(.cannotLook(lookBlocker))
        } else {
            phase = .looking
        }
    }

    public mutating func stop() {
        switch phase {
        case .acting, .asking, .looking, .thinking, .paused: phase = .ended(.stopped)
        case .ended: return
        }
    }

    /// A permission block in acting, a failed look, or a parse or connection error.
    public mutating func fail(_ reason: String) {
        switch phase {
        case .acting, .looking, .thinking: phase = .ended(.failed(reason))
        case .asking, .paused, .ended: return
        }
    }
}
