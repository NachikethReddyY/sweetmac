import AppKit
import AVFoundation

// MARK: - Recorded events

/// Positions are fractions of the captured picture, measured from its top left corner.
struct ShotVideoClick: Codable, Equatable {
  var time: Double
  var x: Double
  var y: Double
}

struct ShotVideoShortcut: Codable, Equatable {
  var time: Double
  var label: String
}

enum ShotVideoCorner: String, Codable, CaseIterable, Identifiable {
  case topLeft = "Top Left"
  case topRight = "Top Right"
  case bottomLeft = "Bottom Left"
  case bottomRight = "Bottom Right"
  var id: Self { self }
  var isLeft: Bool { self == .topLeft || self == .bottomLeft }
  var isTop: Bool { self == .topLeft || self == .topRight }
}

/// What happened during a recording. It travels inside the movie, so moving the file keeps it.
struct ShotVideoTimeline: Codable, Equatable {
  var clicks: [ShotVideoClick] = []
  var shortcuts: [ShotVideoShortcut] = []
  var corner = ShotVideoCorner.bottomRight
  var showsClicks = true
  var smartZooms = true
  var frameRate = 30
  /// Pointer positions as time, x, y triples. Present only when the system pointer was left out of
  /// the picture, so older recordings, which have it baked in, never get a second one.
  var cursor: [Double]?
  /// Width of the captured area in points, which gives the pointer its natural size.
  var pointWidth: Double?

  mutating func addCursor(time: Double, x: Double, y: Double) {
    func short(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
    var samples = cursor ?? []
    // A still pointer keeps only the start and end of its rest.
    let count = samples.count
    if count >= 6, samples[count - 2] == short(x), samples[count - 1] == short(y),
      samples[count - 5] == short(x), samples[count - 4] == short(y)
    {
      samples[count - 3] = short(time)
    } else {
      samples += [short(time), short(x), short(y)]
    }
    cursor = samples
  }

  private static let identifier = AVMetadataIdentifier(
    rawValue: "mdta/com.nachikethreddyy.sweetmac.recording")

  /// Rewrites only the movie header, so this is quick for long recordings too.
  func embed(in url: URL) throws {
    let item = AVMutableMetadataItem()
    item.identifier = Self.identifier
    item.dataType = kCMMetadataBaseDataType_UTF8 as String
    item.value = String(decoding: try JSONEncoder().encode(self), as: UTF8.self) as NSString
    let movie = AVMutableMovie(url: url, options: nil)
    movie.metadata = [item]
    try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
  }

  static func read(from asset: AVAsset) async -> ShotVideoTimeline? {
    guard let items = try? await asset.load(.metadata),
      let item = AVMetadataItem.metadataItems(
        from: items, filteredByIdentifier: identifier).first,
      let text = try? await item.load(.stringValue)
    else { return nil }
    return try? JSONDecoder().decode(Self.self, from: Data(text.utf8))
  }
}

enum ShotVideoKeys {
  private static let named: [UInt16: String] = [
    36: "↩", 76: "⌤", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 53: "⎋", 123: "←", 124: "→",
    125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
  ]

  /// Returns a label only for ⌘ and ⌃ shortcuts. Everything else could be typed text, including
  /// ⌥ combinations that enter accented characters, and must never be kept.
  static func label(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, characters: String?)
    -> String?
  {
    guard !flags.isDisjoint(with: [.command, .control]) else { return nil }
    let key: String
    if let name = named[keyCode] {
      key = name
    } else if let scalar = characters?.unicodeScalars.first, characters?.count == 1 {
      let value = Int(scalar.value)
      if (NSF1FunctionKey...NSF35FunctionKey).contains(value) {
        key = "F\(value - NSF1FunctionKey + 1)"
      } else if scalar.properties.generalCategory == .control || (0xE000...0xF8FF).contains(value) {
        return nil
      } else {
        key = String(scalar).uppercased()
      }
    } else {
      return nil
    }
    return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
      + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
  }
}

// MARK: - Edit

struct ShotVideoZoom: Identifiable, Equatable {
  static let ramp = 0.6
  var id = UUID()
  var start: Double
  var end: Double
  var scale = 1.8
  /// The view glides from one point to the next, arriving at each point's time.
  var focus: [ShotVideoClick]
  func center(at time: Double) -> CGPoint {
    guard let first = focus.first else { return CGPoint(x: 0.5, y: 0.5) }
    return focus.dropFirst().reduce(CGPoint(x: first.x, y: first.y)) { point, next in
      let amount = Self.ease((time - next.time + Self.ramp) / Self.ramp)
      return CGPoint(
        x: point.x + (next.x - point.x) * amount, y: point.y + (next.y - point.y) * amount)
    }
  }

