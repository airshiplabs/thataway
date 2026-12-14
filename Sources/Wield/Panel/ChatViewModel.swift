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
        actionRuns.values.contains { [.running, .stopping, .waiting].contains($0.phase) }
    }

    var canStopRun: Bool {
        actionRuns.values.contains { $0.phase == .running || $0.phase == .waiting }
    }

    var actionAppName: String {
        capture?.context.appName ?? chip?.title ?? "the app"
    }

    var actionControls: [PointControl] {
        guard case let .element(_, controls, _) = capture?.context.actions else { return [] }
        return controls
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
        dismissProposals()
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
                if !Task.isCancelled { proposeActions(in: reply.id, scope: context?.actions, replacing: context?.text) }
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
        for (id, run) in actionRuns where run.phase == .running || run.phase == .waiting {
            stopWatch = stopWatch ?? Stopwatch("action-stop")
            actionRuns[id]?.stop()
            if let stopped = actionRuns[id], stopped.phase == .stopped { runChunkEnded(stopped) }
        }
    }

    /// Run on a proposal, and Continue on a run that waits for a second approval.
    func runActions(for messageID: UUID) {
        guard
            var run = actionRuns[messageID], run.phase == .proposed || run.phase == .waiting,
            let targets = capture?.targets
        else { return }
        runWatch = runWatch ?? Stopwatch("action-run")
        guard Permissions.accessibilityGranted else {
            run.block(reason: Permissions.accessibilityNeededToAct)
            actionRuns[messageID] = run
            stopRunWatchAtSummary(of: run)
            return
        }
        run.approve()
        actionRuns[messageID] = run
        do {
            runEscToken = try HotKeyCenter.shared.register(.escape) { [weak self] in self?.stop() }
        } catch {
            Log.app.error("\(error.localizedDescription, privacy: .public)")
        }
        let appName = actionAppName
        let chunk = Self.nextChunk(of: run)
        runTask = Task {
            let updated = await reader.run(chunk, on: targets, appName: appName) { result in
                self.actionRuns[messageID]?.record(result)
            }
            // No await between these calls: a Continue or a new run must find the new targets
            // and a free Esc once chunkEnded ends the acting phase.
            capture?.targets = updated
            if let original = updated.edit?.original { capture?.context.text = original }
            releaseRunEscape()
            actionRuns[messageID]?.chunkEnded()
            if let ended = actionRuns[messageID] { runChunkEnded(ended) }
        }
    }

    func dismissActions(for messageID: UUID) {
        actionRuns[messageID]?.dismiss()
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

    private func proposeActions(in messageID: UUID, scope: ActionScope?, replacing: String?) {
        guard let reply = messages.last(where: { $0.id == messageID }) else { return }
        do {
            let steps = try ActionReply.steps(in: reply.text, scope: scope)
            if !steps.isEmpty { actionRuns[messageID] = ActionRun(steps: steps, replacing: replacing) }
        } catch {
            errorText = error.localizedDescription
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

    private func dismissProposals() {
        for (id, run) in actionRuns where run.phase == .proposed {
            actionRuns[id]?.dismiss()
        }
    }

    /// The steps from the first pending one up to the next one that needs a second approval.
    /// A wait always comes before a press, so a press and the type after it share one call.
    private static func nextChunk(of run: ActionRun) -> [ActionStep] {
        guard let start = run.states.firstIndex(of: .pending) else { return [] }
        let end = run.steps.indices.dropFirst(start + 1)
            .first { ActionRun.needsSecondApproval(before: $0, in: run.steps) }
            ?? run.steps.endIndex
        return Array(run.steps[start..<end])
    }

    private func runChunkEnded(_ run: ActionRun) {
        if run.phase == .stopped {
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
