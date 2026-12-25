import Foundation

/// A name or term the user wants spelled one way, with the ways speech
/// recognition tends to get it wrong.
public struct VocabularyEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var term: String
    public var soundsLike: [String]

    public init(id: UUID = UUID(), term: String, soundsLike: [String] = []) {
        self.id = id
        self.term = term
        self.soundsLike = soundsLike
    }
}

/// A spoken trigger that expands into saved text.
public struct Snippet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var trigger: String
    public var expansion: String

    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

/// Case-insensitive, whole-word replacement of many phrases in one pass, so
/// one replacement can never feed another.
public enum PhraseReplacer {
    public static func replace(_ text: String, using pairs: [(from: String, to: String)]) -> String {
        var table: [String: String] = [:]
        for pair in pairs {
            let key = fold(pair.from)
            if !key.isEmpty, table[key] == nil { table[key] = pair.to }
        }
        guard !table.isEmpty else { return text }
        let alternation = table.keys
            .sorted { $0.count > $1.count }
            .map { key in
                key.split(separator: " ")
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }
                    .joined(separator: "[\\s-]+")
            }
            .joined(separator: "|")
        // Word boundaries that also work for terms ending in symbols, like "C++".
        let pattern = "(?<![\\p{L}\\p{N}_])(?:\(alternation))(?![\\p{L}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let source = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let found = source.substring(with: match.range)
            result += table[fold(found)] ?? found
            cursor = match.range.location + match.range.length
        }
        result += source.substring(from: cursor)
        return result
    }

    private static func fold(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-")))
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Fixes the spelling of dictionary terms: each "sounds like" form, and the
    /// term itself in any casing, becomes the term.
    public static func applyVocabulary(_ text: String, _ entries: [VocabularyEntry]) -> String {
        var pairs: [(String, String)] = []
        for entry in entries {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            pairs.append((term, term))
            for alias in entry.soundsLike { pairs.append((alias, term)) }
        }
        return replace(text, using: pairs)
    }

    /// The expansion when the whole utterance is a snippet trigger.
    public static func wholeSnippet(_ text: String, _ snippets: [Snippet]) -> String? {
        func normal(_ value: String) -> String {
            fold(value.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)))
        }
        let spoken = normal(text)
        guard !spoken.isEmpty else { return nil }
        return snippets.first { normal($0.trigger) == spoken }?.expansion
    }

    /// Expands multi-word triggers found inside a longer sentence. One-word
    /// triggers only expand when said alone, so ordinary prose stays intact.
    public static func applyInlineSnippets(_ text: String, _ snippets: [Snippet]) -> String {
        let pairs = snippets
            .filter { $0.trigger.split(whereSeparator: \.isWhitespace).count >= 2 }
            .map { ($0.trigger, $0.expansion) }
        return replace(text, using: pairs)
    }
}
