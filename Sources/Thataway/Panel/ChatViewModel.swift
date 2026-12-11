import AppKit
import Observation
import ThatawayCore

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
    let chip: ChatChip?
    let appState: AppState

    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onOpenSettings: () -> Void = {}
    @ObservationIgnored private let contextTask: Task<PointContext?, Never>
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    init(chip: ChatChip?, appState: AppState, contextTask: Task<PointContext?, Never>) {
        self.chip = chip
        self.appState = appState
        self.contextTask = contextTask
    }

    var canSend: Bool {
        !isStreaming && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        messages.append(ChatMessage(role: .user, text: draft.trimmingCharacters(in: .whitespacesAndNewlines)))
        draft = ""
        let history = messages
        let reply = ChatMessage(role: .assistant, text: "")
        messages.append(reply)
        isStreaming = true

        streamTask = Task {
            let watch = Stopwatch("send-to-first-token")
            var sawFirstToken = false
            do {
                let request = ChatRequest(context: await contextTask.value, messages: history)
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
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
            messages.removeAll { $0.id == reply.id && $0.text.isEmpty }
            isStreaming = false
        }
    }

    func stop() {
        streamTask?.cancel()
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].text += piece
    }
}
