import Foundation
import Testing
@testable import WieldCore

// Acceptance tests for docs/plans/2026-12-14-computer-control-actions.
// Each test names its slice. Run one slice with `swift test --filter '<test names>'`.

@Suite struct ActionReplyTests {
    private let editable = ActionScope.element(text: .replaceable, controls: [], listCut: false)

    // Slice 1
    @Test func readsAReplaceBlockOrSaysWhyItCannot() throws {
        // A reply with no block, and a block of []: no steps and no error.
        #expect(try ActionReply.steps(in: "It means the build failed.", scope: nil) == [])
        #expect(try ActionReply.steps(in: "Nothing to change.\n<wield_actions>[]</wield_actions>", scope: editable) == [])

        // Text, then a block: the text shows, and the step is one trimmed replace.
        let reply = """
            I fixed the spelling.
            <wield_actions>[{"action":"replace","text":"  the cat sat \\n"}]</wield_actions>
            """
        #expect(ActionReply.visibleText(reply).trimmingCharacters(in: .whitespacesAndNewlines) == "I fixed the spelling.")
        #expect(try ActionReply.steps(in: reply, scope: editable) == [.replace(text: "the cat sat")])

        // A block inside a Markdown code fence: steps parse, and the fence lines do not show.
        let fenced = """
            Here is the fix.
            ```
            <wield_actions>[{"action":"replace","text":"the cat sat"}]</wield_actions>
            ```
            """
        #expect(ActionReply.visibleText(fenced).trimmingCharacters(in: .whitespacesAndNewlines) == "Here is the fix.")
        #expect(try ActionReply.steps(in: fenced, scope: editable) == [.replace(text: "the cat sat")])

        // Extra keys in a step are ignored. An empty replace is accepted.
        let extraKey = #"<wield_actions>[{"action":"replace","text":"Hi","reason":"typo"}]</wield_actions>"#
        #expect(try ActionReply.steps(in: extraKey, scope: editable) == [.replace(text: "Hi")])
        let empty = #"<wield_actions>[{"action":"replace","text":""}]</wield_actions>"#
        #expect(try ActionReply.steps(in: empty, scope: editable) == [.replace(text: "")])

        // Step text of 10,000 characters is accepted. 10,001 gives textTooLong(step: 1).
        let longest = String(repeating: "a", count: 10_000)
        let atLimit = #"<wield_actions>[{"action":"replace","text":""# + longest + #""}]</wield_actions>"#
        #expect(try ActionReply.steps(in: atLimit, scope: editable) == [.replace(text: longest)])
        let overLimit = #"<wield_actions>[{"action":"replace","text":""# + longest + #"a"}]</wield_actions>"#
        #expect(throws: ActionReplyError.textTooLong(step: 1)) {
            try ActionReply.steps(in: overLimit, scope: editable)
        }

