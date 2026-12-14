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

    public static func snippet(joining fragments: [String], limit: Int) -> String? {
        let present = fragments.filter { !$0.allSatisfy(\.isWhitespace) }
        let fromFirstWords = Array(present.drop { !hasWords($0) })
        let kept = fromFirstWords.isEmpty ? present : fromFirstWords
        guard !kept.isEmpty else { return nil }
        var joined = ""
        for fragment in kept {
            let startsWord = fragment.first.map { $0.isLetter || $0.isNumber } ?? false
            let needsSpace = startsWord && !(joined.last?.isWhitespace ?? true)
            joined += (needsSpace ? " " : "") + fragment
        }
        return snippet(joined, limit: limit)
    }

    public static func hasWords(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// Trims whitespace and newlines from both ends of `text`, which starts at UTF-16 offset
    /// `location`, and returns the kept text with its own start.
    public static func trimmedRange(_ text: String, location: Int) -> (location: Int, text: String) {
        let units = text as NSString
        let kept = CharacterSet.whitespacesAndNewlines.inverted
        let first = units.rangeOfCharacter(from: kept)
        guard first.location != NSNotFound else { return (location, "") }
        let last = units.rangeOfCharacter(from: kept, options: .backwards)
        let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        return (location + first.location, units.substring(with: range))
    }

    static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(max(limit - 1, 0))) + "…"
    }
}
