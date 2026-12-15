import SwiftUI
import WieldCore

struct ChatView: View {
    static let width: CGFloat = 400
    static let tallestTranscript: CGFloat = 320

    @Bindable var model: ChatViewModel
    let onHeightChange: (CGFloat) -> Void

    @FocusState private var inputFocused: Bool
    @State private var transcriptHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            if !model.messages.isEmpty { transcript }
            if let loop = model.loop { statusRow(loop) }
            if let errorText = model.errorText { errorRow(errorText) }
            inputBar
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { inputFocused = true }
        .onChange(of: model.focusRequests) { inputFocused = true }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if let chip = model.chip {
                if let icon = chip.icon {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                }
                Text(chip.title).fontWeight(.semibold)
                if let snippet = chip.snippet {
                    Text(snippet).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            } else {
                Text("Wield").fontWeight(.semibold)
            }
            Spacer(minLength: 8)
            connectionMenu
            Button(action: model.onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var connectionMenu: some View {
        Menu {
            ForEach(model.appState.settings.connections) { connection in
                Button {
                    model.appState.settings.selectedID = connection.id
                } label: {
                    if connection.id == model.appState.settings.selected?.id {
                        Label(connection.name, systemImage: "checkmark")
                    } else {
                        Text(connection.name)
                    }
                }
            }
            Divider()
            Button("Settings…", action: model.onOpenSettings)
        } label: {
            Text(connectionTitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var connectionTitle: String {
        guard let selected = model.appState.settings.selected else { return "No connection" }
        return selected.title(reportedModel: model.appState.reportedModels[selected.id])
    }

    /// The default anchor only places the transcript when it first shows. Later cards can grow
    /// it past `tallestTranscript`, so an ask scrolls its row, Approve and Stop included, into
    /// view itself, and again when the transcript's height changes while it asks.
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.messages) { message in
                        let isWaiting = model.isStreaming && message.text.isEmpty
                        // A reply of steps alone shows its card and no empty bubble.
                        if isWaiting || message.role == .user || ActionReply.hasVisibleText(message.text) {
                            MessageBubble(message: message, isWaiting: isWaiting)
                        }
                        if let run = model.actionRuns[message.id] {
                            ActionCard(
                                run: run,
                                model: model,
                                askRowID: AskRowID(message: message.id),
                                onApprove: { model.approve(message.id) },
                                onStop: { model.stop() }
                            )
                            #if WIELD_TEST_HOOKS
                            .environment(\.buttonFrameRecorder, ButtonFrameRecorder(model: model))
                            #endif
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptHeight = $0 }
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: min(max(transcriptHeight, 24), Self.tallestTranscript))
            .onChange(of: askingMessage) { showAskRow(with: proxy) }
            .onChange(of: transcriptHeight) { showAskRow(with: proxy) }
            #if WIELD_TEST_HOOKS
            .recordsFrame(as: "transcript", in: ButtonFrameRecorder(model: model))
            #endif
        }
    }

    /// The message whose card shows an ask row, if any.
    private var askingMessage: UUID? {
        model.messages.last { message in model.actionRuns[message.id].map { model.askText(of: $0) != nil } ?? false }?.id
    }

    private func showAskRow(with proxy: ScrollViewProxy) {
        guard let askingMessage else { return }
        proxy.scrollTo(AskRowID(message: askingMessage), anchor: .bottom)
    }

    /// The task's status, with Stop and Continue while it is paused.
    private func statusRow(_ loop: TaskLoop) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(loop.status)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if case .paused = loop.phase {
                Button("Stop", action: model.stop)
                #if WIELD_TEST_HOOKS
                    .recordsFrame(as: "status.Stop", in: ButtonFrameRecorder(model: model))
                #endif
                Button("Continue", action: model.continueRun)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canContinue)
                #if WIELD_TEST_HOOKS
                    .recordsFrame(as: "status.Continue", enabled: model.canContinue, in: ButtonFrameRecorder(model: model))
                #endif
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    private func errorRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.red)
            .textSelection(.enabled)
            .lineLimit(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
    }

    private var showsStop: Bool { model.isStreaming || model.isActing }

    private var canStop: Bool { model.isStreaming || model.canStopRun }

    private var sendButtonFill: Color {
        canStop || (!showsStop && model.canSend) ? Color.accentColor : Color.primary.opacity(0.18)
    }

    private var placeholder: String {
        model.inputMode == .speech && model.isListening ? "Listening…" : "Ask, or say what to do…"
    }

    private var inputModeToggle: some View {
        Button(action: model.toggleInputMode) {
            Image(systemName: model.inputMode == .speech ? "mic.fill" : "keyboard")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(model.inputMode == .speech ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .help("\(model.inputMode.title) mode. Switch to \(model.inputMode.toggled.title.lowercased()) (⇧⌘D)")
        .accessibilityLabel("Input mode")
        .accessibilityValue(model.inputMode.title)
        .accessibilityHint("Switches to \(model.inputMode.toggled.title.lowercased())")
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...5)
                .focused($inputFocused)
                .onSubmit { model.send() }
                .padding(.vertical, 3)
            inputModeToggle
            Button {
                if canStop { model.stop() } else { model.send() }
            } label: {
                Image(systemName: showsStop ? "stop.fill" : "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(sendButtonFill))
            }
            .buttonStyle(.plain)
            .disabled(showsStop ? !canStop : !model.canSend)
            #if WIELD_TEST_HOOKS
            .recordsFrame(as: showsStop ? "input.Stop" : "input.Send", in: ButtonFrameRecorder(model: model))
            #endif
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Color.primary.opacity(0.06))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .padding(.top, 4)
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    let isWaiting: Bool

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 48) }
            content
                .font(.system(size: 13))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if message.role == .assistant { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder private var content: some View {
        if isWaiting {
            ProgressView().controlSize(.small)
        } else {
            Text(rendered)
                .textSelection(.enabled)
                .foregroundStyle(message.role == .user ? Color.white : Color.primary)
        }
    }

    private var background: Color {
        message.role == .user ? Color.accentColor : Color.primary.opacity(0.07)
    }

    private var rendered: AttributedString {
        let text = message.role == .assistant ? ActionReply.visibleText(message.text) : message.text
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: text, options: options))
            ?? AttributedString(text)
    }
}

