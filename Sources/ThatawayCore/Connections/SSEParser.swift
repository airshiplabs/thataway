import Foundation

public enum SSEEvent: Equatable, Sendable {
    case delta(String)
    case done
}

public enum SSEParser {
    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
        }
        struct APIError: Decodable {
            let message: String?
        }
        let choices: [Choice]?
        let error: APIError?
    }

    public static func event(fromLine line: String) throws -> SSEEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: Data(payload.utf8)) else {
            return nil
        }
        if let error = chunk.error {
            throw ConnectionError.api(message: error.message ?? "The API returned an error")
        }
        guard let content = chunk.choices?.first?.delta?.content, !content.isEmpty else {
            return nil
        }
        return .delta(content)
    }
}