  static func ease(_ value: Double) -> Double {
    let x = min(1, max(0, value))
    return x * x * (3 - 2 * x)
  }

  /// Clicks close together share one zoom that follows them.
  static func smart(_ clicks: [ShotVideoClick], duration: Double) -> [ShotVideoZoom] {
    var groups: [[ShotVideoClick]] = []
    for click in clicks.sorted(by: { $0.time < $1.time }) where click.time <= duration {
      if let last = groups.last?.last, click.time - last.time <= 3 {
        groups[groups.count - 1].append(click)
      } else {
        groups.append([click])
      }
    }
    return groups.compactMap { group in
      let start = max(0, group[0].time - 0.8)
      let end = min(duration, group[group.count - 1].time + 1.8)
      return end - start < 0.5 ? nil : ShotVideoZoom(start: start, end: end, focus: group)
    }
  }
}

/// A kept stretch of the recording, in the recording's own time.
struct ShotVideoClip: Identifiable, Equatable {
  static let shortest = 0.2
  static let speeds = [0.5, 1, 1.5, 2, 4, 8]
  var id = UUID()
  var start: Double
  var end: Double
  var speed = 1.0
  var length: Double { (end - start) / speed }
}

struct ShotVideoEdit: Equatable {
  /// In order and never overlapping. Anything between two clips is cut out.
  var clips: [ShotVideoClip]
  var zooms: [ShotVideoZoom] = []
  var showsClicks = true
  var showsShortcuts = true
  var showsCamera = true
  var mirrorsCamera = true
  var corner = ShotVideoCorner.bottomRight
  var cameraSize = 0.26
  var muted = false
  /// A gradient id, a hex color or an image path. Nil is black.
  var background: String?
  /// Fractions of the picture's short side.
  var padding = 0.0
  var corners = 0.0
  var shadow = 0.6
  var ratio = ShotBackdrop.Ratio.auto
  var showsCursor = true
  var cursorSize = 1.5
  var cursorSmoothing = 0.5

  init(end: Double, zooms: [ShotVideoZoom] = []) {
    clips = [ShotVideoClip(start: 0, end: end)]
    self.zooms = zooms
  }

  var start: Double {
    get { clips.first?.start ?? 0 }
    set { if !clips.isEmpty { clips[0].start = newValue } }
  }
  var end: Double {
    get { clips.last?.end ?? 0 }
    set { if !clips.isEmpty { clips[clips.count - 1].end = newValue } }
  }
  /// How long the finished video is.
  var length: Double { clips.reduce(0) { $0 + $1.length } }

  func outputTime(_ source: Double) -> Double {
    var total = 0.0
    for clip in clips {
      if source < clip.end { return total + max(0, source - clip.start) / clip.speed }
      total += clip.length
    }
    return total
  }

  func sourceTime(_ output: Double) -> Double {
    var left = max(0, output)
    for clip in clips {
      if left < clip.length { return clip.start + left * clip.speed }
      left -= clip.length
    }
    return end
  }

  /// The finished picture's size and where the recording sits in it, measured from the top left.
  func layout(_ size: CGSize) -> (canvas: CGSize, card: CGRect) {
    let margin = padding * min(size.width, size.height)
    var canvas = CGSize(width: size.width + margin * 2, height: size.height + margin * 2)
    if let ratio = ratio.value {
      if canvas.width / canvas.height < ratio {
        canvas.width = canvas.height * ratio
      } else {
        canvas.height = canvas.width / ratio
      }
    }
    return (
      canvas,
      CGRect(
        x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
        width: size.width, height: size.height))
  }

