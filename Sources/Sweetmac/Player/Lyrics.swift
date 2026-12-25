import Foundation

struct LyricWord: Equatable {
  var start: Double
  var text: String
}

struct LyricLine: Equatable {
  /// Nil when nobody has said when it is sung.
  var start: Double?
  var text: String
  /// Empty unless each word has its own time.
  var words: [LyricWord] = []
}

struct Lyrics: Equatable {
  enum Origin: Equatable { case music, online }
  var lines: [LyricLine] = []
  var origin = Origin.music

  var timed: Bool { lines.contains { $0.start != nil } }
  var isEmpty: Bool { lines.isEmpty }

  /// Plain words, or the common timed form: `[01:23.45] A line`, with `<01:23.90>` before words
  /// that have times of their own.
  static func read(_ text: String, origin: Origin = .music) -> Lyrics {
    let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
    var timed: [LyricLine] = [], plain: [LyricLine] = []
    for row in rows {
      var rest = Substring(row.trimmingCharacters(in: .whitespaces)), starts: [Double] = []
      // A repeated line can carry several times.
      while rest.first == "[", let end = rest.firstIndex(of: "]"), let time = seconds(rest[rest.index(after: rest.startIndex)..<end]) {
        starts.append(time)
        rest = rest[rest.index(after: end)...]
      }
      if starts.isEmpty {
        plain.append(LyricLine(text: String(rest)))
        continue
      }
      let words = words(rest)
      let line = words.isEmpty ? rest.trimmingCharacters(in: .whitespaces) : words.map(\.text).joined(separator: " ")
      timed += starts.map { LyricLine(start: $0, text: line, words: starts.count == 1 ? words : []) }
    }
    if !timed.isEmpty { return Lyrics(lines: timed.sorted { $0.start! < $1.start! }, origin: origin) }
    while plain.first?.text.isEmpty == true { plain.removeFirst() }
    while plain.last?.text.isEmpty == true { plain.removeLast() }
    return Lyrics(lines: plain, origin: origin)
  }

  /// `1:23.45` as seconds. Nil for anything else, such as `[ar:Someone]` or `[Chorus]`.
  static func seconds(_ text: some StringProtocol) -> Double? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    var total = 0.0
    for part in parts {
      guard let value = Double(part), value >= 0 else { return nil }
      total = total * 60 + value
    }
    return total
  }

  private static func words(_ text: Substring) -> [LyricWord] {
    guard text.contains("<") else { return [] }
    return text.split(separator: "<").compactMap { piece in
      guard let end = piece.firstIndex(of: ">"), let start = seconds(piece[..<end]) else { return nil }
      let word = piece[piece.index(after: end)...].trimmingCharacters(in: .whitespaces)
      return word.isEmpty ? nil : LyricWord(start: start, text: word)
    }
  }

  /// The line being sung, and how many of its words have begun.
  struct Place: Equatable {
    var line: Int?
    var words = 0
  }

  func place(at time: Double) -> Place {
    guard let line = lines.lastIndex(where: { $0.start.map { $0 <= time } ?? false }) else { return Place() }
    return Place(line: line, words: lines[line].words.prefix { $0.start <= time }.count)
  }

  /// When the place next changes, so a view can sleep until then rather than keep checking.
  func next(after time: Double) -> Double? {
    let words = place(at: time).line.flatMap { index in lines[index].words.first { $0.start > time }?.start }
    let line = lines.first { ($0.start ?? 0) > time }?.start
    return [words, line].compactMap { $0 }.min()
  }
}

/// LRCLIB, a free collection of timed lyrics. Used only when switched on: asking for a song
/// tells it the song's title, artist and length.
enum LyricsService {
  static func address(title: String, artist: String, length: Double) -> URL? {
    var parts = URLComponents(string: "https://lrclib.net/api/get")
    parts?.queryItems = [
      URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist),
    ]
    if length > 0 { parts?.queryItems?.append(URLQueryItem(name: "duration", value: "\(Int(length.rounded()))")) }
    // A plus sign would be read as a space.
    let encodedQuery = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    parts?.percentEncodedQuery = encodedQuery
    return parts?.url
  }

  private struct Reply: Decodable {
    var syncedLyrics: String?
    var plainLyrics: String?
  }

  static func parse(_ data: Data) -> Lyrics? {
    guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
      let text = [reply.syncedLyrics, reply.plainLyrics].compactMap({ $0 }).first(where: { !$0.isEmpty })
    else { return nil }
    return Lyrics.read(text, origin: .online)
  }

  static func find(title: String, artist: String, length: Double) async -> Lyrics? {
    guard !title.isEmpty, !artist.isEmpty, let url = address(title: title, artist: artist, length: length) else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 10)
    request.httpShouldHandleCookies = false
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return parse(data)
  }
}
