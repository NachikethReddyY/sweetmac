import XCTest
@testable import Sweetmac

private final class FakeModel: CompletionModel, @unchecked Sendable {
  private let lock = NSLock()
  private var asked: [String] = []
  var reply = " tomorrow morning."
  var delay: Duration = .zero
  var prompts: [String] { lock.withLock { asked } }
  func complete(_ text: String) async throws -> String {
    lock.withLock { asked.append(text) }
    try await Task.sleep(for: delay)
    return reply
  }
}

@MainActor private final class FakeScreen: CompletionSource, CompletionDisplay {
  var context: CompletionContext? = CompletionContext(bundleID: "test.editor", field: 1, before: "See you")
  var shown: String?
  var typed = ""
  var reads = 0

  func read(allowing: (String?) -> Bool) -> CompletionContext? {
    guard let context, allowing(context.bundleID) else { return nil }
    reads += 1
    return context
  }
  func show(_ text: String, at context: CompletionContext) -> Bool { shown = text; return true }
  func advance(past typed: String, showing rest: String) { shown = rest }
  func hide() { shown = nil }
  func type(_ text: String) {
    typed += text
    context?.before += text
  }
}

@MainActor final class AutocompleteTests: XCTestCase {
  private let model = FakeModel()
  private let screen = FakeScreen()
  private lazy var engine: CompletionEngine = {
    let engine = CompletionEngine(model: model, source: screen, display: screen) { [screen] in screen.type($0) }
    engine.debounce = .milliseconds(20)
    engine.settle = .milliseconds(5)
    return engine
  }()

  private func finish() async { await engine.task?.value }
  private func suggest() async {
    engine.edited()
    await finish()
  }

  func testDebouncesAndCancels() async {
    for _ in 0..<5 { engine.typed("x") }
    await finish()
    XCTAssertEqual(model.prompts, ["See you"])
    XCTAssertEqual(screen.shown, " tomorrow morning.")

    model.delay = .milliseconds(80)
    engine.edited()
    try? await Task.sleep(for: .milliseconds(40))
    let stale = engine.task
    engine.reset()
    await stale?.value
    XCTAssertNil(screen.shown)
    XCTAssertFalse(engine.isShowing)
  }

  func testDropsAReplyForTextThatChanged() async {
    model.delay = .milliseconds(60)
    engine.edited()
    try? await Task.sleep(for: .milliseconds(35))
    screen.context?.before = "Something else"
    await finish()
    XCTAssertNil(screen.shown)
  }

  func testAcceptsAll() async {
    XCTAssertFalse(engine.accept(word: false), "Tab is left alone with nothing showing")
    await suggest()
    XCTAssertTrue(engine.accept(word: false))
    XCTAssertEqual(screen.typed, " tomorrow morning.")
    XCTAssertNil(screen.shown)
    XCTAssertFalse(engine.accept(word: false))
  }

  func testAcceptsAWordAtATimeWithoutAskingAgain() async {
    await suggest()
    XCTAssertTrue(engine.accept(word: true))
    XCTAssertEqual(screen.typed, " tomorrow")
    XCTAssertEqual(screen.shown, " morning.")
    await finish()
    XCTAssertTrue(engine.accept(word: true))
    XCTAssertEqual(screen.typed, " tomorrow morning.")
    XCTAssertEqual(model.prompts.count, 1)
  }

  func testTypingTheSuggestionKeepsIt() async {
    await suggest()
    screen.context?.before += " t"
    engine.typed(" ")
    engine.typed("t")
    XCTAssertEqual(screen.shown, "omorrow morning.")
    await finish()
    XCTAssertEqual(model.prompts.count, 1)
    engine.typed("z")
    XCTAssertNil(screen.shown)
  }

  func testKeys() async {
    XCTAssertEqual(CompletionKey(code: 48, flags: [], characters: "\t"), .tab)
    XCTAssertEqual(CompletionKey(code: 48, flags: .maskShift, characters: "\t"), .other)
    XCTAssertEqual(CompletionKey(code: 9, flags: .maskCommand, characters: "v"), .other)
    XCTAssertEqual(CompletionKey(code: 36, flags: [], characters: "\r"), .other)
    XCTAssertEqual(CompletionKey(code: 123, flags: [], characters: "\u{F702}"), .other)
    for key in [CompletionKey.tab, .rightArrow, .escape] {
      XCTAssertFalse(key.apply(to: engine, tabTakesWord: false))
    }
    await suggest()
    XCTAssertTrue(CompletionKey.escape.apply(to: engine, tabTakesWord: false))
    XCTAssertNil(screen.shown)
    await suggest()
    XCTAssertTrue(CompletionKey.rightArrow.apply(to: engine, tabTakesWord: false))
    XCTAssertEqual(screen.typed, " tomorrow")
  }