        // An open tag with no close tag: the shown text stops at the tag, and steps give unfinished.
        let unfinished = """
            Fixing it now.
            <wield_actions>[{"action":"replace",
            """
        #expect(ActionReply.visibleText(unfinished).trimmingCharacters(in: .whitespacesAndNewlines) == "Fixing it now.")
        #expect(throws: ActionReplyError.unfinished) {
            try ActionReply.steps(in: unfinished, scope: editable)
        }

        // Two blocks give moreThanOneList.
        let twoBlocks = """
            <wield_actions>[{"action":"replace","text":"one"}]</wield_actions>
            <wield_actions>[{"action":"replace","text":"two"}]</wield_actions>
            """
        #expect(throws: ActionReplyError.moreThanOneList) {
            try ActionReply.steps(in: twoBlocks, scope: editable)
        }

        // Malformed JSON, the unknown action `scroll`, and a replace with no `text` key
        // read "Wield cannot read the actions in this reply: <detail>."
        // `scroll` stays unknown in every slice, so this row holds after slices 3 and 5.
        let malformed = #expect(throws: ActionReplyError.self) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"replace",</wield_actions>"#, scope: editable)
        }
        #expect(malformed?.errorDescription?.hasPrefix("Wield cannot read the actions in this reply: ") == true)
        #expect(malformed?.errorDescription?.hasSuffix(".") == true)
        let scroll = #expect(throws: ActionReplyError.unknownAction("scroll")) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"scroll"}]</wield_actions>"#, scope: editable)
        }
        #expect(scroll?.errorDescription?.hasPrefix("Wield cannot read the actions in this reply: ") == true)
        let noText = #expect(throws: ActionReplyError.self) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"replace"}]</wield_actions>"#, scope: editable)
        }
        #expect(noText?.errorDescription?.hasPrefix("Wield cannot read the actions in this reply: ") == true)

        // A second replace gives lateReplace(step: 2).
        let twoReplaces = #"<wield_actions>[{"action":"replace","text":"B"},{"action":"replace","text":"C"}]</wield_actions>"#
        let late = #expect(throws: ActionReplyError.lateReplace(step: 2)) {
            try ActionReply.steps(in: twoReplaces, scope: editable)
        }
        #expect(late?.errorDescription == "Step 2 replaces text after an earlier step changed text, and Wield allows one replace, before any typing.")

        // Scope .readOnly gives notEditable. Scope .tooLong gives tooLong.
        let fix = #"<wield_actions>[{"action":"replace","text":"the cat sat"}]</wield_actions>"#
        let readOnly = #expect(throws: ActionReplyError.notEditable) {
            try ActionReply.steps(in: fix, scope: .element(text: .readOnly, controls: [], listCut: false))
        }
        #expect(readOnly?.errorDescription == "The text you pointed at is not editable, so Wield cannot replace it.")
        #expect(throws: ActionReplyError.tooLong) {
            try ActionReply.steps(in: fix, scope: .element(text: .tooLong, controls: [], listCut: false))
        }

        // Scope .unavailable and a nil scope give cannotAct.
        let dragged = "a dragged area has no element that Wield can act on. Tell the user to point at the element instead"
        let unavailable = #expect(throws: ActionReplyError.cannotAct(reason: dragged)) {
            try ActionReply.steps(in: fix, scope: .unavailable(reason: dragged))
        }
        #expect(unavailable?.errorDescription == "Wield cannot act here: \(dragged).")
        let noContext = #expect(throws: ActionReplyError.self) {
            try ActionReply.steps(in: fix, scope: nil)
        }
        #expect(noContext?.errorDescription?.hasPrefix("Wield cannot act here: ") == true)
    }

    // Slice 3
    @Test func pressNeedsAControlTheCardNamesAlone() throws {
        let replyButton = PointControl(id: 1, kind: .button, label: "Reply")
        let forwardButton = PointControl(id: 2, kind: .button, label: "Forward")
        let message = ActionScope.element(text: .readOnly, controls: [replyButton, forwardButton], listCut: false)
        let pressOne = #"<wield_actions>[{"action":"press","control":1}]</wield_actions>"#
        let pressTwo = #"<wield_actions>[{"action":"press","control":2}]</wield_actions>"#

        // A listed control with a label is accepted.
        #expect(try ActionReply.steps(in: pressOne, scope: message) == [.press(control: 1)])

        // Control 0 and control n+1 give unknownControl.
        #expect(throws: ActionReplyError.unknownControl(0)) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"press","control":0}]</wield_actions>"#, scope: message)
        }
        #expect(throws: ActionReplyError.unknownControl(3)) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"press","control":3}]</wield_actions>"#, scope: message)
        }

        // A button and a link both labeled "Reply" give ambiguousControl.
        let buttonAndLink = ActionScope.element(
            text: .readOnly,
            controls: [PointControl(id: 1, kind: .button, label: "Reply"), PointControl(id: 2, kind: .link, label: "Reply")],
            listCut: false
        )
        let ambiguous = #expect(throws: ActionReplyError.ambiguousControl(label: "Reply")) {
            try ActionReply.steps(in: pressOne, scope: buttonAndLink)
        }
        #expect(ambiguous?.errorDescription == "More than one control here is labeled \"Reply\", so point at the one you mean and ask again.")

        // A textField and a textArea both labeled "Comment" give ambiguousControl.
        let fieldAndArea = ActionScope.element(
            text: .readOnly,
            controls: [PointControl(id: 1, kind: .textField, label: "Comment"), PointControl(id: 2, kind: .textArea, label: "Comment")],
            listCut: false
        )
        #expect(throws: ActionReplyError.ambiguousControl(label: "Comment")) {
            try ActionReply.steps(in: pressOne, scope: fieldAndArea)
        }

        // Two labels equal in their first 47 characters give ambiguousControl. These are the
        // 48-character card labels of "…to production" and "…to staging".
        let shortened = "Approve the deployment of the billing service t…"
        let sameStart = ActionScope.element(
            text: .readOnly,
            controls: [PointControl(id: 1, kind: .button, label: shortened), PointControl(id: 2, kind: .button, label: shortened)],
            listCut: false
        )
        #expect(throws: ActionReplyError.ambiguousControl(label: shortened)) {
            try ActionReply.steps(in: pressOne, scope: sameStart)
        }

        // A text field and a button both labeled "Search": a press on the button is accepted.
        let fieldAndButton = ActionScope.element(
            text: .readOnly,
            controls: [PointControl(id: 1, kind: .textField, label: "Search"), PointControl(id: 2, kind: .button, label: "Search")],
            listCut: false
        )
        #expect(try ActionReply.steps(in: pressTwo, scope: fieldAndButton) == [.press(control: 2)])

        // A nil label gives unlabeledControl. A cut list gives controlListCut.
        let unlabeled = #expect(throws: ActionReplyError.unlabeledControl) {
            try ActionReply.steps(
                in: pressOne,
                scope: .element(text: .readOnly, controls: [PointControl(id: 1, kind: .button, label: nil)], listCut: false)
            )
        }
        #expect(unlabeled?.errorDescription == "The control has no label, so Wield cannot show you which one it would use.")
        let cut = #expect(throws: ActionReplyError.controlListCut) {
            try ActionReply.steps(in: pressOne, scope: .element(text: .readOnly, controls: [replyButton], listCut: true))
        }
        #expect(cut?.errorDescription == "The area you pointed at has more controls than Wield lists, so point at a smaller area and ask again.")

        // A list of one control is accepted.
        #expect(try ActionReply.steps(in: pressOne, scope: .element(text: .readOnly, controls: [replyButton], listCut: false)) == [.press(control: 1)])

        // 10 steps are accepted. 11 give tooManySteps.
        let press = #"{"action":"press","control":1}"#
        let tenPresses = "<wield_actions>[" + Array(repeating: press, count: 10).joined(separator: ",") + "]</wield_actions>"
        let elevenPresses = "<wield_actions>[" + Array(repeating: press, count: 11).joined(separator: ",") + "]</wield_actions>"
        #expect(try ActionReply.steps(in: tenPresses, scope: message) == Array(repeating: .press(control: 1), count: 10))
        #expect(throws: ActionReplyError.tooManySteps) {
            try ActionReply.steps(in: elevenPresses, scope: message)
        }

        // A replace, then a press, is accepted.
        let replaceThenPress = #"<wield_actions>[{"action":"replace","text":"Thanks"},{"action":"press","control":1}]</wield_actions>"#
        let editableWithReply = ActionScope.element(text: .replaceable, controls: [replyButton], listCut: false)
        #expect(try ActionReply.steps(in: replaceThenPress, scope: editableWithReply) == [.replace(text: "Thanks"), .press(control: 1)])
    }

    // Slice 5
    @Test func typeAddsTextOnlyWhereTheCardSays() throws {
        let sendButton = PointControl(id: 1, kind: .button, label: "Send")
        let commentField = PointControl(id: 2, kind: .textField, label: "Comment")
        let form = ActionScope.element(text: .readOnly, controls: [sendButton, commentField], listCut: false)

        // A type with no control, and a type into a listed text control, are accepted.
        let atFocus = #"<wield_actions>[{"action":"type","text":"Thanks!"}]</wield_actions>"#
        #expect(try ActionReply.steps(in: atFocus, scope: form) == [.type(text: "Thanks!", control: nil)])
        let intoComment = #"<wield_actions>[{"action":"type","text":"Looks good","control":2}]</wield_actions>"#
        #expect(try ActionReply.steps(in: intoComment, scope: form) == [.type(text: "Looks good", control: 2)])

        // Empty text gives missingText.
        #expect(throws: ActionReplyError.missingText(step: 1)) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"type","text":""}]</wield_actions>"#, scope: form)
        }

        // A control that takes no text gives takesNoText.
        #expect(throws: ActionReplyError.takesNoText(control: 1)) {
            try ActionReply.steps(in: #"<wield_actions>[{"action":"type","text":"Hi","control":1}]</wield_actions>"#, scope: form)
        }

        // A textField and a textArea both labeled "Comment" give ambiguousControl.
        let fieldAndArea = ActionScope.element(
            text: .readOnly,
            controls: [PointControl(id: 1, kind: .textField, label: "Comment"), PointControl(id: 2, kind: .textArea, label: "Comment")],
            listCut: false
        )
        let typeIntoOne = #"<wield_actions>[{"action":"type","text":"Looks good","control":1}]</wield_actions>"#
        let ambiguous = #expect(throws: ActionReplyError.ambiguousControl(label: "Comment")) {
            try ActionReply.steps(in: typeIntoOne, scope: fieldAndArea)
        }
        #expect(ambiguous?.errorDescription == "More than one control here is labeled \"Comment\", so point at the one you mean and ask again.")

        // A cut list gives controlListCut.
        let cutList = ActionScope.element(text: .readOnly, controls: [PointControl(id: 1, kind: .textField, label: "Comment")], listCut: true)
        #expect(throws: ActionReplyError.controlListCut) {
            try ActionReply.steps(in: typeIntoOne, scope: cutList)
        }

        // A type, then a replace, gives lateReplace(step: 2).
        let editableForm = ActionScope.element(text: .replaceable, controls: [sendButton, commentField], listCut: false)
        let typeThenReplace = #"<wield_actions>[{"action":"type","text":"Hi"},{"action":"replace","text":"Hello"}]</wield_actions>"#
        let late = #expect(throws: ActionReplyError.lateReplace(step: 2)) {
            try ActionReply.steps(in: typeThenReplace, scope: editableForm)
        }
        #expect(late?.errorDescription == "Step 2 replaces text after an earlier step changed text, and Wield allows one replace, before any typing.")

        // A replace then a type, and a press then a type, are accepted.
        let replaceThenType = #"<wield_actions>[{"action":"replace","text":"Hello"},{"action":"type","text":"Hi"}]</wield_actions>"#
        #expect(try ActionReply.steps(in: replaceThenType, scope: editableForm) == [.replace(text: "Hello"), .type(text: "Hi", control: nil)])
        let pressThenType = #"<wield_actions>[{"action":"press","control":1},{"action":"type","text":"Hi"}]</wield_actions>"#
        #expect(try ActionReply.steps(in: pressThenType, scope: form) == [.press(control: 1), .type(text: "Hi", control: nil)])
    }
}

