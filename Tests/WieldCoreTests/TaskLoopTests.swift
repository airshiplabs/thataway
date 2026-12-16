import CoreGraphics
import Foundation
import Testing
@testable import WieldCore

struct PhaseRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let phase: TaskLoop.Phase
    let stepsTaken: Int
    let act: @Sendable () -> TaskLoop

    init(_ testDescription: String, gives phase: TaskLoop.Phase, stepsTaken: Int = 0, act: @escaping @Sendable () -> TaskLoop) {
        self.testDescription = testDescription
        self.phase = phase
        self.stepsTaken = stepsTaken
        self.act = act
    }
}

struct StatusRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let status: String
    let watchesInput: Bool
    let holdsEsc: Bool
    let act: @Sendable () -> TaskLoop

    init(_ testDescription: String, status: String, watchesInput: Bool, holdsEsc: Bool, act: @escaping @Sendable () -> TaskLoop) {
        self.testDescription = testDescription
        self.status = status
        self.watchesInput = watchesInput
        self.holdsEsc = holdsEsc
        self.act = act
    }
}

struct ContinueRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let canContinue: Bool
    let act: @Sendable () -> (loop: TaskLoop, streaming: Bool, runs: [ActionRun])

    init(_ testDescription: String, canContinue: Bool, act: @escaping @Sendable () -> (loop: TaskLoop, streaming: Bool, runs: [ActionRun])) {
        self.testDescription = testDescription
        self.canContinue = canContinue
        self.act = act
    }
}

@Suite struct TaskLoopTests {
    static let click = ActionStep.click(at: CGPoint(x: 10, y: 10))
    static let replyWithSteps = ActionPlan(steps: [click], markedByModel: [], finishesTask: false)
    static let replyWithNoSteps = ActionPlan(steps: [], markedByModel: [], finishesTask: true)
    static let lookFailed = "Wield could not take a screenshot."
    static let stepFailed = "The element is gone. Point at it again."

    // Each start below reaches its phase through the calls the view model makes.

    static func acting(taking count: Int = 0) -> TaskLoop {
        var loop = TaskLoop()
        for _ in 0..<count { loop.stepTaken(click, target: nil) }
        return loop
    }

    static func asking(taking count: Int = 0) -> TaskLoop {
        var loop = acting(taking: count)
        loop.asked()
        return loop
    }

