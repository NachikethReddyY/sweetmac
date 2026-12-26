import SwiftUI
import XCTest

@testable import Sweetmac

/// Sky High's drawings, voice and character. Nothing is said aloud and the screen is never read.
final class SkyStageTests: XCTestCase {
  private func read(_ pieces: [String]) -> (text: String, marks: [SkyMark]) {
    var parser = SkyMarkParser()
    var found: [SkyPiece] = []
    for piece in pieces { found += parser.add(piece) }
    found += parser.finish()
    var text = "", marks: [SkyMark] = []
    for piece in found {
      switch piece {
      case .text(let words): text += words
      case .mark(let mark): marks.append(mark)
      }
    }
    return (text, marks)
  }

  func testMarkersAreTakenOutHoweverTheAnswerIsCut() {
    let answer = "Press [[sky:circle 500 250 40 | Save]]Save. [[sky:box 10 20 30 40]][[sky:arrow 1 2 3 4 | here]]"
      + "[[sky:step 2 9 9 | Then]][[sky:point 5,6]][[sky:label 7 8 | Note]] Done [x] [[ -f a ]]"
    let whole = read([answer])
    XCTAssertEqual(whole.text, "Press Save.  Done [x] [[ -f a ]]")
    XCTAssertEqual(whole.marks.map(\.label), ["Save", "", "here", "Then", "", "Note"])
    XCTAssertEqual(whole.marks[0].shape, .circle(CGPoint(x: 500, y: 250), radius: 40))
    let bytes = read(answer.map(String.init))
    XCTAssertEqual(bytes.text, whole.text)
    XCTAssertEqual(bytes.marks, whole.marks)
  }

  func testBadMarkersAreNeitherShownNorDrawn() {
    for bad in [
      "[[sky:]]", "[[sky:dance 1 2]]", "[[sky:point 1]]", "[[sky:point a b]]", "[[sky:point nan 2]]", "[[sky:label 1 2]]",
      "[[sky:circle 1 2 3 4 5]]",
    ] {
      let result = read(["A \(bad) B"])
      XCTAssertEqual(result.text, "A  B", bad)
      XCTAssertEqual(result.marks, [], bad)
    }
    XCTAssertEqual(read(["End [[sky:point 1 2"]).text, "End ")
    XCTAssertEqual(read(["Half [[sk"]).text, "Half [[sk")
    XCTAssertEqual(read(["[[sky:point 1\nNext"]).text, "\nNext")
    let long = read(["[[sky:" + String(repeating: "x", count: 400)])
    XCTAssertEqual(long.text.count, 400 - SkyMarkParser.limit)
    XCTAssertEqual(read([String(repeating: "[[sky:point 1 2]]", count: 40)]).marks.count, SkyMarkParser.most)
  }

  func testEverythingIsKeptInsideTheWindow() {
    let mark = read(["[[sky:box 900 -50 5000 100 | \(String(repeating: "a", count: 90))]]"]).marks[0]
    XCTAssertEqual(mark.shape, .box(CGRect(x: 900, y: 0, width: 100, height: 100)))
    XCTAssertEqual(mark.label.count, SkyMark.longest)
    let size = CGSize(width: 800, height: 400)
    XCTAssertEqual(SkyMap.point(CGPoint(x: 500, y: 250), in: size), CGPoint(x: 400, y: 100))
    XCTAssertEqual(SkyMap.point(CGPoint(x: -5, y: 9000), in: size), CGPoint(x: 0, y: 400))
    XCTAssertEqual(SkyMap.radius(1000, in: size), 200)
    XCTAssertEqual(SkyMap.radius(0, in: size), 14)
    // A window on a second display to the left of the main one, whose height is 1000.
    let window = CGRect(x: -800, y: 100, width: 800, height: 400)
    XCTAssertEqual(SkyMap.appKit(window, primaryHeight: 1000), CGRect(x: -800, y: 500, width: 800, height: 400))
    XCTAssertEqual(SkyMap.screen(CGPoint(x: 400, y: 100), window: window, primaryHeight: 1000), CGPoint(x: -400, y: 800))
    let boxed = SkyMark(shape: .box(CGRect(x: 100, y: 100, width: 100, height: 100)))
    XCTAssertEqual(SkyMap.tip(boxed, in: size), CGPoint(x: 160, y: 80))
    XCTAssertEqual(SkyMap.flight(from: .zero, to: CGPoint(x: 100, y: 0), t: 0), .zero)
    XCTAssertEqual(SkyMap.flight(from: .zero, to: CGPoint(x: 100, y: 0), t: 2), CGPoint(x: 100, y: 0))
  }