@Suite struct WriteVerdictTests {
    // Slice 1
    @Test func acceptsOnlyTheApprovedChangeToTheWholeField() {
        // A replace inside the value, an empty field filled, and an insert at a cursor give applied.
        #expect(WriteVerdict.compare(before: "teh cat sat", after: "the cat sat", write: NSRange(location: 0, length: 3), text: "the") == .applied)
        #expect(WriteVerdict.compare(before: "", after: "Hello", write: NSRange(location: 0, length: 0), text: "Hello") == .applied)
        #expect(WriteVerdict.compare(before: "Hi there", after: "Hi, there", write: NSRange(location: 2, length: 0), text: ",") == .applied)

        // No change gives unchanged.
        #expect(WriteVerdict.compare(before: "teh cat sat", after: "teh cat sat", write: NSRange(location: 0, length: 3), text: "the") == .unchanged)

        // A change outside the write range gives unexpected.
        #expect(WriteVerdict.compare(before: "teh cat sat", after: "the cat sit", write: NSRange(location: 0, length: 3), text: "the") == .unexpected)

        // CRLF turned into LF outside the range gives unexpected.
        #expect(WriteVerdict.compare(before: "teh cat\r\nsat", after: "the cat\nsat", write: NSRange(location: 0, length: 3), text: "the") == .unexpected)

        // The new text stored as e plus U+0301 where Wield wrote U+00E9 gives unexpected,
        // though Swift String == calls them equal.
        #expect(WriteVerdict.compare(before: "cafe ok", after: "cafe\u{301} ok", write: NSRange(location: 0, length: 4), text: "caf\u{E9}") == .unexpected)

        // U+00A0 where Wield wrote a space gives applied.
        #expect(WriteVerdict.compare(before: "teh cat", after: "the\u{A0}big cat", write: NSRange(location: 0, length: 3), text: "the big") == .applied)
    }
}

