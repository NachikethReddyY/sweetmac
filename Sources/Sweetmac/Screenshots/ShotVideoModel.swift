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

struct ShotVideoEdit: Equatable {
  var start = 0.0
  var end: Double
  var zooms: [ShotVideoZoom] = []
  var showsClicks = true
  var showsShortcuts = true
  var showsCamera = true
  var mirrorsCamera = true
  var corner = ShotVideoCorner.bottomRight
  var cameraSize = 0.26
  var muted = false

  /// The visible part of the picture, as fractions from the top left.
  func viewport(at time: Double) -> CGRect {
    guard let zoom = zooms.last(where: { time >= $0.start && time <= $0.end }) else {
      return CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    let ramp = max(0.01, min(ShotVideoZoom.ramp, (zoom.end - zoom.start) / 2))
    let amount = ShotVideoZoom.ease(min(time - zoom.start, zoom.end - time) / ramp)
    let side = 1 / (1 + (max(1, zoom.scale) - 1) * amount)
    let center = zoom.center(at: time)
    return CGRect(
      x: min(1 - side, max(0, center.x - side / 2)),
      y: min(1 - side, max(0, center.y - side / 2)), width: side, height: side)
  }
}

enum ShotVideoError: LocalizedError {
  case message(String)
  var errorDescription: String? {
    switch self { case .message(let text): return text }
  }
}
