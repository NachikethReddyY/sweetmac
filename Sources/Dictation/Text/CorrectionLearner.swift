import AppKit
import Foundation

/// A word the user changed after dictating it.
public struct Correction: Hashable, Codable, Sendable {
    public var heard: String
    public var corrected: String

    public init(heard: String, corrected: String) {
        self.heard = heard
        self.corrected = corrected
    }
}

/// A correction waiting to be added to the dictionary.
public struct CorrectionSuggestion: Codable, Equatable, Identifiable, Sendable {
    public var correction: Correction
    public var count: Int
    public var id: String { CorrectionLearner.key(correction) }
}

/// An addition made to the dictionary, with what is needed to take it back.
public struct DictionaryChange: Equatable, Sendable {
    public var correction: Correction
    var createdEntry: Bool
}

/// Learns spellings from the edits made to dictated text.
public enum CorrectionLearner {
    /// - Parameters:
    ///   - inserted: what dictation typed.
    ///   - edited: the field's text afterwards; it may hold much more.
    ///   - isOrdinaryWord: whether a lower-case word is plain vocabulary.
    public static func corrections(
        inserted: String, edited: String, isOrdinaryWord: (String) -> Bool
    ) -> [Correction] {
        let before = words(inserted)
        var after = words(edited)
        guard !before.isEmpty, !after.isEmpty, before.count <= 300 else { return [] }
        if after.count > 3000 { after = Array(after.suffix(3000)) }
        let (pairs, matched) = align(before, after)
        // Unless most of the dictation is still there, this is other text.
        guard Double(matched) >= Double(before.count) * 0.5 else { return [] }

        var found: [Correction] = []
        for pair in pairs {
            let heard = pair.heard.joined(separator: " ")
            let corrected = pair.corrected.joined(separator: " ")
            guard isCorrection(heard: heard, corrected: corrected, isOrdinaryWord: isOrdinaryWord) else { continue }
            found.append(Correction(heard: heard, corrected: corrected))
        }
        // Many changes at once is rewriting, not fixing spellings.
        return found.count <= 4 ? found : []
    }

    public static func key(_ correction: Correction) -> String {
        "\(correction.heard.lowercased())→\(correction.corrected)"
    }

    static func isCorrection(heard: String, corrected: String, isOrdinaryWord: (String) -> Bool) -> Bool {
        let a = letters(heard), b = letters(corrected)
        guard b.count >= 3, a.count >= 2, corrected != heard else { return false }
        let inner = corrected.split(separator: " ").contains { word in
            word.dropFirst().contains(where: \.isUppercase) || word.contains(where: \.isNumber)
        }
        // Only the capital at the start of a sentence differs.
        if heard.lowercased() == corrected.lowercased() { return inner }
        // It must sound roughly alike: a different word is an edit of meaning.
        let distance = Double(editDistance(a, b)) / Double(max(a.count, b.count))
        guard distance <= 0.5 || (a.first == b.first && distance <= 0.65) else { return false }
        if inner { return true }
        // Several heard words becoming one is the usual shape of a misheard
        // term, even one the spelling checker knows, such as "Kubernetes".
        if heard.split(separator: " ").count > corrected.split(separator: " ").count { return true }
        // Names and jargon, which a dictionary of ordinary words does not hold.
        return corrected.split(separator: " ").contains { !isOrdinaryWord(letters(String($0))) }
    }

    /// Whether macOS's spelling checker knows a word.
    @MainActor
    public static func isOrdinaryWord(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word.lowercased(), startingAt: 0).location == NSNotFound
    }

    private static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"'“”‘’()[]{}…")) }
            .filter { !$0.isEmpty }
    }

    /// Aligns all of `before` against the best-matching stretch of `after`, and
    /// returns the runs that differ.
    private static func align(_ before: [String], _ after: [String]) -> ([(heard: [String], corrected: [String])], Int) {
        let n = before.count, m = after.count
        let lowerBefore = before.map { $0.lowercased() }, lowerAfter = after.map { $0.lowercased() }
        var score = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n { score[i][0] = Int32(-i) }
        for i in 1...n {
            for j in 1...m {
                let same: Int32 = lowerBefore[i - 1] == lowerAfter[j - 1] ? 2 : -1
                score[i][j] = max(score[i - 1][j - 1] + same, score[i - 1][j] - 1, score[i][j - 1] - 1)
            }
        }
        // On a tie take the longer stretch, so a changed last word counts as
        // changed rather than deleted.
        var j = (0...m).reversed().max { score[n][$0] < score[n][$1] } ?? m
        var i = n
        var matched = 0
        var pairs: [(heard: [String], corrected: [String])] = []
        var heard: [String] = [], corrected: [String] = []
        func flush() {
            if !heard.isEmpty, !corrected.isEmpty, heard.count <= 3, corrected.count <= 3 {
                pairs.append((heard.reversed(), corrected.reversed()))
            }
            heard = []
            corrected = []
        }
        while i > 0 {
            if j > 0, lowerBefore[i - 1] == lowerAfter[j - 1], score[i][j] == score[i - 1][j - 1] + 2 {
                flush()
                // Same word, different capitals inside it: "fluidAudio".
                if before[i - 1] != after[j - 1] { pairs.append(([before[i - 1]], [after[j - 1]])) }
                matched += 1
                i -= 1
                j -= 1
            } else if j > 0, score[i][j] == score[i - 1][j - 1] - 1 {
                heard.append(before[i - 1])
                corrected.append(after[j - 1])
                i -= 1
                j -= 1
            } else if score[i][j] == score[i - 1][j] - 1 {
                heard.append(before[i - 1])
                i -= 1
            } else {
                corrected.append(after[j - 1])
                j -= 1
            }
        }
        flush()
        return (pairs.reversed(), matched)
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty else { return y.count }
        guard !y.isEmpty else { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = row[j]
                row[j] = next
            }
        }
        return row[y.count]
    }
}

