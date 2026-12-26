import AVFoundation

/// Cuts an answer into sentences as it arrives, each with the drawings that belong to it.
struct SkySentences {
  struct Sentence: Equatable {
    var text: String
    var marks: [SkyMark] = []
  }

  private var rest = ""
  private var marks: [SkyMark] = []
  private static let shortened = ["e.g.", "i.e.", "etc.", "vs.", "mr.", "mrs.", "dr.", "no.", "approx."]

  mutating func add(_ piece: SkyPiece) -> [Sentence] {
    switch piece {
    case .mark(let mark):
      marks.append(mark)
      return []
    case .text(let text):
      rest += text
      var found: [Sentence] = []
      while let end = Self.end(in: rest) {
        let line = String(rest[..<end])
        rest = String(rest[end...])
        if let sentence = take(line) { found.append(sentence) }
      }
      return found
    }
  }

  mutating func finish() -> [Sentence] {
    let line = rest
    rest = ""
    if let sentence = take(line) { return [sentence] }
    // Drawings with no words left to go with them.
    defer { marks = [] }
    return marks.isEmpty ? [] : [Sentence(text: "", marks: marks)]
  }

  private mutating func take(_ line: String) -> Sentence? {
    let text = Self.spoken(line)
    guard !text.isEmpty else { return nil }
    defer { marks = [] }
    return Sentence(text: text, marks: marks)
  }

  /// Just past the first full sentence. A full stop counts once something follows it, since "3." may become "3.5".
  static func end(in text: String) -> String.Index? {
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index], next = text.index(after: index)
      if character == "\n" || "。！？".contains(character) { return next }
      if ".!?…".contains(character), next < text.endIndex, text[next].isWhitespace {
        let before = text[..<next]
        let word = before.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        let start = before.trimmingCharacters(in: .whitespaces)
        // Neither a shortened word nor the number of a list item ends a sentence.
        if !shortened.contains(word), !(start.dropLast().allSatisfy(\.isNumber) && start.count < 4) { return next }
      }
      index = next
    }
    return nil
  }

  /// Without the Markdown, which would be read out.
  static func spoken(_ line: String) -> String {
    var text = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
    text = text.replacingOccurrences(of: #"https?://\S+"#, with: "link", options: .regularExpression)
    text = text.replacingOccurrences(of: #"^\s*([-*•#>]+\s+)"#, with: "", options: .regularExpression)
    text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    text = text.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    return text.contains { $0.isLetter || $0.isNumber } ? text : ""
  }
}

/// A voice this Mac has, as far as choosing one goes.
struct SkyVoiceInfo: Equatable, Identifiable {
  var id: String
  var language: String
  /// 1 default, 2 enhanced, 3 premium.
  var quality: Int
  var name: String

  var isSiri: Bool { id.hasPrefix("com.apple.siri.natural.") }
  var title: String {
    let place = Locale.current.localizedString(forIdentifier: language) ?? language
    return "\(isSiri ? "Siri " : "")\(name) — \(place)"
  }

  static func installed() -> [SkyVoiceInfo] {
    AVSpeechSynthesisVoice.speechVoices().map {
      SkyVoiceInfo(id: $0.identifier, language: $0.language, quality: $0.quality.rawValue, name: $0.name)
    }
  }

  private static func base(_ language: String) -> String { String(language.prefix { $0 != "-" && $0 != "_" }) }

  /// The Siri voice in your language, else the best one there is in it.
  static func best(_ voices: [SkyVoiceInfo], language: String) -> SkyVoiceInfo? {
    func rank(_ voice: SkyVoiceInfo) -> (Int, Int, Int) {
      (voice.isSiri ? 1 : 0, voice.language == language ? 1 : 0, voice.quality)
    }
    // Novelty voices, such as Bells, are never picked.
    return voices.filter { base($0.language) == base(language) && !$0.id.contains(".synthesis.") && !$0.id.contains("eloquence") }
      .max { rank($0) == rank($1) ? $0.id > $1.id : rank($0) < rank($1) }
  }

  /// For the picker: your language, without the novelties.
  static func offered(_ voices: [SkyVoiceInfo], language: String) -> [SkyVoiceInfo] {
    voices.filter { base($0.language) == base(language) && !$0.id.contains(".synthesis.") && !$0.id.contains("eloquence") }
      .sorted { ($0.isSiri ? 0 : 1, -$0.quality, $0.language, $0.name) < ($1.isSiri ? 0 : 1, -$1.quality, $1.language, $1.name) }
  }
}

/// Says sentences in order.
@MainActor protocol SkySpeaker: AnyObject {
  /// A sentence has started, or is over.
  var started: (Int) -> Void { get set }
  var ended: (Int) -> Void { get set }
  func say(_ text: String, id: Int, voice: String, speed: Double)
  func stop()
}

@MainActor final class SkySynth: NSObject, SkySpeaker, AVSpeechSynthesizerDelegate {
  var started: (Int) -> Void = { _ in }
  var ended: (Int) -> Void = { _ in }
  private var synthesizer: AVSpeechSynthesizer?
  private var ids: [ObjectIdentifier: Int] = [:]

  func say(_ text: String, id: Int, voice: String, speed: Double) {
    let synthesizer = synthesizer ?? AVSpeechSynthesizer()
    synthesizer.delegate = self
    self.synthesizer = synthesizer
    let utterance = AVSpeechUtterance(string: text)
    let chosen = voice.isEmpty
      ? SkyVoiceInfo.best(SkyVoiceInfo.installed(), language: AVSpeechSynthesisVoice.currentLanguageCode())?.id : voice
    utterance.voice = chosen.flatMap(AVSpeechSynthesisVoice.init(identifier:))
    utterance.rate = Self.rate(speed)
    ids[ObjectIdentifier(utterance)] = id
    synthesizer.speak(utterance)
  }

  /// The system's scale is steep: a small step is a big change.
  nonisolated static func rate(_ speed: Double) -> Float {
    AVSpeechUtteranceDefaultSpeechRate + Float(min(max(speed, 0.5), 2) - 1) * 0.16
  }

  func stop() {
    ids = [:]
    synthesizer?.stopSpeaking(at: .immediate)
    // A stopped synthesizer can hold on to what was queued, so the next answer gets a new one.
    synthesizer?.delegate = nil
    synthesizer = nil
  }

  nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    report(utterance, done: false)
  }
  nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    report(utterance, done: true)
  }
  nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    report(utterance, done: true)
  }

  private nonisolated func report(_ utterance: AVSpeechUtterance, done: Bool) {
    let key = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard let id = self.ids[key] else { return }
      if done {
        self.ids[key] = nil
        self.ended(id)
      } else {
        self.started(id)
      }
    }
  }
}
