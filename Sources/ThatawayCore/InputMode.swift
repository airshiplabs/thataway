import Foundation

public enum InputMode: String, Codable, CaseIterable, Sendable {
    case typing
    case speech

    public var toggled: InputMode {
        self == .typing ? .speech : .typing
    }

    public var title: String {
        switch self {
        case .typing: "Typing"
        case .speech: "Speech"
        }
    }
}

public enum Dictation {
    public static func draft(base: String, heard: String) -> String {
        guard !heard.isEmpty else { return base }
        guard let last = base.last else { return heard }
        return base + (last.isWhitespace ? "" : " ") + heard
    }
}