@Suite struct ActionRunTests {
    private let accessibilityOff = "Wield needs the Accessibility permission to act. Turn it on in Wield Settings."
    private let elementGone = "The element is gone. Point at it again."

    // Slice 1
    @Test func summaryStatesHowFarTheRunGot() {
        // A new run is in phase proposed with no summary.
        let proposal = ActionRun(steps: [.replace(text: "the cat sat")], replacing: "teh cat sat")
        #expect(proposal.phase == .proposed)
        #expect(proposal.summary == nil)

        // One done step reads "Done. Ran 1 of 1 step." Two done steps read "Done. Ran 2 of 2 steps."
        var oneStep = proposal
        oneStep.approve()
        oneStep.record(.done)
        oneStep.chunkEnded()
        #expect(oneStep.phase == .finished)
        #expect(oneStep.summary == "Done. Ran 1 of 1 step.")

        var twoSteps = ActionRun(steps: [.press(control: 1), .press(control: 2)], replacing: nil)
        twoSteps.approve()
        twoSteps.record(.done)
        twoSteps.record(.done)
        twoSteps.chunkEnded()
        #expect(twoSteps.summary == "Done. Ran 2 of 2 steps.")

        // Step 1 of 2 fails: step 2 is skipped, and the summary reads "Step 1 of 2 failed: <reason>".
        var failed = ActionRun(steps: [.press(control: 1), .press(control: 2)], replacing: nil)
        failed.approve()
        failed.record(.failed(reason: elementGone))
        failed.chunkEnded()
        #expect(failed.states == [.failed(elementGone), .skipped])
        #expect(failed.summary == "Step 1 of 2 failed: The element is gone. Point at it again.")

        // block(reason:) on a proposal reads "Nothing ran. <reason>".
        var blocked = proposal
        blocked.block(reason: accessibilityOff)
        #expect(blocked.summary == "Nothing ran. Wield needs the Accessibility permission to act. Turn it on in Wield Settings.")

        // dismiss() on a proposal reads "Not run."
        var dismissed = proposal
        dismissed.dismiss()
        #expect(dismissed.summary == "Not run.")

        // approve() on a finished run, record(_:) on a proposal, and dismiss() on a running run change nothing.
        var approvedAgain = oneStep
        approvedAgain.approve()
        #expect(approvedAgain == oneStep)

        var recordedEarly = proposal
        recordedEarly.record(.done)
        #expect(recordedEarly == proposal)

        var running = proposal
        running.approve()
        var dismissedWhileRunning = running
        dismissedWhileRunning.dismiss()
        #expect(running.phase == .running)
        #expect(dismissedWhileRunning == running)
    }

