import Foundation

/// One task's state across the replies that carry it out.
public struct TaskLoop: Sendable, Equatable {
    // Placeholders so the acceptance tests build. Not implemented: no call changes the phase.
    public static let stepLimit = 20

    public enum Pause: Sendable, Equatable { case pointer, keyboard, wieldWindow, wieldHasKeys }
    public enum LookBlocker: Sendable, Equatable { case screenRecording, connection }
    public enum End: Sendable, Equatable { case done, stepLimit, stopped, failed(String), cannotLook(LookBlocker) }
    public enum Phase: Sendable, Equatable {
        case acting, asking, looking, thinking, paused(Pause), ended(End)
    }

    public private(set) var phase: Phase = .acting
    public private(set) var stepsTaken = 0
    /// True after Wield put text into a field, until a button click. The next button click
    /// then asks, because that is how a form gets submitted.
    public private(set) var typedSinceButton = false

    public init(heldInput: Pause? = nil) {}

    public var stepsLeft: Int { 0 }
    public var watchesInput: Bool { false }
    public var holdsEsc: Bool { false }
    public var status: String { "Not implemented." }

    /// Counts a step that started, and keeps the typed-then-button flag.
    public mutating func stepTaken(_ step: ActionStep, target: StepTarget?) {
        stepsTaken += 1
        switch step {
        case .replace, .type:
            typedSinceButton = true
        case .click, .press:
            if target?.kind == .button { typedSinceButton = false }
        case .typeAt, .key, .scroll, .look:
            break
        }
    }

    public mutating func asked() {}
    public mutating func approved() {}
    public mutating func batchEnded(finishesTask: Bool, failure: String?, lookBlocker: LookBlocker?) {}
    public mutating func looked() {}
    public mutating func planArrived(_ plan: ActionPlan) {}
    public mutating func pause(_ why: Pause) {}
    public mutating func resume(lookBlocker: LookBlocker?) {}
    public mutating func stop() {}
    public mutating func fail(_ reason: String) {}
}
