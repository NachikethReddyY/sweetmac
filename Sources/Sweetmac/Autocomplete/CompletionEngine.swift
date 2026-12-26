import Foundation

/// The text around the caret, read when a suggestion may be wanted.
struct CompletionContext: Equatable {
  var bundleID: String?
  /// Tells one field from another.
  var field = 0
  var before: String
  var after = ""
  /// In screen coordinates, when the app says where the caret is.
  var caret: CGRect?
  var fieldFrame: CGRect?
  var isSecure = false
  var hasSelection = false
}

protocol CompletionModel: Sendable {
  func complete(_ text: String) async throws -> String
}

@MainActor protocol CompletionSource: AnyObject {
  /// Nil when nothing may be completed here. Apps that are not allowed are not read at all.
  func read(allowing: (String?) -> Bool) -> CompletionContext?
}

@MainActor protocol CompletionDisplay: AnyObject {
  /// False when there is nowhere to show it.
  func show(_ text: String, at context: CompletionContext) -> Bool
  /// Moves past text that has just gone in, keeping the rest on screen.
  func advance(past typed: String, showing rest: String)
  func hide()
}

/// Waits for a pause in typing, asks the model, and holds the one suggestion on screen.
/// Nothing it reads is kept once the suggestion is gone.
@MainActor final class CompletionEngine {
  private let model: CompletionModel
  private let source: CompletionSource
  private let display: CompletionDisplay
  private let type: (String) -> Void
  var allowed: (String?) -> Bool = { _ in true }
  var isWord: (String) -> Bool = { _ in true }
  var debounce: Duration = .milliseconds(180)
  var settle: Duration = .milliseconds(90)

  /// What is shown, and the text it follows.
  private(set) var suggestion: (text: String, anchor: String, field: Int)?
  private(set) var task: Task<Void, Never>?

  init(model: CompletionModel, source: CompletionSource, display: CompletionDisplay, type: @escaping (String) -> Void) {
    self.model = model
    self.source = source
    self.display = display
    self.type = type
  }

  var isShowing: Bool { suggestion != nil }

  /// The user typed `characters`. Typing what is suggested keeps the rest of it.
  func typed(_ characters: String) {
    if let shown = suggestion, shown.text.hasPrefix(characters), shown.text.count > characters.count {
      advance(past: characters)
    } else {
      edited()
    }
  }

  /// The text changed in some other way.
  func edited() {
    reset()
    schedule(debounce)
  }

  /// Forgets everything, as when the caret moves or another app comes forward.
  func reset() {
    task?.cancel()
    task = nil
    suggestion = nil
    display.hide()
  }

  /// Types the suggestion, or its first word. False when there is none, so the key goes to the app.
  func accept(word: Bool) -> Bool {
    guard let shown = suggestion else { return false }
    let piece = word ? CompletionText.firstWord(shown.text) : shown.text
    if piece == shown.text {
      reset()
      type(piece)
      schedule(debounce + settle)
    } else {
      advance(past: piece)
      type(piece)
    }
    return true
  }

  func dismiss() -> Bool {
    guard suggestion != nil else { return false }
    reset()
    return true
  }

  private func advance(past piece: String) {
    guard var shown = suggestion else { return }
    task?.cancel()
    shown.text.removeFirst(piece.count)
    shown.anchor = String((shown.anchor + piece).suffix(80))
    suggestion = shown
    display.advance(past: piece, showing: shown.text)
    schedule(settle)
  }

  private func schedule(_ delay: Duration) {
    task?.cancel()
    task = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      await self?.run()
    }
  }

  private func run(retries: Int = 2) async {
    guard let context = source.read(allowing: allowed), allowed(context.bundleID), CompletionText.wants(context) else {
      return reset()
    }
    if let shown = suggestion {
      // Put what is left where the caret now is.
      if context.field == shown.field, context.before.hasSuffix(shown.anchor) {
        if !display.show(shown.text, at: context) { reset() }
        return
      }
      // Some apps are slow to say what was typed.
      if retries > 0 {
        try? await Task.sleep(for: settle)
        guard !Task.isCancelled else { return }
        return await run(retries: retries - 1)
      }
      suggestion = nil
      display.hide()
    }
    guard let reply = try? await model.complete(CompletionText.tail(context.before)), !Task.isCancelled,
          let now = source.read(allowing: allowed), !now.isSecure, now.field == context.field,
          now.before == context.before, now.after == context.after,
          let text = CompletionText.clean(reply, after: now.before, isWord: isWord),
          display.show(text, at: now)
    else { return }
    suggestion = (text, String(now.before.suffix(80)), now.field)
  }
}