    // Slice 4
    @Test func stopEndsTheRunAfterTheStepInFlight() {
        let twoPresses: [ActionStep] = [.press(control: 1), .press(control: 2)]

        // stop() in phase running gives stopping and "Stopping after the current step."
        var run = ActionRun(steps: twoPresses, replacing: nil)
        run.approve()
        run.stop()
        #expect(run.phase == .stopping)
        #expect(run.summary == "Stopping after the current step.")

        // approve() in stopping changes nothing.
        var approvedWhileStopping = run
        approvedWhileStopping.approve()
        #expect(approvedWhileStopping == run)

        // A record(_:) in stopping counts.
        run.record(.done)
        #expect(run.states.first == .done)

        // chunkEnded() from stopping gives stopped and "Stopped. Ran 1 of 2 steps."
        run.chunkEnded()
        #expect(run.phase == .stopped)
        #expect(run.summary == "Stopped. Ran 1 of 2 steps.")

        // A failed step in flight adds " Step 1 failed: <reason>".
        var failedInFlight = ActionRun(steps: twoPresses, replacing: nil)
        failedInFlight.approve()
        failedInFlight.stop()
        failedInFlight.record(.failed(reason: elementGone))
        failedInFlight.chunkEnded()
        #expect(failedInFlight.summary == "Stopped. Ran 0 of 2 steps. Step 1 failed: The element is gone. Point at it again.")

        // stop() on a proposal or a finished run changes nothing.
        let proposal = ActionRun(steps: twoPresses, replacing: nil)
        var stoppedProposal = proposal
        stoppedProposal.stop()
        #expect(stoppedProposal == proposal)

        var finished = ActionRun(steps: twoPresses, replacing: nil)
        finished.approve()
        finished.record(.done)
        finished.record(.done)
        finished.chunkEnded()
        var stoppedFinished = finished
        stoppedFinished.stop()
        #expect(finished.phase == .finished)
        #expect(stoppedFinished == finished)
    }

