import Foundation

public struct PointContext: Sendable, Equatable {
    public var appName: String
    public var windowTitle: String?
    public var documentURL: String?
    public var role: String?
    public var text: String?
    public var picture: ScreenPicture?
    /// The pointed element or dragged area, in global top-left points. A look never changes it.
    public var pointedArea: CGRect?
    public var actions: ActionScope

    public init(
        appName: String,
        windowTitle: String? = nil,
        documentURL: String? = nil,
        role: String? = nil,
        text: String? = nil,
        picture: ScreenPicture? = nil,
        pointedArea: CGRect? = nil,
        actions: ActionScope = .nothingToActOn
    ) {
        self.appName = appName
        self.windowTitle = windowTitle
        self.documentURL = documentURL
        self.role = role
        self.text = text
        self.picture = picture
        self.pointedArea = pointedArea
        self.actions = actions
    }
}

/// Why Wield ran none of a reply's steps.
public enum StepsNotRun: Sendable, Equatable {
    /// A pause, a Stop, Esc, or a connection error ended the stream before the reply ended.
    case cutShort
    /// Wield could not read the reply's block. `reason` is the error the panel showed.
    case unreadable(reason: String)
}

public struct ChatMessage: Sendable, Equatable, Identifiable {
    public enum Role: String, Sendable {
        case user
        case assistant
    }

    public let id: UUID
    public var role: Role
    public var text: String
    /// Why Wield ran none of this reply's steps, for a reply that got no run.
    public var notRun: StepsNotRun?

    public init(id: UUID = UUID(), role: Role, text: String) {
        self.id = id
        self.role = role
        self.text = text
    }
}

public struct ChatRequest: Sendable, Equatable {
    public var context: PointContext?
    public var messages: [ChatMessage]

    public init(context: PointContext?, messages: [ChatMessage]) {
        self.context = context
        self.messages = messages
    }
}

public enum ReplyEvent: Sendable, Equatable {
    case text(String)
    case model(String)
}

public protocol Connection: Sendable {
    func reply(to request: ChatRequest) -> AsyncThrowingStream<ReplyEvent, Error>
}

public enum ConnectionError: LocalizedError, Equatable {
    case http(status: Int, body: String)
    case api(message: String)
    case commandFailed(status: Int32, stderr: String)
    case commandNotStarted(reason: String)
    case invalidBaseURL(String)

    public var errorDescription: String? {
        switch self {
        case let .http(status, body):
            body.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(body)"
        case let .api(message):
            message
        case let .commandFailed(status, stderr):
            stderr.isEmpty
                ? "Command exited with status \(status)"
                : "Command exited with status \(status): \(stderr)"
        case let .commandNotStarted(reason):
            "Command could not start: \(reason)"
        case let .invalidBaseURL(value):
            "\"\(value)\" is not a valid base URL"
        }
    }
}
