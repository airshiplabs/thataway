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

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.messages) { message in
                    MessageBubble(message: message, isWaiting: model.isStreaming && message.text.isEmpty)
                    if let run = model.actionRuns[message.id] {
                        ActionCard(
                            run: run,
                            appName: model.actionAppName,
                            controls: model.actionControls,
                            draftIsEmpty: model.draft.allSatisfy(\.isWhitespace),
                            onRun: { model.runActions(for: message.id) },
                            onCancel: { model.dismissActions(for: message.id) },
                            onStop: { model.stop() }
                        )
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptHeight = $0 }
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: min(max(transcriptHeight, 24), Self.tallestTranscript))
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

private struct ActionCard: View {
    let run: ActionRun
    let appName: String
    let controls: [PointControl]
    let draftIsEmpty: Bool
    let onRun: () -> Void
    let onCancel: () -> Void
    let onStop: () -> Void

    private var runShortcut: KeyboardShortcut? {
        draftIsEmpty ? KeyboardShortcut(.return, modifiers: .command) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if run.phase != .dismissed {
                ForEach(Array(run.steps.enumerated()), id: \.offset) { index, step in
                    stepRow(number: index + 1, step: step, state: run.states[index])
                }
            }
            if let summary = run.summary {
                Text(summary)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if run.phase == .proposed {
                HStack {
                    Spacer()
                    Button("Cancel", action: onCancel)
                    Button("Run", action: onRun)
                        .keyboardShortcut(runShortcut)
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
            if run.phase == .waiting, let next = run.states.firstIndex(of: .pending) {
                Text("Look at \(appName). Continue to step \(next + 1): \(line(for: run.steps[next]))?")
                HStack {
                    Spacer()
                    Button("Stop", action: onStop)
                    Button("Continue", action: onRun)
                        .keyboardShortcut(runShortcut)
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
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

    private func stepRow(number: Int, step: ActionStep, state: ActionRun.StepState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            stateMark(state, isNext: isNext(number))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(number). \(line(for: step))")
                if let newText = newText(of: step) {
                    Text(verbatim: newText)
                        .textSelection(.enabled)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                if state == .pending, run.summary != nil, run.phase != .stopping {
                    Text("Not run").foregroundStyle(.secondary)
                }
            }
        }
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
        }
    }

    private func isNext(_ number: Int) -> Bool {
        run.phase == .running && run.states.firstIndex(of: .pending) == number - 1
    }

    private func line(for step: ActionStep) -> String {
        step.wording(controls: controls, appName: appName, replacing: run.replacing)
    }

    private func newText(of step: ActionStep) -> String? {
        switch step {
        case let .replace(text): text.isEmpty ? nil : text
        case let .type(text, _): text
        case .press: nil
        }
    }
}