    // Slice 5
    @Test func pressAfterRunTimeTypingWaitsForContinue() {
        let typeThenPress: [ActionStep] = [.type(text: "Thanks!", control: nil), .press(control: 1)]

        // [type, press] waits before step 2.
        var waiting = ActionRun(steps: typeThenPress, replacing: nil)
        waiting.approve()
        waiting.record(.done)
        waiting.chunkEnded()
        #expect(waiting.phase == .waiting)
        #expect(waiting.summary == nil)

        // [type with control, press] and [press, type] do not wait.
        #expect(ActionRun.needsSecondApproval(before: 1, in: [.type(text: "Thanks!", control: 2), .press(control: 1)]) == false)
        #expect(ActionRun.needsSecondApproval(before: 1, in: [.press(control: 1), .type(text: "Thanks!", control: nil)]) == false)

        // [type, press, press] waits before each press.
        var twoWaits = ActionRun(steps: [.type(text: "Thanks!", control: nil), .press(control: 1), .press(control: 2)], replacing: nil)
        twoWaits.approve()
        twoWaits.record(.done)
        twoWaits.chunkEnded()
        #expect(twoWaits.phase == .waiting)
        twoWaits.approve()
        twoWaits.record(.done)
        twoWaits.chunkEnded()
        #expect(twoWaits.phase == .waiting)

        // A failure in the first chunk gives finished and no wait.
        var failedFirst = ActionRun(steps: typeThenPress, replacing: nil)
        failedFirst.approve()
        failedFirst.record(.failed(reason: "No text field has focus in Mail."))
        failedFirst.chunkEnded()
        #expect(failedFirst.phase == .finished)
        #expect(failedFirst.summary == "Step 1 of 2 failed: No text field has focus in Mail.")

        // Continue, then a done step, reads "Done. Ran 2 of 2 steps."
        var continued = waiting
        continued.approve()
        continued.record(.done)
        continued.chunkEnded()
        #expect(continued.summary == "Done. Ran 2 of 2 steps.")

        // block(reason:) from waiting reads "Ran 1 of 2 steps. <reason>".
        var blocked = waiting
        blocked.block(reason: accessibilityOff)
        #expect(blocked.summary == "Ran 1 of 2 steps. Wield needs the Accessibility permission to act. Turn it on in Wield Settings.")

        // stop() from waiting reads "Stopped. Ran 1 of 2 steps."
        var stopped = waiting
        stopped.stop()
        #expect(stopped.phase == .stopped)
        #expect(stopped.summary == "Stopped. Ran 1 of 2 steps.")
    }

