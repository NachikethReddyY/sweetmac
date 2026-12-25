import Foundation

/// Deterministic tidying that needs no model.
public enum TextRules {
    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are literals in this file; a bad one is a programming error.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func replace(_ text: String, _ pattern: String, with template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex(pattern).stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// Removes hesitation sounds and doubled small words.
    public static func removeFillers(_ text: String) -> String {
        let sound = "(?:um+|uh+|uhm+|erm+|hmm+)"
        // "and, uh, bring": both commas belong to the hesitation after these words.
        var result = replace(text, "\\b(and|but|or|so|that|the|to|should|is),[ \\t]+\(sound),(?=[ \\t])", with: "$1")
        result = replace(result, "(?<![\\p{L}\\p{N}'-])\(sound)(?![\\p{L}\\p{N}'-])[,.…]?", with: "")
        // Only words that are never doubled on purpose ("had had" and "that that" are).
        result = replace(result, "\\b(the|a|an|and|to|of|we|my)(?:[ \\t]+\\1\\b)+", with: "$1")
        return tidy(result, capitalize: result != text)
    }

    /// Handles "new line", "new paragraph" and "scratch that". A command only
    /// counts when punctuation or the edge of the text sets it apart, so
    /// "a new line of products" stays as words.
    public static func applySpokenCommands(_ text: String) -> String {
        var result = text
        // "scratch that" drops the sentence being spoken, or the one before it
        // when it stands alone.
        let scratch = regex("(?:^|(?<=[.!?\\n]))[^.!?\\n]*?(?:[.!?][ \\t]*)?(?<![\\p{L}])scratch that(?![\\p{L}])[.!,]?[ \\t]*")
        while true {
            let source = result as NSString
            guard let match = scratch.firstMatch(in: result, range: NSRange(location: 0, length: source.length)) else { break }
            result = source.replacingCharacters(in: match.range, with: " ")
        }
        // Quotes only in pairs, so a lone "quote" stays a word.
        result = replace(result, "[,]?[ \\t]*(?<![\\p{L}])(?:open quote|quote)[,.]?[ \\t]+(.+?)[,.]?[ \\t]*(?<![\\p{L}])(?:close quote|end quote|unquote)(?![\\p{L}])", with: " \"$1\"")
        for (phrase, lineBreak) in [("new paragraph", "\n\n"), ("new ?line", "\n"), ("line break", "\n")] {
            // Set apart before: start of text or punctuation.
            result = replace(result, "(^|[.!?,;:\\n])[ \\t]*\(phrase)(?![\\p{L}])[.,;:]?[ \\t]*", with: "$1\(lineBreak)")
            // Set apart after: punctuation or end of text.
            result = replace(result, "[ \\t]*(?<![\\p{L}])(?<!\\ba )(?<!\\bthe )\(phrase)(?:[.,;:]|$)[ \\t]*", with: lineBreak)
        }
        guard result != text else { return text }
        result = replace(result, "[,;:](?=\\n)", with: "")
        return tidy(result, capitalize: true)
    }

    /// Cleans up spacing and stray punctuation left behind by removals.
    static func tidy(_ text: String, capitalize: Bool) -> String {
        var result = replace(text, "[ \\t]+", with: " ")
        result = replace(result, " +(?=[,.!?;:])", with: "")
        result = replace(result, "([,;:])(?:[ ]*[,;:])+", with: "$1")
        result = replace(result, "([.!?])[ ]*,", with: "$1")
        result = replace(result, "(?m)^[ ]*[,;:.][ ]*", with: "")
        result = replace(result, "(?m)^[ ]+|[ ]+$", with: "")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return capitalize ? capitalizeSentences(result) : result
    }

    /// Upper-cases the first letter of the text, of each line, and after a
    /// sentence ends. Words with capitals inside, such as "iPhone", are left.
    public static func capitalizeSentences(_ text: String) -> String {
        var characters = Array(text)
        var atStart = true
        var sawEnd = false
        for index in characters.indices {
            let character = characters[index]
            if character.isNewline {
                atStart = true
                sawEnd = false
            } else if ".!?".contains(character) {
                sawEnd = true
            } else if character.isWhitespace {
                if sawEnd { atStart = true }
            } else {
                if atStart, character.isLowercase {
                    let word = characters[index...].prefix { $0.isLetter }
                    let token = String(characters[index...].prefix { !$0.isWhitespace })
                    // Addresses, paths and identifiers keep their case.
                    let isCode = token.contains("/") || token.contains("_") || token.contains("@")
                        || token.range(of: "\\.[a-z]", options: .regularExpression) != nil
                    if !isCode, !word.dropFirst().contains(where: \.isUppercase) {
                        characters[index] = Character(character.uppercased())
                    }
                }
                atStart = false
                sawEnd = false
            }
        }
        return String(characters)
    }

    /// Applies the mechanical parts of a style.
    public static func apply(style: DictationStyle, to text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if style.singleLine {
            result = result.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        if style.dropFinalPeriod, result.hasSuffix("."), !result.hasSuffix("..") {
            result.removeLast()
        }
        if style.lowercase {
            result = result.lowercased()
        }
        return result
    }

    /// Splits long text at sentence ends so each piece fits the on-device
    /// model comfortably.
    public static func chunks(_ text: String, limit: Int = 900) -> [String] {
        guard text.count > limit else { return [text] }
        var pieces: [String] = []
        var current = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence else { return }
            if !current.isEmpty, current.count + sentence.count > limit {
                pieces.append(current)
                current = ""
            }
            current += sentence
            // Unpunctuated speech arrives as one huge sentence; split it by words.
            while current.count > limit {
                let head = current.prefix(limit)
                let cut = head.lastIndex(of: " ") ?? head.endIndex
                pieces.append(String(current[..<cut]))
                current = String(current[cut...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