/// The scroll target of a card's ask row.
private struct AskRowID: Hashable {
    let message: UUID
}

private struct ActionCard: View {
    let run: ActionRun
    let model: ChatViewModel
    let askRowID: AskRowID
    let onApprove: () -> Void
    let onStop: () -> Void
    #if WIELD_TEST_HOOKS
    @Environment(\.buttonFrameRecorder) private var recorder
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(run.steps.enumerated()), id: \.offset) { index, step in
                stepRow(index: index, step: step, state: run.states[index])
            }
            if let summary = run.summary {
                Text(summary)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let ask = model.askText(of: run) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ask).textSelection(.enabled)
                    HStack {
                        Spacer()
                        Button("Stop", action: onStop)
                        #if WIELD_TEST_HOOKS
                            .recordsFrame(as: "ask.Stop", in: recorder)
                        #endif
                        // No keyboard shortcut: a key press from the user must never approve a step.
                        Button("Approve", action: onApprove)
                            .buttonStyle(.borderedProminent)
                        #if WIELD_TEST_HOOKS
                            .recordsFrame(as: "ask.Approve", in: recorder)
                        #endif
                    }
                    .controlSize(.small)
                }
                .id(askRowID)
                #if WIELD_TEST_HOOKS
                .recordsFrame(as: "ask.row", in: recorder)
                #endif
            }
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12))
        }
    }

    private func stepRow(index: Int, step: ActionStep, state: ActionRun.StepState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            stateMark(state, isNext: isNext(index))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(index + 1). \(model.cardLine(of: run, step: index, target: run.targets[index]))")
                if let newText = newText(of: step) {
                    Text(verbatim: newText)
                        .textSelection(.enabled)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                if let result = Self.resultLine(state) {
                    Text(result).foregroundStyle(.secondary)
                }
                if state == .pending, run.summary != nil, !isStopping {
                    Text("Not run").foregroundStyle(.secondary)
                }
            }
        }
    }

    static func resultLine(_ state: ActionRun.StepState) -> String? {
        switch state {
        case let .done(via): via.resultLine
        case let .interrupted(typed, total): "Stopped after typing \(typed) of \(total) characters."
        case .pending, .failed, .skipped: nil
        }
    }

    private var isStopping: Bool {
        if case .stopping = run.phase { true } else { false }
    }

    @ViewBuilder private func stateMark(_ state: ActionRun.StepState, isNext: Bool) -> some View {
        switch state {
        case .pending where isNext:
            ProgressView().controlSize(.mini)
        case .pending:
            Image(systemName: "circle").foregroundStyle(.secondary)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .skipped:
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .interrupted:
            Image(systemName: "pause.circle").foregroundStyle(.orange)
        }
    }

    private func isNext(_ index: Int) -> Bool {
        guard case .running = run.phase else { return false }
        return run.states.firstIndex(of: .pending) == index
    }

    private func newText(of step: ActionStep) -> String? {
        switch step {
        case let .replace(text): text.isEmpty ? nil : text
        case let .type(text, _), let .typeAt(text, _): text
        case .press, .click, .look: nil
        case .key, .scroll: nil
        }
    }
}

#if WIELD_TEST_HOOKS
/// A button as the panel last drew it: where, and whether it took clicks.
struct DrawnButton: Equatable, Sendable {
    let frame: CGRect
    let enabled: Bool
}

/// Records a button's frame in the view model, so a check can click it where it shows.
@MainActor
struct ButtonFrameRecorder {
    weak var model: ChatViewModel?

    func record(_ title: String, _ drawn: DrawnButton?) {
        model?.buttonFrames[title] = drawn
    }
}

private struct ButtonFrameRecorderKey: EnvironmentKey {
    static let defaultValue: ButtonFrameRecorder? = nil
}

extension EnvironmentValues {
    var buttonFrameRecorder: ButtonFrameRecorder? {
        get { self[ButtonFrameRecorderKey.self] }
        set { self[ButtonFrameRecorderKey.self] = newValue }
    }
}

extension View {
    /// The frame is in the panel content's top-left space; the probe adds the panel's origin.
    /// `enabled` is recorded with the frame of the same layout, so a check that waits for the
    /// button drawn enabled also gets where it was drawn then. The model can change a render
    /// before the panel draws the change, and the row can move when it does.
    func recordsFrame(as title: String, enabled: Bool = true, in recorder: ButtonFrameRecorder?) -> some View {
        onGeometryChange(for: DrawnButton.self) { DrawnButton(frame: $0.frame(in: .global), enabled: enabled) } action: {
            recorder?.record(title, $0)
        }
        .onDisappear { recorder?.record(title, nil) }
    }
}
#endif
