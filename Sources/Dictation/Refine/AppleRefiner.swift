import Foundation
import FoundationModels

/// Cleanup with the language model built into macOS. Free, offline, and nothing
/// extra to hold in memory while the speech model is loaded.
@available(macOS 26.0, *)
public actor AppleRefiner: TextRefiner {
    /// A session made ahead of time for one request. Each request gets a fresh
    /// session, so one dictation can never leak into the next.
    private var warm: (instructions: String, session: LanguageModelSession)?

    public init() {}

    /// Content transformation guardrails let ordinary dictation through that
    /// the default guardrails would refuse.
    private static var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }

    private static func makeCleanupSession(_ instructions: String) -> LanguageModelSession {
        var entries: [Transcript.Entry] = [
            .instructions(.init(segments: [.text(.init(content: instructions))], toolDefinitions: [])),
        ]
        for example in CleanupPrompt.examples {
            entries.append(.prompt(.init(segments: [.text(.init(content: CleanupPrompt.userMessage(example.spoken)))])))
            entries.append(.response(.init(assetIDs: [], segments: [.text(.init(content: example.written))])))
        }
        return LanguageModelSession(model: model, transcript: Transcript(entries: entries))
    }

    public func prewarm(instructions: String, style: DictationStyle) async {
        prewarm(instructions: instructions)
    }

    private func prewarm(instructions: String) {
        guard LocalModelStatus.current == .available else { return }
        // Asked again even for a waiting session: macOS drops an idle model.
        if let warm, warm.instructions == instructions {
            warm.session.prewarm()
            return
        }
        let session = Self.makeCleanupSession(instructions)
        session.prewarm()
        warm = (instructions, session)
    }

    public func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
        try Self.requireModel()
        let session: LanguageModelSession
        if let warm, warm.instructions == instructions {
            session = warm.session
            self.warm = nil
        } else {
            session = Self.makeCleanupSession(instructions)
        }
        // `sampling:` is the older name, and the only one the macOS 26 SDK has.
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: Self.tokenBudget(text))
        let reply = try await session.respond(to: CleanupPrompt.userMessage(text), options: options).content
        // Have the next one waiting, without holding up this reply.
        Task { self.prewarm(instructions: instructions) }
        return reply
    }

    public func edit(selection: String, instruction: String) async throws -> String {
        try Self.requireModel()
        let session = LanguageModelSession(model: Self.model, instructions: CleanupPrompt.editInstructions)
        let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: 2000)
        let message = CleanupPrompt.editMessage(selection: selection, instruction: instruction)
        return try await session.respond(to: message, options: options).content
    }

    private static func tokenBudget(_ text: String) -> Int {
        min(2000, max(120, text.count / 2 + 80))
    }

    private static func requireModel() throws {
        let status = LocalModelStatus.current
        guard status == .available else { throw DictationError(status.cleanupMessage) }
    }
}

public extension LocalModelStatus {
    var cleanupMessage: String {
        switch self {
        case .available: "Ready. Runs on this Mac, free, with nothing sent anywhere."
        case .notEnabled: "Turn on Apple Intelligence in System Settings to use on-device cleanup."
        case .notEligible: "This Mac does not support Apple Intelligence. Choose cloud cleanup or basic rules."
        case .notReady: "Apple's model is still downloading. Basic rules are used until it is ready."
        case .unsupportedSystem: "Apple Intelligence cleanup needs macOS 26 or later."
        }
    }
}
