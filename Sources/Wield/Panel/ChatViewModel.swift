import AppKit
import Observation
import WieldCore

struct ChatChip {
    let icon: NSImage?
    let title: String
    let snippet: String?
}

@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var draft = ""
    var isStreaming = false
    var errorText: String?
    var focusRequests = 0
    var inputMode: InputMode
    var isListening = false
    var actionRuns: [UUID: ActionRun] = [:]
    #if WIELD_TEST_HOOKS
    /// The visible ask-row, status-row, and input-bar buttons as last drawn, by title. Frames are
    /// in the panel content's top-left space.
    var buttonFrames: [String: DrawnButton] = [:]
    #endif
    let chip: ChatChip?
    let appState: AppState

    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onOpenSettings: () -> Void = {}
    @ObservationIgnored var onTakeKeyboard: () -> Void = {}
    @ObservationIgnored var onReleaseKeyboard: () -> Void = {}
    @ObservationIgnored private let captureTask: Task<PointCapture?, Never>
    @ObservationIgnored private let reader: ElementReader
    @ObservationIgnored private var capture: PointCapture?
    @ObservationIgnored private var captureLoaded = false
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var runWatch: Stopwatch?
    @ObservationIgnored private var stopWatch: Stopwatch?
    @ObservationIgnored private var runEscToken: HotKeyCenter.Token?
    /// The task the last user message started, once its reply had steps.
    private(set) var loop: TaskLoop? {
        didSet { loopChanged(from: oldValue) }
    }
    @ObservationIgnored private var lookTask: Task<Void, Never>?
    @ObservationIgnored private var loopTurns = 0
    /// The number of the newest turn: the reply to a user message, or a look and its reply.
    /// A task keeps the number of the turn that started it, and changes the loop only while
    /// that turn is the newest, so a cancelled task that returns late leaves a newer turn alone.
    @ObservationIgnored private var currentTurn = 0
    @ObservationIgnored private var loopTurnWatch: Stopwatch?
    /// Where the chunk that waits at an ask runs again on Approve.
    @ObservationIgnored private var waitingAt: ResumePoint?
    /// The connection the task started on, which every loop turn uses.
    @ObservationIgnored private var taskConnection: (connection: any Connection, id: UUID?, sendsPictures: Bool)?
    @ObservationIgnored private let watcher = InputWatcher()
    /// The first input from the user while the reply to a user message streams.
    @ObservationIgnored private var heldInput: TaskLoop.Pause?
    @ObservationIgnored private var loopStartedPaused = false

    private struct Batch {
        let messageID: UUID
        let plan: ActionPlan
    }

    /// Where Approve runs a chunk again: the batch, and the press before the step Wield asked about.
    private struct ResumePoint {
        let batch: Batch
        let afterPress: ElementReader.PressFocus?
    }
    @ObservationIgnored private let listener = SpeechListener()
    @ObservationIgnored private var dictationBase = ""
    @ObservationIgnored private var lastDictated = ""

    init(chip: ChatChip?, appState: AppState, captureTask: Task<PointCapture?, Never>, reader: ElementReader) {
        self.chip = chip
        self.appState = appState
        self.captureTask = captureTask
        self.reader = reader
        inputMode = appState.defaultInputMode
    }

    var canSend: Bool {
        !isStreaming && !isActing && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True until the loop ends, and while a stopped chunk still returns, so a send never
    /// reads `capture` before the chunk writes its targets back.
    var isActing: Bool {
        canStopRun || actionRuns.values.contains { if case .stopping = $0.phase { true } else { false } }
    }

    var canStopRun: Bool {
        guard let loop else { return false }
        if case .ended = loop.phase { return false }
        return true
    }

    var actionAppName: String {
        capture?.context.appName ?? chip?.title ?? "the app"
    }

    var actionControls: [PointControl] {
        guard case let .element(_, controls, _) = capture?.context.actions else { return [] }
        return controls
    }

    /// The card line for step `index`, naming what Wield read at its target once it has.
    func cardLine(of run: ActionRun, step index: Int, target: StepTarget?) -> String {
        run.steps[index].wording(controls: actionControls, appName: actionAppName, replacing: run.replacing, target: target)
    }

    /// The ask row's text while the run waits for the user.
    func askText(of run: ActionRun) -> String? {
        guard case let .waiting(index, reason, target) = run.phase else { return nil }
        return "Wield asks before step \(index + 1): \(cardLine(of: run, step: index, target: target)) \(reason)"
    }

    func send() {
        guard canSend else { return }
        let connection: any Connection
        do {
            connection = try appState.makeSelectedConnection()
        } catch {
            errorText = error.localizedDescription
            return
        }
        errorText = nil
        loop = nil
        heldInput = nil
        let selected = appState.settings.selected
        taskConnection = (connection, selected?.id, selected?.sendsPictures ?? false)
        messages.append(ChatMessage(role: .user, text: draft.trimmingCharacters(in: .whitespacesAndNewlines)))
        draft = ""
        if inputMode == .speech { startDictation() }
        let turnNumber = startTurn()
        let turn = beginReply()
        // Weak, so a monitor left running never keeps a closed panel's model alive.
        let onInput: @MainActor (TaskLoop.Pause) -> Void = { [weak self] in self?.userInput($0) }
        let onKeysHidden: @MainActor (Bool) -> Void = { [weak self] in self?.keysHiddenChanged($0) }
        streamTask = Task {
            let context = await loadCapture()?.context
            // With a pointed context the reply can hold steps, so input from now on counts.
            // It is held until the reply ends, because a plain answer must not be cut off.
            if context?.pointedArea != nil, !Task.isCancelled { watcher.start(onInput: onInput, onKeysHidden: onKeysHidden) }
            await streamReply(turn, context: context, turnNumber: turnNumber)
        }
    }

    private func startTurn() -> Int {
        currentTurn += 1
        return currentTurn
    }

    private func isCurrent(_ turnNumber: Int) -> Bool {
        turnNumber == currentTurn
    }

    /// Adds the empty reply bubble and sets `isStreaming` before any await, so the spinner
    /// shows and a second Return sends nothing. The history is the transcript before the reply.
    private func beginReply() -> (reply: ChatMessage, history: [ChatMessage]) {
        let history = PromptComposer.history(messages, runs: actionRuns)
        let reply = ChatMessage(role: .assistant, text: "")
        messages.append(reply)
        isStreaming = true
        return (reply, history)
    }

    func stop() {
        waitingAt = nil
        heldInput = nil
        watcher.stop()
        streamTask?.cancel()
        lookTask?.cancel()
        runTask?.cancel()
        loop?.stop()
        for (id, run) in actionRuns where Self.canStop(run) {
            stopWatch = stopWatch ?? Stopwatch("action-stop")
            actionRuns[id]?.stop(.user)
            if let stopped = actionRuns[id], case .stopped = stopped.phase { runChunkEnded(stopped) }
        }
    }

    private static func canStop(_ run: ActionRun) -> Bool {
        switch run.phase {
        case .running, .waiting: true
        case .stopping, .finished, .stopped, .blocked: false
        }
    }

    /// Streams one reply to the transcript so far, then runs its steps. A loop turn's request
    /// ends with the look note, which `PromptComposer.history` adds. The reply's own bubble is
    /// always tidied. The loop and the panel state change only while `turnNumber` is current.
    private func streamReply(
        _ turn: (reply: ChatMessage, history: [ChatMessage]), context: PointContext?, turnNumber: Int
    ) async {
        let (reply, history) = turn
        guard let (connection, connectionID, sendsPictures) = taskConnection else { return }
        let watch = Stopwatch("send-to-first-token")
        var sawFirstToken = false
        var ended = false
        do {
            let request = ChatRequest(context: context, messages: history)
            for try await event in connection.reply(to: request) {
                switch event {
                case let .model(name):
                    if let connectionID { appState.reportedModels[connectionID] = name }
                case let .text(piece):
                    if !sawFirstToken {
                        sawFirstToken = true
                        watch.stop()
                    }
                    append(piece, to: reply.id)
                }
            }
            if !Task.isCancelled, isCurrent(turnNumber) {
                ended = true
                replyEnded(reply.id, context: context, picture: sendsPictures ? context?.picture : nil)
            }
        } catch {
            if !Task.isCancelled, isCurrent(turnNumber) {
                errorText = error.localizedDescription
                loop?.fail(error.localizedDescription)
                dropHeldInput()
            }
        }
        if !ended, let index = messages.lastIndex(where: { $0.id == reply.id }), !messages[index].text.isEmpty {
            messages[index].notRun = .cutShort
        }
        messages.removeAll { $0.id == reply.id && $0.text.isEmpty }
        guard isCurrent(turnNumber) else { return }
        loopTurnWatch?.stop()
        loopTurnWatch = nil
        isStreaming = false
    }

    /// Parses the reply's steps and runs them at once. `picture` is the screenshot the request
    /// carried, which a click's pixels refer to. A reply with no steps ends the loop done.
    private func replyEnded(_ messageID: UUID, context: PointContext?, picture: ScreenPicture?) {
        guard let index = messages.lastIndex(where: { $0.id == messageID }) else { return }
        let plan: ActionPlan
        do {
            plan = try ActionReply.plan(in: messages[index].text, scope: context?.actions, picture: picture)
        } catch {
            messages[index].notRun = .unreadable(reason: error.localizedDescription)
            errorText = error.localizedDescription
            loop?.fail(error.localizedDescription)
            dropHeldInput()
            return
        }
        guard loop == nil else {
            loop?.planArrived(plan)
            if !plan.steps.isEmpty, loop?.phase == .acting { runBatch(plan, in: messageID, replacing: context?.text) }
            return
        }
        guard !plan.steps.isEmpty else {
            dropHeldInput()
            return
        }
        loopTurns = 1
        loopStartedPaused = heldInput != nil
        if let held = heldInput {
            // Input came while the reply streamed: the run starts paused, with no step run.
            heldInput = nil
            var run = ActionRun(plan: plan, replacing: context?.text)
            run.chunkEnded(halt: .pause(held))
            actionRuns[messageID] = run
            loop = TaskLoop(heldInput: held)
            return
        }
        loop = TaskLoop()
        onReleaseKeyboard()
        runBatch(plan, in: messageID, replacing: context?.text)
    }

    /// No loop starts from this reply, so input held during it no longer matters.
    private func dropHeldInput() {
        heldInput = nil
        if loop == nil { watcher.stop() }
    }

    private func keysHiddenChanged(_ hidden: Bool) {
        if let loop, loop.keysHidden != hidden { self.loop?.keysHidden = hidden }
    }

    /// The watcher's callback: held while the first reply streams, a pause once a loop runs.
    private func userInput(_ why: TaskLoop.Pause) {
        guard let loop else {
            heldInput = heldInput ?? why
            return
        }
        guard loop.watchesInput else { return }
        pause(why)
    }

    /// Cancels the stream, the look, or the chunk, with the same path as Stop. The steps not
    /// run are never run.
    private func pause(_ why: TaskLoop.Pause) {
        loop?.pause(why)
        streamTask?.cancel()
        lookTask?.cancel()
        runTask?.cancel()
        for (id, run) in actionRuns where Self.canStop(run) {
            actionRuns[id]?.stop(.paused(why))
        }
    }

    var canContinue: Bool {
        loop?.canContinue(streaming: isStreaming, runs: actionRuns.values) ?? false
    }

    /// Continue on the status line: rule C. Looking takes a new screenshot and asks again.
    func continueRun() {
        guard canContinue else { return }
        loop?.resume(lookBlocker: lookBlocker)
        guard loop?.phase == .looking else { return }
        onReleaseKeyboard()
        lookAgain()
    }

    private func runBatch(_ plan: ActionPlan, in messageID: UUID, replacing: String?) {
        var run = ActionRun(plan: plan, replacing: replacing)
        runWatch = runWatch ?? Stopwatch("action-run")
        let postsInput = plan.steps.contains { step in
            switch step {
            case .click, .typeAt, .key, .scroll: true
            case .replace, .press, .type, .look: false
            }
        }
        let targets = capture?.targets
        guard Permissions.accessibilityGranted, !postsInput || Permissions.inputPostingGranted else {
            run.block(reason: Permissions.accessibilityNeededToAct)
            actionRuns[messageID] = run
            loop?.fail(Permissions.accessibilityNeededToAct)
            stopRunWatchAtSummary(of: run)
            return
        }
        actionRuns[messageID] = run
        runChunk(Batch(messageID: messageID, plan: plan), from: 0, on: targets, afterPress: nil)
    }

    /// Approve on the ask row: runs the chunk again from the step Wield asked about.
    func approve(_ messageID: UUID) {
        guard let waiting = waitingAt, waiting.batch.messageID == messageID,
              case let .waiting(step, _, _) = actionRuns[messageID]?.phase else { return }
        waitingAt = nil
        actionRuns[messageID]?.approve()
        loop?.approved()
        onReleaseKeyboard()
        runChunk(waiting.batch, from: step, on: capture?.targets, afterPress: waiting.afterPress, after: Self.approveSettle)
    }

    /// The wait between a click on Approve and the approved step. Without it, the step's
    /// pointer move lands while the user's hand is still on the click that approved it.
    private static let approveSettle: Duration = .milliseconds(300)

    /// Runs the batch's steps from `first`, at most the steps the task has left. A cut chunk
    /// ends with the limit.
    private func runChunk(
        _ batch: Batch, from first: Int, on targets: ActionTargets?, afterPress: ElementReader.PressFocus?,
        after wait: Duration = .zero
    ) {
        let (messageID, plan) = (batch.messageID, batch.plan)
        let allowed = Array(plan.steps.prefix(first + (loop?.stepsLeft ?? TaskLoop.stepLimit)))
        let cut = allowed.count < plan.steps.count
        let appName = actionAppName
        let turnNumber = currentTurn
        runTask = Task {
            // A Stop during the wait cancels the task, and run then takes no step.
            if wait > .zero { try? await Task.sleep(for: wait) }
            let end = await reader.run(
                allowed, from: first, on: targets, afterPress: afterPress, appName: appName,
                gate: { index, step, target, point in
                    self.gate(messageID, index: index, step: step, target: target, point: point)
                },
                report: { index, target, result in
                    self.report(messageID, index: index, target: target, result: result)
                }
            )
            // No await between these calls: a new run must find the new targets once
            // chunkEnded ends the acting phase.
            if let updated = end.targets {
                capture?.targets = updated
                if let original = updated.edit?.original { capture?.context.text = original }
            }
            let failed = actionRuns[messageID]?.states.contains { if case .failed = $0 { true } else { false } } ?? false
            actionRuns[messageID]?.chunkEnded(halt: end.halt ?? (cut && !failed ? .limit : nil))
            guard let ended = actionRuns[messageID] else { return }
            runChunkEnded(ended)
            guard isCurrent(turnNumber) else { return }
            let resume = ResumePoint(batch: batch, afterPress: end.afterPress)
            chunkEnded(ended, resume: resume, finishesTask: plan.finishesTask && !cut)
        }
    }

    /// Moves the loop on from a chunk's end: an ask waits for Approve or Stop, anything else
    /// is rule B.
    private func chunkEnded(_ run: ActionRun, resume: ResumePoint, finishesTask: Bool) {
        switch run.phase {
        case .waiting:
            waitingAt = resume
            loop?.asked()
            return
        case let .stopped(.paused(why)):
            // A pause from the user is already in the loop. A Wield window over the point is not.
            loop?.pause(why)
            return
        default:
            break
        }
        let failure = run.states.lazy.compactMap { if case let .failed(reason) = $0 { reason } else { nil } }.first
        loop?.batchEnded(finishesTask: finishesTask, failure: failure, lookBlocker: lookBlocker)
        if loop?.phase == .looking { lookAgain() }
    }

    /// Why Wield cannot look after a batch, or nil when it can. The task's own connection
    /// decides, because the user can pick another one in the panel while the task runs.
    private var lookBlocker: TaskLoop.LookBlocker? {
        if !Permissions.screenRecordingGranted { return .screenRecording }
        if taskConnection?.sendsPictures != true { return .connection }
        return nil
    }

    /// Waits for the screen to settle, takes a screenshot of the display with only the pointed
    /// app's windows, and asks again. With no window of that app on screen the task ends: the
    /// look never falls back to other apps' windows.
    private func lookAgain() {
        let turnNumber = startTurn()
        loopTurnWatch = Stopwatch("loop-turn")
        lookTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let lookWatch = Stopwatch("look")
            let shot: Result<ScreenPicture, Screenshotter.Failure> = if let area = capture?.context.pointedArea {
                await Screenshotter.captureDisplay(holding: area, showing: capture?.pointedPID)
            } else {
                .failure(.failed)
            }
            lookWatch.stop()
            guard !Task.isCancelled, isCurrent(turnNumber), loop?.phase == .looking else { return }
            let picture: ScreenPicture
            switch shot {
            case let .success(taken):
                picture = taken
            case .failure(.noAppWindow):
                loop?.fail(capture?.pointedPID == nil
                    ? "Wield cannot tell which app you pointed at, and it shows the model only that app's windows."
                    : "\(actionAppName) has no window on the screen, and Wield shows the model only the app you pointed at.")
                return
            case .failure(.failed):
                loop?.fail("Wield could not take a screenshot.")
                return
            }
            capture?.context.picture = picture
            loop?.looked()
            loopTurns += 1
            let context = capture?.context
            let turn = beginReply()
            streamTask = Task { await streamReply(turn, context: context, turnNumber: turnNumber) }
        }
    }

    /// Holds the run Esc hotkey while the loop holds Esc, and watches input while the loop
    /// watches it. At the loop end the panel takes the keyboard, and one line per task goes to
    /// the log.
    private func loopChanged(from old: TaskLoop?) {
        if loop?.holdsEsc == true { takeRunEscape() } else { releaseRunEscape() }
        if let loop {
            if loop.watchesInput {
                watcher.start { [weak self] in self?.userInput($0) } onKeysHidden: { [weak self] in self?.keysHiddenChanged($0) }
                // The watcher reports only changes, so a new loop takes the state it already holds.
                keysHiddenChanged(watcher.keysHidden)
            } else {
                watcher.stop()
            }
        } else {
            watcher.stop()
        }
        guard let loop, case let .ended(end) = loop.phase else { return }
        if let old, case .ended = old.phase { return }
        onTakeKeyboard()
        let wasPaused = if let old, case .paused = old.phase { true } else { false }
        let outcome = switch end {
        case .done: "done"
        case .stepLimit: "stepLimit"
        case .stopped: wasPaused ? "paused" : "stopped"
        case .failed: "failed"
        case .cannotLook: "cannotLook"
        }
        Log.app.notice("""
            act-loop turns=\(self.loopTurns, privacy: .public) steps=\(loop.stepsTaken, privacy: .public) \
            outcome=\(outcome, privacy: .public) heldInput=\(self.loopStartedPaused ? "yes" : "no", privacy: .public)
            """)
    }

    func beginInput() {
        if inputMode == .speech { startDictation() }
    }

    func toggleInputMode() {
        inputMode = inputMode.toggled
        if inputMode == .speech { startDictation() } else { endDictation() }
        focusRequests += 1
    }

    func endDictation() {
        listener.stop()
        isListening = false
    }

    private func startDictation() {
        dictationBase = draft
        lastDictated = draft
        isListening = true
        listener.start(
            onText: { [weak self] in self?.heard($0) },
            onEnd: { [weak self] in self?.dictationEnded($0) }
        )
    }

    private func heard(_ text: String) {
        if draft != lastDictated {
            startDictation()
            return
        }
        draft = Dictation.draft(base: dictationBase, heard: text)
        lastDictated = draft
    }

    private func dictationEnded(_ failure: SpeechFailure?) {
        isListening = false
        if let failure {
            errorText = failure.localizedDescription
            inputMode = .typing
        } else if inputMode == .speech {
            startDictation()
        }
    }

    private func loadCapture() async -> PointCapture? {
        if !captureLoaded {
            capture = await captureTask.value
            captureLoaded = true
        }
        return capture
    }

    /// Wield's own reading of the target decides whether the step runs, asks, or is refused.
    private func gate(
        _ messageID: UUID, index: Int, step: ActionStep, target: StepTarget?, point: CGPoint?
    ) -> ElementReader.Gate {
        guard let run = actionRuns[messageID] else { return .halt(.ask(reason: "", target: target)) }
        // Wield never posts input onto its own windows.
        if let point, Self.wieldWindowCovers(point) { return .halt(.pause(.wieldWindow)) }
        let approved = run.approval?.step == index
        if approved, run.approval?.target != target {
            return .fail(
                reason: "What Wield asked about changed while it waited for you, so Wield did not do step \(index + 1).",
                check: "changed-after-approval"
            )
        }
        let verdict = StepRisk.verdict(
            for: step, target: target, ownPID: ProcessInfo.processInfo.processIdentifier,
            markedByModel: run.markedByModel.contains(index),
            formChangedThisTask: loop?.formChangedThisTask ?? false, heldShortcuts: HotKeyCenter.shared.heldChords,
            pointedPID: capture?.pointedPID, approvedWebFields: loop?.approvedWebFields ?? [],
            approvedPages: loop?.approvedPages ?? []
        )
        switch verdict {
        case .run: return .go
        case .ask where approved:
            // The grant comes from the ask the user approved, never from the step having run.
            loop?.approvedAsk(verdict)
            return .go
        case let .ask(reason, _): return .halt(.ask(reason: reason, target: target))
        case let .refuse(reason, check): return .fail(reason: reason, check: check)
        }
    }

    /// True when a visible Wield window that takes mouse events covers the top-left point.
    private static func wieldWindowCovers(_ point: CGPoint) -> Bool {
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSApp.windows.contains { window in
            window.isVisible && !window.ignoresMouseEvents
                && ScreenGeometry.flipped(window.frame, primaryScreenHeight: screenHeight).contains(point)
        }
    }

    private func report(_ messageID: UUID, index: Int, target: StepTarget?, result: StepResult) {
        actionRuns[messageID]?.setTarget(target, at: index)
        actionRuns[messageID]?.record(result)
        // An interrupted step started, so it counts.
        switch result {
        case .done, .interrupted:
            if let step = actionRuns[messageID]?.steps[index] { loop?.stepTaken(step, target: target) }
        case .failed:
            break
        }
    }

    private func runChunkEnded(_ run: ActionRun) {
        if case .stopped = run.phase {
            stopWatch?.stop()
            stopWatch = nil
        }
        stopRunWatchAtSummary(of: run)
    }

    private func stopRunWatchAtSummary(of run: ActionRun) {
        guard run.summary != nil else { return }
        runWatch?.stop()
        runWatch = nil
    }

    private func takeRunEscape() {
        guard runEscToken == nil else { return }
        do {
            runEscToken = try HotKeyCenter.shared.register(.escape) { [weak self] in self?.stop() }
        } catch {
            Log.app.error("\(error.localizedDescription, privacy: .public)")
        }
    }

    private func releaseRunEscape() {
        if let runEscToken { HotKeyCenter.shared.unregister(runEscToken) }
        runEscToken = nil
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].text += piece
    }
}
