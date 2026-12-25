import Foundation

/// Which letter goes to which app.
enum AppLetters {
  /// Letters chosen by hand come first, then each app keeps the one it had, then new ones are handed
  /// out in order. An empty choice means none.
  static func assign(_ apps: [(id: String, name: String)], chosen: [String: String], before: [String: String]) -> [String: String] {
    var result = chosen.filter { !$0.value.isEmpty }
    var taken = Set(result.values)
    let free = apps.filter { chosen[$0.id] == nil }
    for app in free {
      if let letter = before[app.id], taken.insert(letter).inserted { result[app.id] = letter }
    }
    for app in free where result[app.id] == nil {
      if let letter = letters(app.name).first(where: { !taken.contains($0) }) {
        result[app.id] = letter
        taken.insert(letter)
      }
    }
    return result
  }

  /// The first letter, those that start its other words, then the rest.
  static func letters(_ name: String) -> [String] {
    let name = AppName(name)
    let order = name.starts.map { name.text[$0] } + name.text
    var seen: Set<UInt8> = []
    return order.filter { (97...122).contains($0) && seen.insert($0).inserted }.map { String(UnicodeScalar($0)) }
  }

  /// Every app a letter could mean: the one it goes to, then others whose names start with it.
  static func group(
    _ letter: String, _ apps: [(id: String, name: String)], letters: [String: String], chosen: [String: String]
  ) -> [String] {
    let first = apps.filter { letters[$0.id] == letter }
    let rest = apps.filter { letters[$0.id] != letter && chosen[$0.id] == nil && AppName($0.name).text.first.map { String(UnicodeScalar($0)) } == letter }
    return (first + rest).map(\.id)
  }
}

/// A name ready for matching: small letters without accents or spaces, and where its words start.
struct AppName {
  let text: [UInt8]
  let starts: [Int]

  init(_ name: String) {
    var text: [UInt8] = [], starts: [Int] = []
    var last: Character = " "
    for character in name.folding(options: .diacriticInsensitive, locale: nil) {
      defer { last = character }
      guard character.isLetter || character.isNumber else { continue }
      let word = !(last.isLetter || last.isNumber) || (character.isUppercase && last.isLowercase)
        || (character.isNumber && !last.isNumber)
      if word { starts.append(text.count) }
      text += Array(character.lowercased().utf8)
    }
    self.text = text
    self.starts = starts
  }

  /// How well it fits, and over how much of the name. Lower is closer.
  func rank(_ query: [UInt8]) -> (rank: Int, span: Int)? {
    guard !query.isEmpty else { return nil }
    if text == query { return (0, 0) }
    if text.starts(with: query) { return (1, 0) }
    if starts.contains(where: { text[$0...].starts(with: query) }) { return (2, 0) }
    if query.count > 1, starts.map({ text[$0] }).starts(with: query) { return (3, 0) }
    guard query.count > 1 else { return nil }
    if query.count > 2, text.indices.contains(where: { text[$0...].starts(with: query) }) { return (4, 0) }
    // The letters in order, starting at a word: “tg” for Telegram.
    let spans = starts.compactMap { start -> Int? in
      guard text[start] == query[0] else { return nil }
      var at = start
      for byte in query.dropFirst() {
        guard let next = text[(at + 1)...].firstIndex(of: byte) else { return nil }
        at = next
      }
      return at - start
    }
    return spans.min().map { (5, $0) }
  }
}

/// Finds an app from a few letters, and remembers which one was meant.
struct AppSearch {
  struct App {
    let id: String
    let name: String
    let url: URL
    let key: AppName

    init(id: String, name: String, url: URL) {
      self.id = id
      self.name = name
      self.url = url
      key = AppName(name)
    }
  }

  static let limit = 8
  /// How soon a longer word counts as putting right the last one.
  static let correction = 6.0

  var apps: [App] = []
  var running: Set<String> = []
  private(set) var learned: [String: String]
  private var last: (query: String, id: String, at: Double)?

  init(learned: [String: String] = [:]) { self.learned = learned }

  /// Best first: what was meant last time, then the closest name, then apps that are open.
  func matches(_ query: String, strict: Bool = false) -> [String] {
    let bytes = Array(query.utf8)
    let meant = learned[query]
    return apps.compactMap { app -> (App, Int, Int, Int)? in
      let fit = app.key.rank(bytes)
      if app.id == meant { return (app, -1, 0, 0) }
      guard let fit, !strict || fit.rank < 4 else { return nil }
      return (app, fit.rank, running.contains(app.id) ? 0 : 1, fit.span)
    }
    .sorted { ($0.1, $0.2, $0.3, $0.0.name.count, $0.0.name) < ($1.1, $1.2, $1.3, $1.0.name.count, $1.0.name) }
    .prefix(Self.limit).map(\.0.id)
  }

  /// Learns when something other than the first match was picked, or when the app opened was the
  /// wrong one and a longer word followed straight away.
  mutating func chose(_ id: String, for query: String, top: Bool, at time: Double) {
    if let last, last.id != id, query.hasPrefix(last.query), time - last.at < Self.correction { learn(last.query, id) }
    if !top { learn(query, id) }
    last = (query, id, time)
  }

  private mutating func learn(_ query: String, _ id: String) {
    if learned.count >= 300, learned[query] == nil, let any = learned.keys.first { learned[any] = nil }
    learned[query] = id
  }

  mutating func forget() {
    learned = [:]
    last = nil
  }
}
