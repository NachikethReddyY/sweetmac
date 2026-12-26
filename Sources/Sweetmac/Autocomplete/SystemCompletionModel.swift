import Foundation
import FoundationModels

/// Apple's on-device model, asked to carry text on rather than answer it.
@available(macOS 26.0, *)
actor SystemCompletionModel: CompletionModel {
  /// Made ahead for the next request. Every request gets a fresh one, so nothing typed carries over.
  private var warm: LanguageModelSession?

  private static let instructions = """
    You predict the next words of text someone is typing. You never reply to it, answer it or explain it. \
    Output only the words that come next, in the writer's voice and language, at most eight words.
    """
  private static let examples = [
    ("I think we should ", "wait until Friday."), ("Thank you so much for ", "your help today."),
    ("Are you free to", " meet tomorrow?"), ("The weather today is really ni", "ce and warm."),
  ]

  private static func makeSession() -> LanguageModelSession {
    var entries: [Transcript.Entry] = [
      .instructions(.init(segments: [.text(.init(content: instructions))], toolDefinitions: []))
    ]
    for (typed, next) in examples {
      entries.append(.prompt(.init(segments: [.text(.init(content: typed))])))
      entries.append(.response(.init(assetIDs: [], segments: [.text(.init(content: next))])))
    }
    let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    return LanguageModelSession(model: model, transcript: Transcript(entries: entries))
  }

  func prewarm() {
    guard SystemLanguageModel.default.isAvailable else { return }
    let session = warm ?? Self.makeSession()
    session.prewarm()
    warm = session
  }

  func complete(_ text: String) async throws -> String {
    guard SystemLanguageModel.default.isAvailable else { throw CancellationError() }
    let session = warm ?? Self.makeSession()
    warm = nil
    // `sampling:` is the older name, and the only one the macOS 26 SDK has.
    let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 14)
    let reply = try await session.respond(to: text, options: options).content
    prewarm()
    return reply
  }
}