    // Slice 6
    @Test func historyNoteTellsTheModelWhatRan() {
        let twoPresses: [ActionStep] = [.press(control: 1), .press(control: 2)]

        // Finished with every step done.
        var allDone = ActionRun(steps: twoPresses, replacing: nil)
        allDone.approve()
        allDone.record(.done)
        allDone.record(.done)
        allDone.chunkEnded()
        #expect(allDone.historyNote == "(Wield ran 2 of 2 proposed steps.)")

        // Finished with a failure.
        var failed = ActionRun(steps: twoPresses, replacing: nil)
        failed.approve()
        failed.record(.done)
        failed.record(.failed(reason: elementGone))
        failed.chunkEnded()
        #expect(failed.historyNote.contains("Wield ran 1 of 2 proposed steps"))

        // Stopped.
        var stopped = ActionRun(steps: twoPresses, replacing: nil)
        stopped.approve()
        stopped.stop()
        stopped.record(.done)
        stopped.chunkEnded()
        #expect(stopped.historyNote.contains("Wield ran 1 of 2 proposed steps"))

        // Blocked.
        var blocked = ActionRun(steps: twoPresses, replacing: nil)
        blocked.block(reason: accessibilityOff)
        #expect(blocked.historyNote.contains("Wield ran 0 of 2 proposed steps"))

        // Dismissed.
        var dismissed = ActionRun(steps: twoPresses, replacing: nil)
        dismissed.dismiss()
        #expect(dismissed.historyNote == "(The user did not run the proposed steps.)")
    }
}

@Suite struct EditRangeTests {
    // Slice 2
    @Test func paragraphCoversTheWholeParagraphAroundThePointer() {
        // A 3,000-unit paragraph, pointer near its first line, read starting at a non-zero
        // textStart: .range with the full length, in value offsets.
        // Value: "Intro.\n" (0..<7), 3,000 units of paragraph (7..<3007), "\nOutro." (3007..<3014).
        let paragraph = String(repeating: "w", count: 3_000)
        let readFromTwo = "tro.\n" + paragraph + "\nOutro."
        #expect(EditRange.paragraph(around: 10, in: readFromTwo, textStart: 2, valueLength: 3_014) == .range(NSRange(location: 7, length: 3_000)))

        // A paragraph that reaches a read edge inside the value: .cut with the part inside the read.
        // Value: 3,000 units of paragraph (0..<3000), then "\nNext." (3000..<3006). The read starts at 1,000.
        let readFromThousand = String(repeating: "w", count: 2_000) + "\nNext."
        #expect(EditRange.paragraph(around: 1_500, in: readFromThousand, textStart: 1_000, valueLength: 3_006) == .cut(NSRange(location: 1_000, length: 2_000)))

        // A paragraph that reaches the start or the end of the value: .range.
        // Value: "First.\nSecond." (14 units).
        #expect(EditRange.paragraph(around: 2, in: "First.\nSec", textStart: 0, valueLength: 14) == .range(NSRange(location: 0, length: 6)))
        #expect(EditRange.paragraph(around: 10, in: ".\nSecond.", textStart: 5, valueLength: 14) == .range(NSRange(location: 7, length: 7)))

        // A line end of \n, \r\n, or U+2029 is left out of the range.
        #expect(EditRange.paragraph(around: 1, in: "One.\nTwo.", textStart: 0, valueLength: 9) == .range(NSRange(location: 0, length: 4)))
        #expect(EditRange.paragraph(around: 1, in: "One.\r\nTwo.", textStart: 0, valueLength: 10) == .range(NSRange(location: 0, length: 4)))
        #expect(EditRange.paragraph(around: 1, in: "One.\u{2029}Two.", textStart: 0, valueLength: 9) == .range(NSRange(location: 0, length: 4)))

        // An emoji before the pointer: offsets count UTF-16 units.
        // Value: two emoji (4 units), "\n", then "Hi there." at 5..<14.
        #expect(EditRange.paragraph(around: 6, in: "\u{1F600}\u{1F600}\nHi there.", textStart: 0, valueLength: 14) == .range(NSRange(location: 5, length: 9)))
    }