  func testSentencesComeAsSoonAsTheyAreWhole() {
    var sentences = SkySentences()
    let mark = SkyMark(shape: .point(.zero))
    XCTAssertEqual(sentences.add(.text("It costs 3.")), [])
    XCTAssertEqual(sentences.add(.text("5 MB, e.g. a photo")), [])
    XCTAssertEqual(sentences.add(.text(". ")).map(\.text), ["It costs 3.5 MB, e.g. a photo."])
    _ = sentences.add(.mark(mark))
    XCTAssertEqual(sentences.add(.text("**Press** `Save`!\n1. Then")), [.init(text: "Press Save!", marks: [mark])])
    XCTAssertEqual(sentences.add(.text(" [quit](https://a.example). 好。")).map(\.text), ["1. Then quit.", "好。"])
    XCTAssertEqual(sentences.finish(), [])
    _ = sentences.add(.mark(mark))
    XCTAssertEqual(sentences.finish(), [.init(text: "", marks: [mark])])
    XCTAssertEqual(SkySentences.spoken("- ---"), "")
  }

  func testTheSiriVoiceInYourLanguageComesFirst() {
    func voice(_ id: String, _ language: String, _ quality: Int) -> SkyVoiceInfo {
      SkyVoiceInfo(id: id, language: language, quality: quality, name: id)
    }
    let siri = voice("com.apple.siri.natural.Arthur", "en-GB", 2)
    let other = voice("com.apple.siri.natural.en-US-F", "en-US", 2)
    let premium = voice("com.apple.voice.premium.en-GB.Kate", "en-GB", 3)
    let french = voice("com.apple.voice.enhanced.fr-FR.Thomas", "fr-FR", 2)
    let bells = voice("com.apple.speech.synthesis.voice.Bells", "de-DE", 1)
    let all = [premium, other, siri, french, bells]
    XCTAssertEqual(SkyVoiceInfo.best(all, language: "en-GB"), siri)
    XCTAssertEqual(SkyVoiceInfo.best(all, language: "en-US"), other)
    XCTAssertEqual(SkyVoiceInfo.best([premium, french], language: "en-AU"), premium)
    XCTAssertNil(SkyVoiceInfo.best(all, language: "de-DE"))
    XCTAssertEqual(SkyVoiceInfo.offered(all, language: "en-GB").count, 3)
    XCTAssertLessThan(SkySynth.rate(1), SkySynth.rate(1.5))
  }

  func testTheCharacterShowsWhatIsHappening() {
    func mood(_ activity: SkyActivity, flying: Bool = false, marks: Bool = false) -> SkyMood? {
      SkyMood.of(activity, flying: flying, marks: marks)
    }
    XCTAssertNil(mood(.init()))
    XCTAssertEqual(mood(.init(listening: true, asking: true, speaking: true), flying: true), .listening)
    XCTAssertEqual(mood(.init(asking: true)), .thinking)
    XCTAssertEqual(mood(.init(asking: true, speaking: true)), .speaking)
    XCTAssertEqual(mood(.init(speaking: true), flying: true), .pointing)
    XCTAssertEqual(mood(.init(), marks: true), .pointing)
  }

  func testTapAndHoldAreToldApart() {
    var hold = SkyHold()
    XCTAssertEqual(hold.press(open: false), .open)
    XCTAssertEqual(hold.press(open: false), .none)
    XCTAssertEqual(hold.release(), .none)
    XCTAssertEqual(hold.press(open: true), .open)
    XCTAssertEqual(hold.release(), .close)
    XCTAssertEqual(hold.press(open: true), .open)
    XCTAssertEqual(hold.held(), .listen)
    XCTAssertEqual(hold.release(), .send)
    XCTAssertEqual(hold.held(), .none)
    XCTAssertEqual(hold.release(), .none)
  }

  // MARK: The controller, with a made-up answer

  @MainActor private final class Voice: SkySpeaker {
    var started: (Int) -> Void = { _ in }
    var ended: (Int) -> Void = { _ in }
    var said: [(id: Int, text: String)] = []
    var stops = 0
    func say(_ text: String, id: Int, voice: String, speed: Double) { said.append((id, text)) }
    func stop() { stops += 1 }
  }
  @MainActor private final class Stage: SkyStaging {
    var drawn: [SkyMark] = []
    var last = SkyActivity()
    var place: SkyPlace?
    func aim(_ place: SkyPlace?) { self.place = place }
    func update(_ activity: SkyActivity) { last = activity }
    func show(_ marks: [SkyMark], drawing: Bool, character: Bool) { drawn += marks }
    func clear() { drawn = [] }
  }

  @MainActor private final class Ears: SkyHearing {
    var started = false
    func refusal() -> String? { nil }
    func start() throws { started = true }
    func finish() async throws -> String { "What is this?" }
    func cancel() { started = false }
  }

  @MainActor func testAHeldQuestionIsSentOnRelease() async throws {
    let name = "sky-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    let ears = Ears()
    // No stand-in agent: the question stays in the field, which shows that it arrived.
    let sky = SkyHigh(defaults: defaults, agent: { _ in nil }, look: { target, _ in SkyScreen(app: target.name) }, ears: ears)
    sky.consented = true
    sky.target = SkyTarget(name: "Builder", bundle: "org.example.builder")
    _ = sky.holdForTest()
    sky.listen()
    XCTAssertTrue(sky.listening && ears.started)
    sky.released()
    let end = Date().addingTimeInterval(5)
    while sky.listening, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(sky.draft, "What is this?")
    XCTAssertEqual(sky.problem, .notInstalled)
  }

