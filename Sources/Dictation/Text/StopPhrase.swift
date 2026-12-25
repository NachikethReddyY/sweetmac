import Foundation

/// A spoken phrase that ends hands-free dictation. It never reaches the text.
public enum StopPhrase {
    public static let standard = "stop dictation"

    private static func words(_ text: String) -> [(key: String, start: String.Index)] {
        var result: [(String, String.Index)] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            let key = String(text[start..<index].lowercased().filter { $0.isLetter || $0.isNumber })
            if !key.isEmpty { result.append((key, start)) }
        }
        return result
    }

    /// Where the phrase begins, when the last words of `text` are the phrase.
    private static func start(of phrase: String, endingIn text: String) -> String.Index? {
        let wanted = words(phrase).map(\.key)
        let spoken = words(text)
        guard !wanted.isEmpty, spoken.count >= wanted.count else { return nil }
        let tail = spoken.suffix(wanted.count)
        return tail.map(\.key) == wanted ? tail.first?.start : nil
    }

    /// Whole words only, ignoring case and punctuation: "stops dictation" and
    /// "stop dictations" do not count.
    public static func ends(_ text: String, with phrase: String) -> Bool {
        start(of: phrase, endingIn: text) != nil
    }

    /// `text` without the phrase at its end; unchanged when it is not there.
    public static func removing(_ phrase: String, from text: String) -> String {
        guard let cut = start(of: phrase, endingIn: text) else { return text }
        return String(text[..<cut]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:-–—")))
    }
}
