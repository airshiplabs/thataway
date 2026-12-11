import Foundation

struct UTF8StreamDecoder {
    private var pending = Data()

    mutating func decode(_ data: Data) -> String {
        pending.append(data)
        for trailing in 0...min(3, pending.count) {
            let prefix = pending.dropLast(trailing)
            if let text = String(data: prefix, encoding: .utf8) {
                pending = Data(pending.suffix(trailing))
                return text
            }
        }
        defer { pending = Data() }
        return String(decoding: pending, as: UTF8.self)
    }

    mutating func flush() -> String {
        defer { pending = Data() }
        return String(decoding: pending, as: UTF8.self)
    }
}

struct LineBuffer {
    private var partial = ""

    mutating func append(_ text: String) -> [String] {
        partial += text
        var lines = partial.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        partial = lines.removeLast()
        return lines
    }

    mutating func flush() -> String? {
        defer { partial = "" }
        return partial.isEmpty ? nil : partial
    }
}

struct ClaudeStreamJSON {
    private var sawPartialText = false
    private var emittedText = false

    mutating func text(fromLine line: String) throws -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let type = object["type"] as? String
        else {
            return line.isEmpty ? nil : line + "\n"
        }
        switch type {
        case "stream_event":
            return partialText(from: object["event"] as? [String: Any])
        case "assistant":
            guard !sawPartialText else { return nil }
            return separated(wholeMessageText(from: object["message"] as? [String: Any]))
        case "result":
            if object["is_error"] as? Bool == true {
                throw ConnectionError.api(message: object["result"] as? String ?? "The harness reported an error")
            }
            return nil
        default:
            return nil
        }
    }

    private mutating func partialText(from event: [String: Any]?) -> String? {
        guard let event, let eventType = event["type"] as? String else { return nil }
        if eventType == "message_start" {
            sawPartialText = true
            return emittedText ? "\n\n" : nil
        }
        guard
            eventType == "content_block_delta",
            let delta = event["delta"] as? [String: Any],
            delta["type"] as? String == "text_delta",
            let text = delta["text"] as? String,
            !text.isEmpty
        else { return nil }
        sawPartialText = true
        emittedText = true
        return text
    }

    private func wholeMessageText(from message: [String: Any]?) -> String? {
        guard let blocks = message?["content"] as? [[String: Any]] else { return nil }
        let text = blocks
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        return text.isEmpty ? nil : text
    }

    private mutating func separated(_ text: String?) -> String? {
        guard let text else { return nil }
        defer { emittedText = true }
        return emittedText ? "\n\n" + text : text
    }
}

struct OutputDecoder {
    private let format: CommandConnection.OutputFormat
    private var utf8 = UTF8StreamDecoder()
    private var lines = LineBuffer()
    private var claude = ClaudeStreamJSON()

    init(format: CommandConnection.OutputFormat) {
        self.format = format
    }

    mutating func consume(_ data: Data) throws -> [String] {
        try pieces(from: utf8.decode(data))
    }

    mutating func finish() throws -> [String] {
        var result = try pieces(from: utf8.flush())
        if format == .claudeStreamJSON, let last = lines.flush(), let text = try claude.text(fromLine: last) {
            result.append(text)
        }
        return result
    }

    private mutating func pieces(from text: String) throws -> [String] {
        guard !text.isEmpty else { return [] }
        switch format {
        case .text:
            return [text]
        case .claudeStreamJSON:
            return try lines.append(text).compactMap { try claude.text(fromLine: $0) }
        }
    }
}