  @MainActor func testAnAnswerIsStrippedSpokenAndDrawnInStep() async throws {
    let name = "sky-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    // A stand-in that streams a marker cut in two.
    let script = """
      n=0
      while IFS= read -r line; do
        if [ $n = 0 ]; then
          echo '{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"usage"}'
        else
          for part in 'First. [[sky:cir' 'cle 1 2 3]]Press Save. ' 'Done'; do
            printf '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"%s"}}}\\n' "$part"
          done
          echo '{"type":"result","subtype":"success","is_error":false,"result":""}'
        fi
        n=1
      done
      """
    let voice = Voice(), stage = Stage()
    let place = SkyPlace(window: 1, pid: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    let sky = SkyHigh(
      defaults: defaults, agent: { _ in ("/bin/sh", ["-c", script]) },
      look: { target, _ in SkyScreen(app: target.name, picture: Data([1]), place: place) }, speaker: voice, stage: stage)
    sky.consented = true
    sky.target = SkyTarget(name: "Builder", bundle: "org.example.builder")
    sky.draft = "How?"
    sky.ask()
    let end = Date().addingTimeInterval(10)
    while sky.isRunning, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(sky.turns.last?.answer, "First. Press Save. Done")
    XCTAssertEqual(voice.said.map(\.text), ["First.", "Press Save.", "Done"])
    XCTAssertEqual(stage.place, place)
    XCTAssertTrue(sky.speaking && stage.last.speaking)
    XCTAssertEqual(stage.drawn, [], "waits for its sentence")
    voice.started(voice.said[1].id)
    XCTAssertEqual(stage.drawn.count, 1)
    // Escape stops the voice and the drawings, and leaves the panel's conversation.
    let stops = voice.stops
    sky.escape()
    XCTAssertGreaterThan(voice.stops, stops)
    XCTAssertFalse(sky.speaking)
    XCTAssertEqual(stage.drawn, [])
    XCTAssertEqual(sky.turns.count, 1)
    voice.started(voice.said[2].id)
    XCTAssertEqual(stage.drawn, [])
    sky.close()
  }

  // MARK: Drawing, offscreen over a made-up window

  /// `SKY_SHOTS=folder swift test --filter testDrawStage`
  @MainActor func testDrawStage() throws {
    guard let folder = ProcessInfo.processInfo.environment["SKY_SHOTS"] else { throw XCTSkip("Set SKY_SHOTS to a folder.") }
    _ = NSApplication.shared
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    func save(_ view: some View, _ name: String) throws {
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }
    let answer = "[[sky:circle 905 75 45 | Run]][[sky:box 30 180 220 330 | Your files]][[sky:step 1 480 330 | Fix this line]]"
      + "[[sky:arrow 700 620 560 790 | Error]][[sky:point 990 990 | Corner]][[sky:label 500 75 | Search here]]"
    let marks = read([answer]).marks.enumerated().map { SkyStageModel.Shown(id: $0.offset, mark: $0.element, at: .distantPast) }
    for dark in [false, true] {
      let window = ZStack(alignment: .topLeading) {
        Color(white: dark ? 0.14 : 0.96)
        Color(white: dark ? 0.2 : 0.9).frame(height: 76)
        Color(white: dark ? 0.18 : 0.92).frame(width: 220).padding(.top, 76)
        ForEach(0..<9) { row in
          RoundedRectangle(cornerRadius: 3).fill(.gray.opacity(0.35))
            .frame(width: CGFloat(200 + (row * 73) % 300), height: 9).offset(x: 260, y: CGFloat(120 + row * 40))
        }
        SkyMarksView(marks: marks)
      }.frame(width: 800, height: 520)
      try save(window, "marks-\(dark ? "dark" : "light")")
    }
    try save(
      HStack(spacing: 0) {
        ForEach(SkyMood.allCases, id: \.self) { mood in
          VStack {
            SkyOrbView(mood: mood, aiming: mood == .pointing, time: 1.3)
            SkyOrbView(mood: mood, aiming: mood == .speaking, still: true)
            Text(mood.rawValue).font(.caption)
          }
        }
      }.padding(10).background(Color(white: 0.55)), "orb")
    // The settings, hosted offscreen. A problem is given so that Claude Code isn't asked anything.
    let name = "sky-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let sky = SkyHigh(defaults: defaults, agent: { _ in nil }, look: { target, _ in SkyScreen(app: target.name) })
    let host = NSHostingView(rootView: SkyHighPage(sky: sky, problem: .offline))
    let window = NSWindow(
      contentRect: CGRect(x: -4000, y: -4000, width: 700, height: 1100), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      .write(to: URL(fileURLWithPath: folder).appending(path: "page.png"))

    try save(
      SkyOrbView(mood: .pointing, aiming: true, time: 1).scaleEffect(4).frame(width: 420, height: 420)
        .background(Color.white), "orb-large")
  }
}
