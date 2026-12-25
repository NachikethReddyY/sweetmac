import Foundation

/// Decides whether a sentence is already fit to insert, so the cleanup model's
/// half second or more can be skipped. It errs towards using the model.
public enum CleanupNeed {
    public static let maximumWords = 25
    /// Styles that ask nothing of a sentence which is already clean. Others
    /// (email, formal, code and custom styles) always go to the model.
    static let plainStyles: Set<String> = [DictationStyle.natural.id, DictationStyle.message.id, DictationStyle.veryCasual.id]

    /// Signs of a self-correction, a list, a filler or something spelled out.
    private static let cues = try! NSRegularExpression(
        pattern: "\\b(actually|wait|i mean|sorry|rather|instead|scratch|um+|uh+|erm+|hmm+|you know|yeah|yep|yup|basically|kind of|sort of|i guess|over here|first(?:ly)?|second(?:ly)?|third(?:ly)?|number (?:one|two|three)|bullet|dot|slash|underscore|hashtag|comma|period|full stop|question mark|new (?:line|paragraph)|capital|quote|emoji)\\b|,\\s*like\\s*,|\\b(\\w+)\\s+\\2\\b",
        options: [.caseInsensitive]
    )

    public static func canSkipModel(_ text: String, style: DictationStyle) -> Bool {
        guard plainStyles.contains(style.id), !style.allowRewrite,
              CleanupGuard.words(text).count <= maximumWords,
              // Speech models that punctuate give a capital and a closing mark.
              let first = text.first, first.isUppercase || first.isNumber,
              let last = text.last, ".?!".contains(last)
        else { return false }
        return cues.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) == nil
    }
}