  /// The visible part of the finished picture, as fractions from the top left. `card` is where the
  /// recording sits, since zoom points are fractions of the recording.
  func viewport(at time: Double, card: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> CGRect {
    guard let zoom = zooms.last(where: { time >= $0.start && time <= $0.end }) else {
      return CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    let ramp = max(0.01, min(ShotVideoZoom.ramp, (zoom.end - zoom.start) / 2))
    let amount = ShotVideoZoom.ease(min(time - zoom.start, zoom.end - time) / ramp)
    let side = 1 / (1 + (max(1, zoom.scale) - 1) * amount)
    let point = zoom.center(at: time)
    let center = CGPoint(
      x: card.minX + point.x * card.width, y: card.minY + point.y * card.height)
    return CGRect(
      x: min(1 - side, max(0, center.x - side / 2)),
      y: min(1 - side, max(0, center.y - side / 2)), width: side, height: side)
  }
}

// MARK: - Cursor

/// The recorded pointer, evenly resampled and smoothed.
struct ShotVideoCursorPath {
  static let step = 1.0 / 60
  private let first: Double
  private let points: [CGPoint]

  init(_ samples: [Double], clicks: [ShotVideoClick], smoothing: Double) {
    let count = samples.count / 3
    guard count > 0 else {
      first = 0
      points = []
      return
    }
    first = samples[0]
    let length = samples[(count - 1) * 3] - first
    var raw: [CGPoint] = []
    var index = 0
    for tick in 0...Int((max(0, length) / Self.step).rounded(.up)) {
      let time = first + Double(tick) * Self.step
      while index < count - 1, samples[(index + 1) * 3] <= time { index += 1 }
      var point = CGPoint(x: samples[index * 3 + 1], y: samples[index * 3 + 2])
      if index < count - 1 {
        let from = samples[index * 3]
        let to = samples[(index + 1) * 3]
        let amount = min(1, max(0, (time - from) / max(to - from, 1e-6)))
        point.x += (samples[index * 3 + 4] - point.x) * amount
        point.y += (samples[index * 3 + 5] - point.y) * amount
      }
      raw.append(point)
    }
    var smooth = raw
    if smoothing > 0 {
      // Run forward then backward, so the pointer never lags behind what it did.
      let keep = exp(-Self.step / (smoothing * 0.14))
      func pass(_ indices: [Int]) {
        var last = smooth[indices[0]]
        for i in indices {
          last.x = smooth[i].x + (last.x - smooth[i].x) * keep
          last.y = smooth[i].y + (last.y - smooth[i].y) * keep
          smooth[i] = last
        }
      }
      pass(Array(smooth.indices))
      pass(smooth.indices.reversed())
      // Clicks must land exactly where they happened.
      for click in clicks {
        let low = max(0, Int((click.time - first - 0.35) / Self.step))
        let high = min(smooth.count - 1, Int((click.time - first + 0.35) / Self.step))
        guard low <= high else { continue }
        for i in low...high {
          let distance = abs(first + Double(i) * Self.step - click.time)
          let weight = 1 - ShotVideoZoom.ease(distance / 0.35)
          smooth[i].x += (click.x - smooth[i].x) * weight
          smooth[i].y += (click.y - smooth[i].y) * weight
        }
      }
    }
    points = smooth
  }

  func position(at time: Double) -> CGPoint? {
    guard !points.isEmpty else { return nil }
    let value = min(Double(points.count - 1), max(0, (time - first) / Self.step))
    let index = Int(value)
    let next = points[min(points.count - 1, index + 1)]
    let amount = value - Double(index)
    return CGPoint(
      x: points[index].x + (next.x - points[index].x) * amount,
      y: points[index].y + (next.y - points[index].y) * amount)
  }
}

enum ShotVideoError: LocalizedError {
  case message(String)
  var errorDescription: String? {
    switch self { case .message(let text): return text }
  }
}
