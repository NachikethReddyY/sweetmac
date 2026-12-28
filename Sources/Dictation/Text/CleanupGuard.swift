import Foundation

/// Decides whether a cleanup model's output is still the speaker's message.
/// A small model sometimes answers a dictated question or invents text; when
/// that happens the basic-rules version is inserted instead.
public enum CleanupGuard {
    private static let assistantOpenings = [
        "i'm sorry", "i am sorry", "i apologize", "i apologise", "i cannot", "i can't assist", "i can't help",
        "as an ai", "as a language model", "sure, here", "sure! here", "certainly", "here is the", "here's the",
        "here is your", "here's your", "of course",
    ]

    /// - Returns: nil when the output is acceptable, otherwise why it was refused.
    public static func rejection(
        raw: String, cleaned: String, allowRewrite: Bool = false, vocabulary: [String] = []
    ) -> String? {
        let output = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.isEmpty { return "The model returned nothing." }

        let lowerOutput = output.lowercased().replacingOccurrences(of: "’", with: "'")
        let lowerRaw = raw.lowercased().replacingOccurrences(of: "’", with: "'")
        if assistantOpenings.contains(where: { lowerOutput.hasPrefix($0) && !lowerRaw.contains($0) }) {
            return "The model replied instead of cleaning."
        }
        let spoken = words(raw)
        let written = words(output)
        let spokenTerms = Set(spoken)
        let echoesVocabulary = vocabulary.contains { term in
            let suffix = words(term)
            guard !suffix.isEmpty, written.suffix(suffix.count).elementsEqual(suffix),
                  suffix.allSatisfy({ !spokenTerms.contains($0) }),
                  let tail = output.range(of: term, options: [.caseInsensitive, .backwards])
            else { return false }
            let preceding = output[..<tail.lowerBound]
            if preceding.trimmingCharacters(in: .whitespacesAndNewlines).last.map(".!?;:,–—".contains) == true {
                return true
            }
            if preceding.last?.isNewline == true { return true }
            return words(String(preceding)) == spoken
        }
        if echoesVocabulary { return "The model appended a dictionary entry." }
        if allowRewrite {
            return output.count > max(raw.count * 5, 600) ? "The model's output was far too long." : nil
        }
        // Two changes that are small on the page and turn the meaning round. Someone who took
        // something back ("at 5, no, 6") meant for part of it to go.
        if !takesBack(lowerRaw) {
            if negations(lowerRaw) != negations(lowerOutput) { return "The model changed a “not”." }
            if !keepsNumbers(lowerRaw, lowerOutput) { return "The model changed a number." }
        }

        if written.count > Int(Double(spoken.count) * 1.4) + 6 { return "The model added text." }
        if spoken.count >= 5, written.count < spoken.count / 3 { return "The model dropped most of the text." }

        // Most longer words in the output must come from what was said. Joined
        // neighbours cover "use effect" becoming "useEffect".
        var source = Set(spoken)
        for index in spoken.indices.dropLast() { source.insert(spoken[index] + spoken[index + 1]) }
        // The user's own terms may legitimately replace what was heard.
        source.formUnion(vocabulary.flatMap(words))
        let content = written.filter { $0.count > 3 && !$0.allSatisfy(\.isNumber) }
        if !content.isEmpty {
            let known = content.filter { word in
                source.contains(word) || source.contains { $0.count > 3 && sharesStem($0, word) }
            }
            let needed = content.count >= 3 ? 0.6 : 0.5
            if Double(known.count) / Double(content.count) < needed { return "The model changed the wording too much." }
        }
        return nil
    }

    private static let takingBack = #"\b(actually|i mean|sorry|rather|instead|scratch|make that|wait)\b|\bno,"#

    static func takesBack(_ text: String) -> Bool {
        text.range(of: takingBack, options: .regularExpression) != nil
    }

    private static let negatives: Set<String> = [
        "not", "no", "never", "nothing", "none", "nobody", "without", "cannot", "cant", "dont", "doesnt",
        "didnt", "wont", "wouldnt", "shouldnt", "couldnt", "isnt", "arent", "wasnt", "werent", "havent",
        "hasnt", "hadnt", "aint", "mustnt", "neednt",
    ]

    /// How many times something is denied. A stutter counts once.
    static func negations(_ text: String) -> Int {
        var last = ""
        var count = 0
        for word in words(text) {
            if word != last, negatives.contains(word) { count += 1 }
            last = word
        }
        return count
    }

    private static let spelled = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
        "twelve",
    ]

    /// Every figure heard is still there, as figures or, when small, as a word. "5" may become
    /// "5:00" or "5.00", and "1500" may gain a comma.
    static func keepsNumbers(_ raw: String, _ cleaned: String) -> Bool {
        func figures(_ text: String) -> [String] {
            let plain = text.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
            let pattern = try! NSRegularExpression(pattern: #"\d+(?:[.:]\d+)*"#)
            return pattern.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
                .compactMap { Range($0.range, in: plain).map { String(plain[$0]) } }
        }
        func bare(_ figure: String) -> String {
            figure.replacingOccurrences(of: #"[.:]00$"#, with: "", options: .regularExpression)
        }
        var left = figures(cleaned).map(bare)
        let written = Set(words(cleaned))
        return figures(raw).map(bare).allSatisfy { figure in
            if let at = left.firstIndex(of: figure) {
                left.remove(at: at)
                return true
            }
            return Int(figure).map { spelled.indices.contains($0) && written.contains(spelled[$0]) } ?? false
        }
    }

    private static func sharesStem(_ a: String, _ b: String) -> Bool {
        a.prefix(4) == b.prefix(4)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