  func testNothingWhereItDoesNotBelong() async {
    var contexts: [CompletionContext] = [.init(before: "See you"), .init(before: "See you"), .init(before: "See you"),
      .init(before: "Hi"), .init(before: "See you\n")]
    contexts[0].isSecure = true
    contexts[1].hasSelection = true
    contexts[2].after = "l"
    for context in contexts {
      screen.context = context
      await suggest()
      XCTAssertNil(screen.shown)
    }
    screen.context = .init(bundleID: "com.apple.Terminal", before: "git commit")
    engine.allowed = { $0 != "com.apple.Terminal" }
    screen.reads = 0
    await suggest()
    XCTAssertEqual(screen.reads, 0)
    XCTAssertEqual(model.prompts, [])
  }

  func testExclusions() {
    let suite = "AutocompleteTests"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let complete = AutocompleteController(defaults: defaults)
    XCTAssertFalse(complete.allows("com.apple.Terminal"))
    XCTAssertFalse(complete.allows("com.1password.1password"))
    XCTAssertFalse(complete.allows(nil))
    XCTAssertTrue(complete.allows("com.apple.TextEdit"))
    complete.exclude("com.apple.TextEdit")
    XCTAssertFalse(AutocompleteController(defaults: defaults).allows("com.apple.TextEdit"))
  }

  func testCleansReplies() {
    let words: Set = ["for", "forward", "see", "you", "probably", "plan", "the", "report", "appreciate", "i", "can't"]
    func clean(_ reply: String, _ before: String) -> String? {
      CompletionText.clean(reply, after: before) { words.contains($0.lowercased()) }
    }
    XCTAssertEqual(clean("ard to it.", "I look forw"), "ard to it.")
    XCTAssertEqual(clean("ciate it.", "I really appre"), "ciate it.")
    XCTAssertEqual(clean("plan something.", "We should probably"), " plan something.")
    XCTAssertEqual(clean(" me soon", "Get back to "), "me soon")
    XCTAssertEqual(clean("See you soon", "See you"), " soon")
    XCTAssertEqual(clean("I look forward to it", "I look forw"), "ard to it")
    XCTAssertEqual(clean("\"next week.\"", "Moved to "), "next week.")
    XCTAssertEqual(clean("\nsoon. Then more.\nAnd more", "Back "), "soon.")
    XCTAssertEqual(clean("one two three four five six seven eight nine ten", "Count "), "one two three four five six seven eight")
    XCTAssertEqual(clean("at 3.5 percent", "Rates are "), "at 3.5 percent")
    XCTAssertNil(clean("I'm sorry, but I can't assist with that.", "How to "))
    XCTAssertNil(clean("Sure, here is the text", "Please "))
    XCTAssertNil(clean("See you", "See you"))
    XCTAssertNil(clean("  \n", "See you"))
    XCTAssertEqual(CompletionText.firstWord(" tomorrow, then"), " tomorrow,")
    XCTAssertEqual(CompletionText.tail(String(repeating: "word ", count: 300)).prefix(5), "word ")
    XCTAssertLessThanOrEqual(CompletionText.tail(String(repeating: "word ", count: 300)).count, CompletionText.contextLimit)
  }

  /// SWEETMAC_MODEL_TEST=1 swift test --filter testRealModel
  func testRealModel() async throws {
    guard ProcessInfo.processInfo.environment["SWEETMAC_MODEL_TEST"] != nil else {
      throw XCTSkip("Set SWEETMAC_MODEL_TEST=1 to ask Apple's model")
    }
    guard #available(macOS 26.0, *), AutocompletePage.modelProblem == nil else { throw XCTSkip("No model here") }
    let prefixes = [
      "Hi Sarah, thanks for getting back to ", "I wanted to let you know that ", "The meeting has been moved to ",
      "Could you please send me the ", "I look forw", "Let me know if you have any ", "I'm running about ten minutes ",
      "The quick brown fox ", "We should probably", "Thanks for your help, I really appre", "Unfortunately, I won't be able to ",
      "In this report, we will ", "Happy birthday! I hope you have a ", "The main reason for the delay is ",
      "Can we schedule a call ", "My favorite thing about summer is ", "def add(a, b):\n    return ",
      "Please find attached the ", "Sorry for the late reply, I've been ", "Once the tests pass, we can ",
      "Dear hiring manager, I am writing to ", "lol yeah that was so ", "Je voudrais réserver une table pour ",
      "The server returned a 500 error when ",
    ]
    let model = SystemCompletionModel()
    await model.prewarm()
    var times: [Double] = []
    for prefix in prefixes {
      let start = Date()
      do {
        let reply = try await model.complete(prefix)
        times.append(-start.timeIntervalSinceNow)
        let shown = CompletionText.clean(reply, after: prefix) {
          NSSpellChecker.shared.checkSpelling(of: $0, startingAt: 0).location == NSNotFound
        }
        print(String(format: "%.2fs", times.last!), prefix.debugDescription, "→", shown?.debugDescription ?? "(none, from \(reply.debugDescription))")
      } catch {
        print("error", prefix.debugDescription, error)
      }
    }
    times.sort()
    XCTAssertFalse(times.isEmpty)
    if !times.isEmpty {
      print(String(format: "median %.2fs, p90 %.2fs, max %.2fs", times[times.count / 2], times[times.count * 9 / 10], times.last!))
    }
  }
}
