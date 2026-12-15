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
    /// Top-left screen frames of the visible ask-row and input-bar buttons, by title.
    var buttonFrames: [String: CGRect] = [:]
    #endif
    let chip: ChatChip?
    let appState: AppState

    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onOpenSettings: () -> Void = {}
    @ObservationIgnored private let captureTask: Task<PointCapture?, Never>
    @ObservationIgnored private let reader: ElementReader
    @ObservationIgnored private var capture: PointCapture?
    @ObservationIgnored private var captureLoaded = false
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var runWatch: Stopwatch?
    @ObservationIgnored private var stopWatch: Stopwatch?
    @ObservationIgnored private var runEscToken: HotKeyCenter.Token?
    @ObservationIgnored private var loop: TaskLoop?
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

    var isActing: Bool {
        actionRuns.values.contains {
            switch $0.phase {
            case .running, .stopping, .waiting: true
            case .finished, .stopped, .blocked: false
            }
        }
    }

    var canStopRun: Bool {
        actionRuns.values.contains { Self.canStop($0) }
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
        let connectionID = appState.settings.selected?.id
        let connection: any Connection
        do {
            connection = try appState.makeSelectedConnection()
        } catch {
            errorText = error.localizedDescription
            return
        }
        errorText = nil
        let sendsPictures = appState.settings.selected?.sendsPictures ?? false
        messages.append(ChatMessage(role: .user, text: draft.trimmingCharacters(in: .whitespacesAndNewlines)))
        draft = ""
        if inputMode == .speech { startDictation() }
        let history = messages.map(withHistoryNote)
        let reply = ChatMessage(role: .assistant, text: "")
        messages.append(reply)
        isStreaming = true

        streamTask = Task {
            let watch = Stopwatch("send-to-first-token")
            var sawFirstToken = false
            do {
                let context = await loadCapture()?.context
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
                if !Task.isCancelled {
                    startActions(in: reply.id, context: context, picture: sendsPictures ? context?.picture : nil)
                }
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
            messages.removeAll { $0.id == reply.id && $0.text.isEmpty }
            isStreaming = false
        }
    }

    func stop() {
        streamTask?.cancel()
        runTask?.cancel()
        releaseRunEscape()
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

    /// Parses the reply's steps and runs them at once. `picture` is the screenshot the request
    /// carried, which a click's pixels refer to.
    private func startActions(in messageID: UUID, context: PointContext?, picture: ScreenPicture?) {
        guard let reply = messages.last(where: { $0.id == messageID }) else { return }
        let plan: ActionPlan
        do {
            plan = try ActionReply.plan(in: reply.text, scope: context?.actions, picture: picture)
        } catch {
            errorText = error.localizedDescription
            return
        }
        guard !plan.steps.isEmpty else { return }
        var run = ActionRun(plan: plan, replacing: context?.text)
        loop = TaskLoop()
        runWatch = runWatch ?? Stopwatch("action-run")
        let postsInput = plan.steps.contains { if case .click = $0 { true } else { false } }
        guard
            Permissions.accessibilityGranted, !postsInput || Permissions.inputPostingGranted,
            let targets = capture?.targets
        else {
            run.block(reason: Permissions.accessibilityNeededToAct)
            actionRuns[messageID] = run
            stopRunWatchAtSummary(of: run)
            return
        }
        actionRuns[messageID] = run
        do {
            runEscToken = try HotKeyCenter.shared.register(.escape) { [weak self] in self?.stop() }
        } catch {
            Log.app.error("\(error.localizedDescription, privacy: .public)")
        }
        let appName = actionAppName
        runTask = Task {
            let end = await reader.run(
                plan.steps, from: 0, on: targets, appName: appName,
                gate: { [weak self] index, step, target, _ in
                    self?.gate(messageID, index: index, step: step, target: target) ?? .halt(.ask(reason: "", target: nil))
                },
                report: { [weak self] index, target, result in
                    self?.report(messageID, index: index, target: target, result: result)
                }
            )
            // No await between these calls: a new run must find the new targets and a free Esc
            // once chunkEnded ends the acting phase.
            capture?.targets = end.targets
            if let original = end.targets.edit?.original { capture?.context.text = original }
            releaseRunEscape()
            actionRuns[messageID]?.chunkEnded(halt: end.halt)
            if let ended = actionRuns[messageID] { runChunkEnded(ended) }
        }
    }

    /// Wield's own reading of the target decides whether the step runs, asks, or is refused.
    private func gate(_ messageID: UUID, index: Int, step: ActionStep, target: StepTarget?) -> ElementReader.Gate {
        guard let run = actionRuns[messageID] else { return .halt(.ask(reason: "", target: target)) }
        let verdict = StepRisk.verdict(
            for: step, target: target, markedByModel: run.markedByModel.contains(index),
            typedSinceButton: loop?.typedSinceButton ?? false, heldShortcuts: []
        )
        switch verdict {
        case .run: return .go
        case let .ask(reason): return .halt(.ask(reason: reason, target: target))
        case let .refuse(reason, check): return .fail(reason: reason, check: check)
        }
    }

    private func report(_ messageID: UUID, index: Int, target: StepTarget?, result: StepResult) {
        actionRuns[messageID]?.setTarget(target, at: index)
        actionRuns[messageID]?.record(result)
        if case .done = result, let step = actionRuns[messageID]?.steps[index] {
            loop?.stepTaken(step, target: target)
        }
    }

    /// A copy of the message for the request only. The model reads how many proposed steps
    /// ran, and the transcript on screen keeps the reply as it streamed.
    private func withHistoryNote(_ message: ChatMessage) -> ChatMessage {
        guard message.role == .assistant, let run = actionRuns[message.id] else { return message }
        var noted = message
        noted.text += "\n" + run.historyNote
        return noted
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

    private func releaseRunEscape() {
        if let runEscToken { HotKeyCenter.shared.unregister(runEscToken) }
        runEscToken = nil
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].text += piece
    }
}