public extension DictationSettings {
    /// Adds a term, or another way it gets heard.
    mutating func addToDictionary(_ term: String, heardAs: String? = nil) {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let alias = heardAs.flatMap { $0.lowercased() == term.lowercased() ? nil : $0 }
        if let index = dictionary.firstIndex(where: { $0.term.lowercased() == term.lowercased() }) {
            dictionary[index].term = term
            if let alias, !dictionary[index].soundsLike.contains(where: { $0.lowercased() == alias.lowercased() }) {
                dictionary[index].soundsLike.append(alias)
            }
        } else {
            dictionary.append(VocabularyEntry(term: term, soundsLike: alias.map { [$0] } ?? []))
        }
    }

    /// Adds corrections to the dictionary, or suggests them. With
    /// `autoAddCorrections`, a fix goes straight in unless what was heard is an
    /// ordinary word that should not be replaced everywhere.
    @discardableResult
    mutating func learn(
        _ corrections: [Correction], isOrdinaryWord: (String) -> Bool
    ) -> (added: [DictionaryChange], suggested: [Correction]) {
        var added: [DictionaryChange] = []
        var suggested: [Correction] = []
        for correction in corrections {
            let key = CorrectionLearner.key(correction)
            guard !dismissedCorrections.contains(key),
                  !dictionary.contains(where: { entry in
                      entry.term == correction.corrected
                          && entry.soundsLike.contains { $0.lowercased() == correction.heard.lowercased() }
                  })
            else { continue }
            let words = correction.heard.split(separator: " ")
            let safe = words.count > 1 || words.contains { !isOrdinaryWord($0.lowercased()) }
                || correction.heard.lowercased() == correction.corrected.lowercased()
            if autoAddCorrections, safe {
                added.append(add(correction))
            } else if let index = suggestions.firstIndex(where: { $0.id == key }) {
                suggestions[index].count += 1
                suggested.append(correction)
            } else {
                suggestions.insert(CorrectionSuggestion(correction: correction, count: 1), at: 0)
                suggestions = Array(suggestions.prefix(30))
                suggested.append(correction)
            }
        }
        return (added, suggested)
    }

    @discardableResult
    mutating func add(_ correction: Correction) -> DictionaryChange {
        let isNew = !dictionary.contains { $0.term.lowercased() == correction.corrected.lowercased() }
        addToDictionary(correction.corrected, heardAs: correction.heard)
        let key = CorrectionLearner.key(correction)
        suggestions.removeAll { $0.id == key }
        dismissedCorrections.removeAll { $0 == key }
        return DictionaryChange(correction: correction, createdEntry: isNew)
    }

    /// Takes an addition back, and does not learn it again by itself.
    mutating func undo(_ change: DictionaryChange) {
        let term = change.correction.corrected.lowercased()
        if let index = dictionary.firstIndex(where: { $0.term.lowercased() == term }) {
            dictionary[index].soundsLike.removeAll { $0.lowercased() == change.correction.heard.lowercased() }
            if change.createdEntry, dictionary[index].soundsLike.isEmpty { dictionary.remove(at: index) }
        }
        dismiss(CorrectionLearner.key(change.correction))
    }

    @discardableResult
    mutating func accept(_ suggestionID: String) -> DictionaryChange? {
        guard let found = suggestions.first(where: { $0.id == suggestionID }) else { return nil }
        return add(found.correction)
    }

    mutating func dismiss(_ suggestionID: String) {
        suggestions.removeAll { $0.id == suggestionID }
        dismissedCorrections = Array((dismissedCorrections + [suggestionID]).suffix(200))
    }
}
