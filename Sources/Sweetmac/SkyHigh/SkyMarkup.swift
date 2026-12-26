import Foundation

/// Something to draw on the window. Positions run from 0 to 1000 across the picture and from 0 to 1000 down it.
struct SkyMark: Equatable {
  enum Shape: Equatable {
    case point(CGPoint)
    case circle(CGPoint, radius: CGFloat)
    case box(CGRect)
    case arrow(from: CGPoint, to: CGPoint)
    case label(CGPoint)
    case step(Int, CGPoint)
  }
  var shape: Shape
  var label = ""

  /// Where the character goes to show it.
  var spot: CGPoint {
    switch shape {
    case .point(let at), .label(let at), .circle(let at, _), .step(_, let at): at
    case .box(let box): CGPoint(x: box.midX, y: box.midY)
    case .arrow(_, let to): to
    }
  }

  static let longest = 40

  /// What stands between `[[sky:` and `]]`, or nil when it makes no sense.
  static func read(_ body: String) -> SkyMark? {
    let parts = body.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
    var words = parts.first?.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) ?? []
    guard !words.isEmpty else { return nil }
    let verb = words.removeFirst().lowercased()
    let numbers = words.compactMap(Double.init).filter(\.isFinite)
    guard numbers.count == words.count else { return nil }
    let text = parts.count > 1 ? String(parts[1]) : ""
    let label = String(
      text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init)
    ).trimmingCharacters(in: .whitespaces)
    func inside(_ n: Double) -> CGFloat { CGFloat(min(max(n, 0), 1000)) }
    func point(_ i: Int) -> CGPoint { CGPoint(x: inside(numbers[i]), y: inside(numbers[i + 1])) }
    let shape: Shape
    switch (verb, numbers.count) {
    case ("point", 2): shape = .point(point(0))
    case ("circle", 2): shape = .circle(point(0), radius: 40)
    case ("circle", 3): shape = .circle(point(0), radius: inside(numbers[2]))
    case ("box", 4):
      let at = point(0)
      let width = min(inside(numbers[2]), 1000 - at.x), height = min(inside(numbers[3]), 1000 - at.y)
      shape = .box(CGRect(x: at.x, y: at.y, width: width, height: height))
    case ("arrow", 4): shape = .arrow(from: point(0), to: point(2))
    case ("label", 2):
      guard !label.isEmpty else { return nil }
      shape = .label(point(0))
    case ("step", 3): shape = .step(Int(min(max(numbers[0], 1), 99)), point(1))
    default: return nil
    }
    return SkyMark(shape: shape, label: String(label.prefix(longest)))
  }
}

/// A piece of an answer: words to show and say, or something to draw.
enum SkyPiece: Equatable {
  case text(String)
  case mark(SkyMark)
}

/// Takes the drawing markers out of an answer while it arrives, however it is cut into pieces. A marker that
/// makes no sense or never closes is dropped, so it is neither shown nor read aloud.
struct SkyMarkParser {
  static let open = "[[sky:"
  /// No real marker is longer, so anything after this is words again.
  static let limit = 160
  /// The most one answer may draw.
  static let most = 16

  private var held = ""
  private var count = 0

  mutating func add(_ more: String) -> [SkyPiece] {
    held += more
    return take(last: false)
  }

  /// The end of the answer.
  mutating func finish() -> [SkyPiece] {
    let rest = take(last: true)
    held = ""
    return rest
  }

  private mutating func take(last: Bool) -> [SkyPiece] {
    var pieces: [SkyPiece] = []
    func words(_ text: Substring) {
      if !text.isEmpty { pieces.append(.text(String(text))) }
    }
    while !held.isEmpty {
      guard let start = held.range(of: Self.open) else {
        // The end may be the beginning of a marker.
        var keep = 0
        if !last {
          keep = (1..<Self.open.count).reversed().first { held.hasSuffix(Self.open.prefix($0)) } ?? 0
        }
        words(held.dropLast(keep))
        held = String(held.suffix(keep))
        break
      }
      words(held[..<start.lowerBound])
      held = String(held[start.lowerBound...])
      let body = held.dropFirst(Self.open.count)
      let close = body.range(of: "]]")
      let broken = body.firstIndex(of: "\n")
      if let close, broken.map({ $0 > close.lowerBound }) ?? true, body[..<close.lowerBound].count <= Self.limit {
        if count < Self.most, let mark = SkyMark.read(String(body[..<close.lowerBound])) {
          count += 1
          pieces.append(.mark(mark))
        }
        held = String(body[close.upperBound...])
      } else if let broken, body[..<broken].count <= Self.limit {
        held = String(body[broken...])
      } else if body.count > Self.limit {
        held = String(body.dropFirst(Self.limit))
      } else {
        if last { held = "" }
        break
      }
    }
    return pieces
  }
}
