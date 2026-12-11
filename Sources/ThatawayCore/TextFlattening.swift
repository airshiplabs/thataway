import Foundation

public enum TextFlattening {
    public static func flatten(_ fragments: [String], limit: Int) -> String? {
        var kept: [String] = []
        for fragment in fragments {
            let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == kept.last { continue }
            kept.append(trimmed)
        }
        guard !kept.isEmpty else { return nil }
        return truncate(kept.joined(separator: "\n"), limit: limit)
    }

    public static func snippet(_ text: String, limit: Int) -> String {
        let singleLine = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return truncate(singleLine, limit: limit)
    }

    static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(max(limit - 1, 0))) + "…"
    }
}
