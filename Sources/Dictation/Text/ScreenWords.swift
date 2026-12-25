import AppKit
import Foundation
import Vision

/// Names and technical terms visible in the window being dictated into, used
/// as hints for that one dictation. The picture is read in memory and dropped;
/// neither it nor its text is saved or logged.
public enum ScreenWords {
    public static let maximum = 24

    /// Reads the front window of a process.
    @MainActor
    public static func read(pid: pid_t, isOrdinaryWord: @escaping (String) -> Bool) async -> [String] {
        guard ScreenCapturer.hasPermission else { return [] }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let front = windows.first { window in
            (window[kCGWindowOwnerPID as String] as? pid_t) == pid
                && (window[kCGWindowLayer as String] as? Int) == 0
                && ((window[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0) > 120
        }
        guard let id = front?[kCGWindowNumber as String] as? UInt32,
              let image = try? await ScreenCapturer.captureWindow(id: id),
              let text = try? await recognise(image)
        else { return [] }
        return terms(in: text, isOrdinaryWord: isOrdinaryWord)
    }

    /// Off the main thread, and without language correction: that would
    /// "correct" the very names being looked for, and its first load takes
    /// many seconds.
    private nonisolated static func recognise(_ image: CGImage) async throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static let labels: Set<String> = [
        "recent", "sidebar", "settings", "search", "home", "file", "edit", "view", "window", "help", "new",
        "open", "save", "close", "share", "more", "today", "info", "debug", "error", "warn", "todo", "note", "ok",
    ]

    /// Words that look like names or jargon, most frequent first.
    public static func terms(in text: String, isOrdinaryWord: (String) -> Bool) -> [String] {
        var counts: [String: (term: String, count: Int, first: Int)] = [:]
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:!?()[]{}<>\"“”|/\\=…•·"))
        for (index, piece) in text.components(separatedBy: separators).enumerated() {
            var token = piece.trimmingCharacters(in: CharacterSet(charactersIn: ".'’-–—_*#@$%&+~`^"))
            if token.hasSuffix("’s") || token.hasSuffix("'s") { token.removeLast(2) }
            guard (2...32).contains(token.count), token.first?.isLetter == true, !labels.contains(token.lowercased()) else { continue }
            let rest = token.dropFirst()
            let acronym = token.count <= 6 && token.allSatisfy { $0.isUppercase || $0.isNumber }
            let inner = rest.contains(where: \.isUppercase) && token.contains(where: \.isLowercase)
            let identifier = token.contains("_") || (token.contains(where: \.isNumber) && token.count >= 4)
            let name = token.count >= 3 && token.first?.isUppercase == true && !isOrdinaryWord(token.lowercased())
            guard acronym || inner || identifier || name else { continue }
            let key = token.lowercased()
            counts[key] = (counts[key]?.term ?? token, (counts[key]?.count ?? 0) + 1, counts[key]?.first ?? index)
        }
        return counts.values
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.first < $1.first }
            .prefix(maximum)
            .map(\.term)
    }

    /// Gives a misheard name the spelling seen on screen. Only words that are
    /// not ordinary vocabulary, and differ by one letter or by case, change.
    public static func correct(_ text: String, using terms: [String], isOrdinaryWord: (String) -> Bool) -> String {
        guard !terms.isEmpty else { return text }
        var pairs: [(String, String)] = []
        for word in Set(CorrectionLearner.words(text)) where word.count >= 5 && !isOrdinaryWord(word.lowercased()) {
            if let match = terms.first(where: {
                $0.count >= 5 && $0 != word && CorrectionLearner.editDistance($0.lowercased(), word.lowercased()) <= 1
            }) {
                pairs.append((word, match))
            }
        }
        return PhraseReplacer.replace(text, using: pairs)
    }
}