    // Slice 6
    @Test func afterWriteFollowsTheTextWieldWrote() {
        let edit = NSRange(location: 10, length: 5)

        // A replace gives the range of the new text.
        #expect(EditRange.afterWrite(edit: edit, write: edit, newLength: 8) == NSRange(location: 10, length: 8))

        // An insert before the range shifts it.
        #expect(EditRange.afterWrite(edit: edit, write: NSRange(location: 3, length: 0), newLength: 4) == NSRange(location: 14, length: 5))

        // An insert inside the range or at either end grows it.
        #expect(EditRange.afterWrite(edit: edit, write: NSRange(location: 12, length: 0), newLength: 4) == NSRange(location: 10, length: 9))
        #expect(EditRange.afterWrite(edit: edit, write: NSRange(location: 10, length: 0), newLength: 4) == NSRange(location: 10, length: 9))
        #expect(EditRange.afterWrite(edit: edit, write: NSRange(location: 15, length: 0), newLength: 4) == NSRange(location: 10, length: 9))

        // An insert after the range leaves it.
        #expect(EditRange.afterWrite(edit: edit, write: NSRange(location: 20, length: 0), newLength: 4) == edit)
    }
}

@Suite struct ActionWordingTests {
    // Slice 2
    @Test func replaceLineShowsTheStartOfTheReplacedText() {
        // A short replaced text reads `Replace "<text>" in TextEdit with:`.
        #expect(ActionStep.replace(text: "The results are ready.").wording(controls: [], appName: "TextEdit", replacing: "The results is ready.")
            == "Replace \"The results is ready.\" in TextEdit with:")

        // A replaced text over 48 characters shows its first 47 and "…".
        let long = "This paragraph explains why the quarterly numbers moved so much."
        #expect(ActionStep.replace(text: "Shorter.").wording(controls: [], appName: "TextEdit", replacing: long)
            == "Replace \"This paragraph explains why the quarterly numbe…\" in TextEdit with:")

        // An empty replacement reads `Delete "<start>" in TextEdit.`
        // The whitespace rule stays with TextFlatteningTests.snippetIsOneLine.
        #expect(ActionStep.replace(text: "").wording(controls: [], appName: "TextEdit", replacing: "The results is ready.")
            == "Delete \"The results is ready.\" in TextEdit.")
    }

    // Slice 3: one row per Kind, with the noun from the design table. The nine nouns are distinct.
    @Test(arguments: [
        (PointControl.Kind.button, "button"),
        (.link, "link"),
        (.checkBox, "checkbox"),
        (.radioButton, "radio button"),
        (.popUpButton, "pop-up button"),
        (.menuButton, "menu button"),
        (.textField, "text field"),
        (.textArea, "text area"),
        (.comboBox, "combo box"),
    ])
    func pressLineNamesTheControlByItsKindAndLabel(kind: PointControl.Kind, noun: String) {
        let control = PointControl(id: 1, kind: kind, label: "Reply")
        #expect(ActionStep.press(control: 1).wording(controls: [control], appName: "Safari", replacing: nil)
            == "Click the \(noun) \"Reply\".")
    }

    // Slice 5
    @Test func typeLineNamesWhereTheTextGoes() {
        // A listed text field reads `Add this text at the cursor in the text field "Comment":`.
        let comment = PointControl(id: 2, kind: .textField, label: "Comment")
        #expect(ActionStep.type(text: "Looks good", control: 2).wording(controls: [PointControl(id: 1, kind: .button, label: "Send"), comment], appName: "Safari", replacing: nil)
            == "Add this text at the cursor in the text field \"Comment\":")

        // No control reads `Add this text at the cursor in the field with focus in Mail:`.
        #expect(ActionStep.type(text: "Thanks!", control: nil).wording(controls: [], appName: "Mail", replacing: nil)
            == "Add this text at the cursor in the field with focus in Mail:")
    }
}
