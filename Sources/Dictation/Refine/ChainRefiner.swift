import Foundation

/// Two cleanup passes: a small transcript model strips fillers and punctuates,
/// then a writing model lays the result out for the style. Either pass failing
/// leaves the other's work.
public struct ChainRefiner: TextRefiner {
    private let first: any TextRefiner
    private let second: any TextRefiner

    static let secondPassNote = "The text has already been tidied once. Concentrate on layout and the style, and keep numbers, symbols, names and addresses exactly as written."

    public init(first: any TextRefiner, second: any TextRefiner) {
        self.first = first
        self.second = second
    }

    public func prewarm(instructions: String, style: DictationStyle) async {
        await first.prewarm(instructions: instructions, style: style)
        await second.prewarm(instructions: instructions + "\n\n" + Self.secondPassNote, style: style)
    }

    public func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
        var tidied: String?
        do {
            let output = CleanupPrompt.unwrap(try await first.refine(text, instructions: instructions, style: style), original: text)
            if CleanupGuard.rejection(raw: text, cleaned: output, allowRewrite: false) == nil { tidied = output }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The second pass can start from the transcript instead.
        }
        try Task.checkCancellation()
        let input = tidied ?? text
        do {
            let output = CleanupPrompt.unwrap(
                try await second.refine(input, instructions: instructions + "\n\n" + Self.secondPassNote, style: style),
                original: input
            )
            if let tidied, CleanupGuard.rejection(raw: input, cleaned: output, allowRewrite: style.allowRewrite) != nil {
                return tidied
            }
            return output
        } catch {
            if let tidied, !(error is CancellationError) { return tidied }
            throw error
        }
    }

    public func edit(selection: String, instruction: String) async throws -> String {
        try await second.edit(selection: selection, instruction: instruction)
    }
}