    static func looking(taking count: Int = 0) -> TaskLoop {
        var loop = acting(taking: count)
        loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: nil)
        return loop
    }

    static func thinking(taking count: Int = 0) -> TaskLoop {
        var loop = looking(taking: count)
        loop.looked()
        return loop
    }

    static func pausedByPointer() -> TaskLoop {
        var loop = acting()
        loop.pause(.pointer)
        return loop
    }

    static func stopped() -> TaskLoop {
        var loop = acting()
        loop.stop()
        return loop
    }

    static let tableRows: [PhaseRow] = [
        PhaseRow("Ask from acting asks", gives: .asking) { var loop = acting(); loop.asked(); return loop },
        PhaseRow("Look taken from acting changes nothing", gives: .acting) { var loop = acting(); loop.looked(); return loop },
        PhaseRow("a reply with steps from acting changes nothing", gives: .acting) { var loop = acting(); loop.planArrived(replyWithSteps); return loop },
        PhaseRow("a reply with no steps from acting changes nothing", gives: .acting) { var loop = acting(); loop.planArrived(replyWithNoSteps); return loop },
        PhaseRow("Stop or the Esc run hotkey from acting ends stopped", gives: .ended(.stopped)) { var loop = acting(); loop.stop(); return loop },
        PhaseRow("a failure from acting ends failed", gives: .ended(.failed(lookFailed))) { var loop = acting(); loop.fail(lookFailed); return loop },

        PhaseRow("Ask from asking changes nothing", gives: .asking) { var loop = asking(); loop.asked(); return loop },
        PhaseRow("Batch ended from asking changes nothing", gives: .asking) {
            var loop = asking(); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("Look taken from asking changes nothing", gives: .asking) { var loop = asking(); loop.looked(); return loop },
        PhaseRow("a reply with steps from asking changes nothing", gives: .asking) { var loop = asking(); loop.planArrived(replyWithSteps); return loop },
        PhaseRow("a reply with no steps from asking changes nothing", gives: .asking) { var loop = asking(); loop.planArrived(replyWithNoSteps); return loop },
        PhaseRow("Stop or the Esc run hotkey from asking ends stopped", gives: .ended(.stopped)) { var loop = asking(); loop.stop(); return loop },
        PhaseRow("a failure from asking changes nothing", gives: .asking) { var loop = asking(); loop.fail(lookFailed); return loop },

        PhaseRow("Ask from looking changes nothing", gives: .looking) { var loop = looking(); loop.asked(); return loop },
        PhaseRow("Batch ended from looking changes nothing", gives: .looking) {
            var loop = looking(); loop.batchEnded(finishesTask: true, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("Look taken from looking thinks", gives: .thinking) { var loop = looking(); loop.looked(); return loop },
        PhaseRow("a reply with steps from looking changes nothing", gives: .looking) { var loop = looking(); loop.planArrived(replyWithSteps); return loop },
        PhaseRow("a reply with no steps from looking changes nothing", gives: .looking) { var loop = looking(); loop.planArrived(replyWithNoSteps); return loop },
        PhaseRow("Stop or the Esc run hotkey from looking ends stopped", gives: .ended(.stopped)) { var loop = looking(); loop.stop(); return loop },
        PhaseRow("a failure from looking ends failed", gives: .ended(.failed(lookFailed))) { var loop = looking(); loop.fail(lookFailed); return loop },

        PhaseRow("Ask from thinking changes nothing", gives: .thinking) { var loop = thinking(); loop.asked(); return loop },
        PhaseRow("Batch ended from thinking changes nothing", gives: .thinking) {
            var loop = thinking(); loop.batchEnded(finishesTask: true, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("Look taken from thinking changes nothing", gives: .thinking) { var loop = thinking(); loop.looked(); return loop },
        PhaseRow("a reply with steps from thinking acts", gives: .acting) { var loop = thinking(); loop.planArrived(replyWithSteps); return loop },
        PhaseRow("a reply with no steps from thinking ends done", gives: .ended(.done)) { var loop = thinking(); loop.planArrived(replyWithNoSteps); return loop },
        PhaseRow("Stop or the Esc run hotkey from thinking ends stopped", gives: .ended(.stopped)) { var loop = thinking(); loop.stop(); return loop },
        PhaseRow("a failure from thinking ends failed", gives: .ended(.failed(lookFailed))) { var loop = thinking(); loop.fail(lookFailed); return loop },

        PhaseRow("Ask after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.asked(); return loop },
        PhaseRow("Batch ended after the loop ended changes nothing", gives: .ended(.stopped)) {
            var loop = stopped(); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("Look taken after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.looked(); return loop },
        PhaseRow("a reply with steps after the loop ended changes nothing", gives: .ended(.stopped)) {
            var loop = stopped(); loop.planArrived(replyWithSteps); return loop
        },
        PhaseRow("a reply with no steps after the loop ended changes nothing", gives: .ended(.stopped)) {
            var loop = stopped(); loop.planArrived(replyWithNoSteps); return loop
        },
        PhaseRow("Stop after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.stop(); return loop },
        PhaseRow("a failure after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.fail(lookFailed); return loop },
    ]

    static let batchEndRows: [PhaseRow] = [
        PhaseRow("a batch with a failed step ends failed, also when the plan finishes the task", gives: .ended(.failed(stepFailed))) {
            var loop = acting(); loop.batchEnded(finishesTask: true, failure: stepFailed, lookBlocker: nil); return loop
        },
        PhaseRow("a batch that finishes the task ends done", gives: .ended(.done)) {
            var loop = acting(); loop.batchEnded(finishesTask: true, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("a batch with no steps left ends at the limit, also when Wield cannot look", gives: .ended(.stepLimit), stepsTaken: 20) {
            var loop = acting(taking: 20); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: .screenRecording); return loop
        },
        PhaseRow("a batch with Screen Recording off ends unable to look", gives: .ended(.cannotLook(.screenRecording))) {
            var loop = acting(); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: .screenRecording); return loop
        },
        PhaseRow("a batch on a connection that sends no pictures ends unable to look", gives: .ended(.cannotLook(.connection))) {
            var loop = acting(); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: .connection); return loop
        },
        PhaseRow("any other batch end looks", gives: .looking) {
            var loop = acting(); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("a batch that finishes the task at 20 steps ends done, not at the limit", gives: .ended(.done), stepsTaken: 20) {
            var loop = acting(taking: 20); loop.batchEnded(finishesTask: true, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("a step taken while acting counts and keeps acting", gives: .acting, stepsTaken: 1) {
            var loop = acting(); loop.stepTaken(click, target: nil); return loop
        },
        PhaseRow("a step taken while asking counts and keeps asking", gives: .asking, stepsTaken: 1) {
            var loop = asking(); loop.stepTaken(click, target: nil); return loop
        },
        PhaseRow("a step taken while looking counts and keeps looking", gives: .looking, stepsTaken: 1) {
            var loop = looking(); loop.stepTaken(click, target: nil); return loop
        },
        PhaseRow("a step taken while thinking counts and keeps thinking", gives: .thinking, stepsTaken: 1) {
            var loop = thinking(); loop.stepTaken(click, target: nil); return loop
        },
        PhaseRow("a step taken after the loop ended counts and keeps it ended", gives: .ended(.stopped), stepsTaken: 1) {
            var loop = stopped(); loop.stepTaken(click, target: nil); return loop
        },
    ]

    static let approveRows: [PhaseRow] = [
        PhaseRow("Approve from asking acts", gives: .acting) { var loop = asking(); loop.approved(); return loop },
        PhaseRow("Approve from acting changes nothing", gives: .acting) { var loop = acting(); loop.approved(); return loop },
        PhaseRow("Approve from looking changes nothing", gives: .looking) { var loop = looking(); loop.approved(); return loop },
        PhaseRow("Approve from thinking changes nothing", gives: .thinking) { var loop = thinking(); loop.approved(); return loop },
        PhaseRow("Approve while paused changes nothing", gives: .paused(.pointer)) { var loop = pausedByPointer(); loop.approved(); return loop },
        PhaseRow("Approve after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.approved(); return loop },
    ]

    static let pauseRows: [PhaseRow] = [
        PhaseRow("a pause from acting pauses", gives: .paused(.pointer)) { var loop = acting(); loop.pause(.pointer); return loop },
        PhaseRow("a pause from asking changes nothing", gives: .asking) { var loop = asking(); loop.pause(.pointer); return loop },
        PhaseRow("a pause from looking pauses", gives: .paused(.keyboard)) { var loop = looking(); loop.pause(.keyboard); return loop },
        PhaseRow("a pause from thinking pauses", gives: .paused(.pointer)) { var loop = thinking(); loop.pause(.pointer); return loop },
        PhaseRow("a second pause keeps the first reason", gives: .paused(.pointer)) { var loop = pausedByPointer(); loop.pause(.keyboard); return loop },
        PhaseRow("a pause after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.pause(.pointer); return loop },
        PhaseRow("Stop while paused ends stopped", gives: .ended(.stopped)) { var loop = pausedByPointer(); loop.stop(); return loop },
        PhaseRow("a step taken while paused counts and keeps it paused", gives: .paused(.pointer), stepsTaken: 1) {
            var loop = pausedByPointer(); loop.stepTaken(click, target: nil); return loop
        },
        PhaseRow("Ask while paused changes nothing", gives: .paused(.pointer)) { var loop = pausedByPointer(); loop.asked(); return loop },
        PhaseRow("Batch ended while paused changes nothing", gives: .paused(.pointer)) {
            var loop = pausedByPointer(); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: nil); return loop
        },
        PhaseRow("a batch with a failed step that ends while paused ends failed", gives: .ended(.failed(stepFailed))) {
            var loop = pausedByPointer(); loop.batchEnded(finishesTask: false, failure: stepFailed, lookBlocker: nil); return loop
        },
        PhaseRow("Look taken while paused changes nothing", gives: .paused(.pointer)) { var loop = pausedByPointer(); loop.looked(); return loop },
        PhaseRow("a reply with steps while paused changes nothing", gives: .paused(.pointer)) {
            var loop = pausedByPointer(); loop.planArrived(replyWithSteps); return loop
        },
        PhaseRow("a reply with no steps while paused changes nothing", gives: .paused(.pointer)) {
            var loop = pausedByPointer(); loop.planArrived(replyWithNoSteps); return loop
        },
        PhaseRow("a failure while paused changes nothing", gives: .paused(.pointer)) { var loop = pausedByPointer(); loop.fail(lookFailed); return loop },
        PhaseRow("Continue from acting changes nothing", gives: .acting) { var loop = acting(); loop.resume(lookBlocker: nil); return loop },
        PhaseRow("Continue from asking changes nothing", gives: .asking) { var loop = asking(); loop.resume(lookBlocker: nil); return loop },
        PhaseRow("a second Continue, from looking, changes nothing", gives: .looking) { var loop = looking(); loop.resume(lookBlocker: nil); return loop },
        PhaseRow("Continue from thinking changes nothing", gives: .thinking) { var loop = thinking(); loop.resume(lookBlocker: nil); return loop },
        PhaseRow("Continue after the loop ended changes nothing", gives: .ended(.stopped)) { var loop = stopped(); loop.resume(lookBlocker: nil); return loop },
        PhaseRow("a loop built with held input starts paused with no step taken", gives: .paused(.pointer)) { TaskLoop(heldInput: .pointer) },
        PhaseRow("Continue on a loop built paused looks", gives: .looking) {
            var loop = TaskLoop(heldInput: .pointer); loop.resume(lookBlocker: nil); return loop
        },
        PhaseRow("Continue on a loop built paused with Screen Recording off ends unable to look", gives: .ended(.cannotLook(.screenRecording))) {
            var loop = TaskLoop(heldInput: .keyboard); loop.resume(lookBlocker: .screenRecording); return loop
        },
        PhaseRow("Continue on a loop built paused on a connection that sends no pictures ends unable to look", gives: .ended(.cannotLook(.connection))) {
            var loop = TaskLoop(heldInput: .pointer); loop.resume(lookBlocker: .connection); return loop
        },
        PhaseRow("Continue after a pause during a batch looks", gives: .looking, stepsTaken: 2) {
            var loop = acting(taking: 2); loop.pause(.keyboard); loop.resume(lookBlocker: nil); return loop
        },
        PhaseRow("Continue after a pause during a batch with Screen Recording off ends unable to look",
                 gives: .ended(.cannotLook(.screenRecording)), stepsTaken: 2) {
            var loop = acting(taking: 2); loop.pause(.pointer); loop.resume(lookBlocker: .screenRecording); return loop
        },
        PhaseRow("Continue after a pause during a batch on a connection that sends no pictures ends unable to look",
                 gives: .ended(.cannotLook(.connection)), stepsTaken: 2) {
            var loop = acting(taking: 2); loop.pause(.pointer); loop.resume(lookBlocker: .connection); return loop
        },
        PhaseRow("Continue after a pause during the 20th step ends at the limit", gives: .ended(.stepLimit), stepsTaken: 20) {
            var loop = acting(taking: 19)
            loop.pause(.pointer)
            loop.stepTaken(click, target: nil)
            loop.resume(lookBlocker: nil)
            return loop
        },
    ]

    @Test(arguments: tableRows + batchEndRows + approveRows + pauseRows)
    func eachEventMovesEachPhaseToThePhaseInTheTable(_ row: PhaseRow) {
        let loop = row.act()
        #expect(loop.phase == row.phase)
        #expect(loop.stepsTaken == row.stepsTaken)
    }

    static func runningRun() -> ActionRun {
        ActionRun(plan: replyWithSteps, replacing: nil)
    }

    /// A run that a pause cut while its step was in flight, before or after that step returned.
    static func pausedRun(returned: Bool) -> ActionRun {
        var run = runningRun()
        run.stop(.paused(.pointer))
        if returned { run.chunkEnded(halt: nil) }
        return run
    }

    static let continueRows: [ContinueRow] = [
        ContinueRow("a loop paused during a batch whose step is still in flight cannot continue", canContinue: false) {
            (pausedByPointer(), false, [pausedRun(returned: false)])
        },
        ContinueRow("a loop paused during a batch whose step returned can continue", canContinue: true) {
            (pausedByPointer(), false, [pausedRun(returned: true)])
        },
        ContinueRow("a loop paused while its reply still streams cannot continue", canContinue: false) {
            var loop = thinking(); loop.pause(.pointer); return (loop, true, [pausedRun(returned: true)])
        },
        ContinueRow("a loop paused after its reply stopped streaming can continue", canContinue: true) {
            var loop = thinking(); loop.pause(.pointer); return (loop, false, [pausedRun(returned: true)])
        },
        ContinueRow("an older run that ended does not hold back a run still stopping", canContinue: false) {
            (pausedByPointer(), false, [pausedRun(returned: true), pausedRun(returned: false)])
        },
        ContinueRow("a loop built paused, with its run stopped before any step, can continue", canContinue: true) {
            var run = runningRun(); run.chunkEnded(halt: .pause(.keyboard))
            return (TaskLoop(heldInput: .keyboard), false, [run])
        },
        ContinueRow("an acting loop cannot continue", canContinue: false) { (acting(), false, [runningRun()]) },
        ContinueRow("a stopped loop cannot continue", canContinue: false) { (stopped(), false, [pausedRun(returned: true)]) },
    ]

    @Test(arguments: continueRows)
    func continueWaitsUntilThePausedTurnsWorkReturns(_ row: ContinueRow) {
        let (loop, streaming, runs) = row.act()
        #expect(loop.canContinue(streaming: streaming, runs: runs) == row.canContinue)
    }

    static let liveAndEndedStatusRows: [StatusRow] = [
        StatusRow("acting with 0 steps", status: "Working. Wield took 0 steps.", watchesInput: true, holdsEsc: true) { acting() },
        StatusRow("acting with 1 step", status: "Working. Wield took 1 step.", watchesInput: true, holdsEsc: true) { acting(taking: 1) },
        StatusRow("acting with 2 steps", status: "Working. Wield took 2 steps.", watchesInput: true, holdsEsc: true) { acting(taking: 2) },
        StatusRow("asking", status: "Waiting for you. Wield took 2 steps.", watchesInput: false, holdsEsc: true) { asking(taking: 2) },
        StatusRow("looking", status: "Looking at the screen. Wield took 1 step.", watchesInput: true, holdsEsc: true) { looking(taking: 1) },
        StatusRow("thinking", status: "Thinking. Wield took 3 steps.", watchesInput: true, holdsEsc: true) { thinking(taking: 3) },
        StatusRow("ended done", status: "Done. Wield took 1 step.", watchesInput: false, holdsEsc: false) {
            var loop = acting(taking: 1); loop.batchEnded(finishesTask: true, failure: nil, lookBlocker: nil); return loop
        },
        StatusRow("ended at the step limit", status: "Wield stopped at its limit of 20 steps.", watchesInput: false, holdsEsc: false) {
            var loop = acting(taking: 20); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: nil); return loop
        },
        StatusRow("ended stopped", status: "Stopped. Wield took 0 steps.", watchesInput: false, holdsEsc: false) { stopped() },
        StatusRow("ended failed", status: "Failed after 2 steps: Wield could not take a screenshot.", watchesInput: false, holdsEsc: false) {
            var loop = looking(taking: 2); loop.fail(lookFailed); return loop
        },
        StatusRow("ended unable to look with Screen Recording off",
                  status: "Wield took 1 step. Turn on Screen Recording so Wield can look at the screen and go on.",
                  watchesInput: false, holdsEsc: false) {
            var loop = acting(taking: 1); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: .screenRecording); return loop
        },
        StatusRow("ended unable to look on a connection that sends no pictures",
                  status: "Wield took 3 steps. This connection does not send screenshots, so Wield cannot look at the screen and go on. Turn on \"Model accepts images\" for it in Settings if its model reads images.",
                  watchesInput: false, holdsEsc: false) {
            var loop = acting(taking: 3); loop.batchEnded(finishesTask: false, failure: nil, lookBlocker: .connection); return loop
        },
    ]

    static let pausedStatusRows: [StatusRow] = [
        StatusRow("paused by the pointer", status: "Paused because you moved the pointer.", watchesInput: false, holdsEsc: false) {
            var loop = acting(taking: 1); loop.pause(.pointer); return loop
        },
        StatusRow("paused by a key", status: "Paused because you pressed a key.", watchesInput: false, holdsEsc: false) {
            var loop = thinking(taking: 1); loop.pause(.keyboard); return loop
        },
        StatusRow("paused by a Wield window over the point",
                  status: "A Wield window covers the spot Wield needs. Move it, then click Continue.",
                  watchesInput: false, holdsEsc: false) {
            var loop = acting(); loop.pause(.wieldWindow); return loop
        },
        StatusRow("paused because Wield's panel has the keys",
                  status: "Paused because Wield's panel has keyboard focus and the next step types.",
                  watchesInput: false, holdsEsc: false) {
            var loop = acting(taking: 1); loop.pause(.wieldHasKeys); return loop
        },
    ]

    @Test(arguments: liveAndEndedStatusRows + pausedStatusRows)
    func eachPhaseShowsItsStatusLineAndInputFlags(_ row: StatusRow) {
        let loop = row.act()
        #expect(loop.status == row.status)
        #expect(loop.watchesInput == row.watchesInput)
        #expect(loop.holdsEsc == row.holdsEsc)
    }

    static let keysHiddenNotice =
        " Another app turned on secure keyboard entry, so Wield cannot see your key presses. Move the pointer to pause, or press Esc to stop."

    /// Each status row's loop, while another app holds secure keyboard entry.
    static let keysHiddenStatusRows: [StatusRow] = (liveAndEndedStatusRows + pausedStatusRows).map { row in
        StatusRow(
            "\(row.testDescription), keys hidden", status: row.status + (row.watchesInput ? keysHiddenNotice : ""),
            watchesInput: row.watchesInput, holdsEsc: row.holdsEsc
        ) {
            var loop = row.act(); loop.keysHidden = true; return loop
        }
    }

    /// Only a loop that watches input says so: a key press pauses no other phase.
    @Test(arguments: keysHiddenStatusRows)
    func whileKeysAreHiddenALoopThatWatchesInputSaysSo(_ row: StatusRow) {
        let loop = row.act()
        #expect(loop.status == row.status)
        #expect(loop.watchesInput == row.watchesInput)
        #expect(loop.holdsEsc == row.holdsEsc)
    }

    @Test func aNewTaskAssumesWieldSeesKeyPresses() {
        #expect(!TaskLoop().keysHidden)
    }

    static func field(_ label: String, inWebArea: Bool) -> StepTarget {
        StepTarget(
            appPID: 501, appName: "Safari", kind: .textField, label: label, isSecure: false, takesText: true,
            frame: CGRect(x: 10, y: 10, width: 200, height: 24), place: inWebArea ? .web(page: page) : .native
        )
    }

    static let search = field("Search", inWebArea: true)
    static let point = CGPoint(x: 20, y: 20)

    @Test func aNewTaskHasNoApprovedWebFields() {
        #expect(TaskLoop().approvedWebFields.isEmpty)
    }

    /// The verdict Wield gives a text step at the target in the pointed app, given the loop's approvals.
    static func verdict(_ loop: TaskLoop, entering step: ActionStep, at target: StepTarget, marked: Bool = false) -> StepRisk.Verdict {
        StepRisk.verdict(
            for: step, target: target, ownPID: 77, markedByModel: marked, formChangedThisTask: loop.formChangedThisTask,
            heldShortcuts: [], pointedPID: 501, approvedWebFields: loop.approvedWebFields, approvedPages: loop.approvedPages
        )
    }

    @Test func aTextStepThatRanIntoAWebFieldApprovesNoField() {
        var loop = TaskLoop()
        loop.stepTaken(.typeAt(text: "a", at: Self.point), target: Self.search)
        loop.stepTaken(.type(text: "b", control: nil), target: Self.field("Comment", inWebArea: true))
        loop.stepTaken(.replace(text: "c"), target: Self.field("Body", inWebArea: true))
        #expect(loop.approvedWebFields.isEmpty)
        #expect(Self.verdict(loop, entering: .typeAt(text: "d", at: Self.point), at: Self.search) != .run)
    }

    @Test func approvingAFieldAskApprovesThatFieldForLaterText() throws {
        var loop = TaskLoop()
        let asked = Self.verdict(loop, entering: .typeAt(text: "a", at: Self.point), at: Self.search)
        loop.approvedAsk(asked)
        #expect(loop.approvedWebFields == [try #require(Self.search.webField)])
        #expect(Self.verdict(loop, entering: .type(text: "b", control: nil), at: Self.search) == .run)
    }

    @Test func aFieldIsKeptOnce() throws {
        var loop = TaskLoop()
        let asked = Self.verdict(loop, entering: .typeAt(text: "a", at: Self.point), at: Self.search)
        loop.approvedAsk(asked)
        loop.approvedAsk(asked)
        #expect(loop.approvedWebFields == [try #require(Self.search.webField)])
    }

    @Test func approvingAnotherAskOnAWebFieldApprovesNoField() {
        var loop = TaskLoop()
        let asked = Self.verdict(loop, entering: .typeAt(text: "a\n", at: Self.point), at: Self.search)
        #expect(asked == .ask(reason: "The text ends a line, which can send or submit."))
        loop.approvedAsk(asked)
        #expect(loop.approvedWebFields.isEmpty)
    }

    @Test func approvingAMarkedTextStepApprovesNoField() {
        var loop = TaskLoop()
        loop.approvedAsk(Self.verdict(loop, entering: .typeAt(text: "a", at: Self.point), at: Self.search, marked: true))
        #expect(loop.approvedWebFields.isEmpty)
    }

    @Test func approvingAFieldAskOnAPageWithNoAddressApprovesNothing() {
        var loop = TaskLoop()
        let onNoPage = StepTarget(
            appPID: 501, appName: "Safari", kind: .textField, label: "Search", isSecure: false, takesText: true,
            frame: CGRect(x: 10, y: 10, width: 200, height: 24), place: .web(page: nil)
        )
        loop.approvedAsk(Self.verdict(loop, entering: .typeAt(text: "a", at: Self.point), at: onNoPage))
        #expect(loop.approvedWebFields.isEmpty)
        #expect(Self.verdict(loop, entering: .typeAt(text: "a", at: Self.point), at: onNoPage) != .run)
    }

    @Test func aFieldOutsideAWebAreaNeedsNoApproval() {
        let loop = TaskLoop()
        #expect(Self.verdict(loop, entering: .typeAt(text: "a", at: Self.point), at: Self.field("Title", inWebArea: false)) == .run)
    }

    static let page = "https://shop.example.com/cart"

    static func onPage(_ label: String, page: String? = page) -> StepTarget {
        StepTarget(
            appPID: 501, appName: "Safari", kind: .button, label: label, isSecure: false, takesText: false,
            frame: CGRect(x: 10, y: 40, width: 80, height: 24), place: .web(page: page)
        )
    }

    /// The verdict Wield gives a click at the target in the pointed app, given the loop's approvals.
    static func verdict(_ loop: TaskLoop, clicking target: StepTarget) -> StepRisk.Verdict {
        StepRisk.verdict(
            for: .click(at: point), target: target, ownPID: 77, markedByModel: false, formChangedThisTask: loop.formChangedThisTask,
            heldShortcuts: [], pointedPID: 501, approvedWebFields: loop.approvedWebFields, approvedPages: loop.approvedPages
        )
    }

    @Test func aNewTaskHasNoApprovedPages() {
        #expect(TaskLoop().approvedPages.isEmpty)
    }

    @Test func approvingAPageAskApprovesThatPageForLaterSteps() {
        var loop = TaskLoop()
        let asked = Self.verdict(loop, clicking: Self.onPage("Next"))
        #expect(asked != .run)
        loop.approvedAsk(asked)
        #expect(loop.approvedPages == [Self.page])
        #expect(Self.verdict(loop, clicking: Self.onPage("4")) == .run)
    }

    @Test func approvingAnotherAskOnThePageDoesNotApproveThePage() {
        var loop = TaskLoop()
        let asked = Self.verdict(loop, clicking: Self.onPage("Send"))
        #expect(asked == .ask(reason: "The button \"Send\" can send or submit something."))
        loop.approvedAsk(asked)
        #expect(loop.approvedPages.isEmpty)
        #expect(Self.verdict(loop, clicking: Self.onPage("4")) != .run)
    }

    @Test func approvingAModelMarkDoesNotApproveThePage() {
        var loop = TaskLoop()
        let asked = StepRisk.verdict(
            for: .click(at: Self.point), target: Self.onPage("Next"), ownPID: 77, markedByModel: true, formChangedThisTask: false,
            heldShortcuts: [], pointedPID: 501, approvedWebFields: [], approvedPages: []
        )
        loop.approvedAsk(asked)
        #expect(loop.approvedPages.isEmpty)
    }

    @Test func approvingAnAskOnAPageWithNoAddressApprovesNothing() {
        var loop = TaskLoop()
        loop.approvedAsk(Self.verdict(loop, clicking: Self.onPage("Next", page: nil)))
        #expect(loop.approvedPages.isEmpty)
        #expect(Self.verdict(loop, clicking: Self.onPage("Next", page: nil)) != .run)
    }

    @Test func aStepThatRanOnAPageDoesNotApproveIt() {
        var loop = TaskLoop()
        loop.stepTaken(.click(at: Self.point), target: Self.onPage("Next"))
        loop.stepTaken(.scroll(at: Self.point, lines: 3), target: Self.onPage("Next"))
        #expect(loop.approvedPages.isEmpty)
    }
}
