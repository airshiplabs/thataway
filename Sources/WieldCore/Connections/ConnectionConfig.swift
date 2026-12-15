import Foundation

public struct ConnectionConfig: Codable, Identifiable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        case api(baseURL: String, model: String, acceptsImages: Bool)
        case command(command: String, format: CommandConnection.OutputFormat)
    }

    public var id: UUID
    public var name: String
    public var kind: Kind

    public init(id: UUID = UUID(), name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    /// True when a request through this connection carries the screenshot: an API connection
    /// whose model accepts images, or a command, which gets it as a file.
    public var sendsPictures: Bool {
        switch kind {
        case let .api(_, _, acceptsImages): acceptsImages
        case .command: true
        }
    }

    public func title(reportedModel: String?) -> String {
        let model: String? = switch kind {
        case let .api(_, model, _): model
        case .command: reportedModel
        }
        guard let model, !model.isEmpty else { return name }
        return "\(name) · \(model)"
    }
}

public struct ConnectionSettings: Codable, Sendable, Equatable {
    public var selectedID: UUID?
    public var connections: [ConnectionConfig]

    public init(selectedID: UUID? = nil, connections: [ConnectionConfig] = []) {
        self.selectedID = selectedID
        self.connections = connections
    }

    public var selected: ConnectionConfig? {
        connections.first { $0.id == selectedID } ?? connections.first
    }
}

public struct ConnectionStore: Sendable {
    public struct UnreadableFile: LocalizedError {
        public let setAsideURL: URL
        public let reason: String

        public var errorDescription: String? {
            "Could not read connections (\(reason)). The file was moved to \(setAsideURL.path)."
        }
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> ConnectionSettings {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ConnectionSettings()
        }
        let data = try Data(contentsOf: fileURL)
        do {
            return try JSONDecoder().decode(ConnectionSettings.self, from: data)
        } catch {
            let setAsideURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent("connections.unreadable-\(UUID().uuidString).json")
            try FileManager.default.moveItem(at: fileURL, to: setAsideURL)
            throw UnreadableFile(setAsideURL: setAsideURL, reason: String(describing: error))
        }
    }

    public func save(_ settings: ConnectionSettings) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: fileURL, options: .atomic)
    }
}

public enum ConnectionPreset: String, CaseIterable, Identifiable, Sendable {
    case claudeCode
    case codex
    case goose
    case ollama
    case openAICompatible
    case customCommand

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .goose: "Goose"
        case .ollama: "Ollama"
        case .openAICompatible: "OpenAI-compatible API"
        case .customCommand: "Custom command"
        }
    }

    public func makeConfig() -> ConnectionConfig {
        switch self {
        case .claudeCode:
            ConnectionConfig(name: title, kind: .command(
                command: "claude -p --output-format stream-json --verbose --include-partial-messages",
                format: .claudeStreamJSON
            ))
        case .codex:
            ConnectionConfig(name: title, kind: .command(
                command: "codex exec --skip-git-repo-check",
                format: .text
            ))
        case .goose:
            ConnectionConfig(name: title, kind: .command(
                command: "goose run --no-session -q --output-format stream-json -i -",
                format: .gooseStreamJSON
            ))
        case .ollama:
            ConnectionConfig(name: title, kind: .api(
                baseURL: "http://localhost:11434/v1",
                model: "llama3.2",
                acceptsImages: false
            ))
        case .openAICompatible:
            ConnectionConfig(name: "API", kind: .api(
                baseURL: "https://api.openai.com/v1",
                model: "",
                acceptsImages: true
            ))
        case .customCommand:
            ConnectionConfig(name: "Command", kind: .command(command: "", format: .text))
        }
    }
}
