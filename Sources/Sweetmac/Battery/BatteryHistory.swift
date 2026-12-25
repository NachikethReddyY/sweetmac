import SwiftUI

struct BatterySample: Codable, Equatable {
  let time: Date
  let percent: Int
  let pluggedIn: Bool
}

/// The charge over the last day, kept in one small file.
struct BatteryHistory {
  static let day: TimeInterval = 24 * 3600
  static let gap: TimeInterval = 5 * 60
  private(set) var samples: [BatterySample]
  private let file: URL

  init(folder: URL = DockFiles.home.appendingPathComponent(".sweet/battery", isDirectory: true), now: Date = Date()) {
    file = folder.appendingPathComponent("history.json")
    samples = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([BatterySample].self, from: $0) } ?? []
    trim(now)
  }

  /// Keeps one every five minutes at most, and always the moment the cable goes in or out.
  /// Returns whether it was kept.
  @discardableResult mutating func add(_ reading: BatteryReading, now: Date = Date()) -> Bool {
    if let last = samples.last, last.pluggedIn == reading.pluggedIn, now >= last.time,
      now.timeIntervalSince(last.time) < Self.gap
    { return false }
    // The clock was set back: what was kept no longer lines up.
    samples.removeAll { $0.time > now }
    samples.append(BatterySample(time: now, percent: reading.percent, pluggedIn: reading.pluggedIn))
    trim(now)
    return true
  }

  func save() {
    try? FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? JSONEncoder().encode(samples).write(to: file, options: .atomic)
  }

  private mutating func trim(_ now: Date) { samples.removeAll { now.timeIntervalSince($0.time) > Self.day } }
}

/// The last day as a filled line, green where the Mac was plugged in.
struct BatteryGraph: View {
  let samples: [BatterySample]
  var now = Date()

  var body: some View {
    VStack(spacing: 4) {
      Canvas { context, size in
        for share in [0, 0.5, 1.0] {
          let y = 0.5 + (size.height - 1) * share
          context.stroke(
            Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
            with: .color(.primary.opacity(0.1)), lineWidth: 1)
        }
        let points = samples.map { sample in
          CGPoint(
            x: size.width * (1 - now.timeIntervalSince(sample.time) / BatteryHistory.day),
            y: size.height * (1 - Double(sample.percent) / 100))
        }
        for (index, (start, end)) in zip(points, points.dropFirst()).enumerated() {
          let color: Color = samples[index].pluggedIn ? .green : .secondary
          context.fill(
            Path {
              $0.move(to: CGPoint(x: start.x, y: size.height))
              $0.addLines([CGPoint(x: start.x, y: size.height), start, end, CGPoint(x: end.x, y: size.height)])
            }, with: .color(color.opacity(0.2)), style: FillStyle(antialiased: false))
          context.stroke(
            Path { $0.move(to: start); $0.addLine(to: end) }, with: .color(color),
            style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        }
      }.frame(height: 44)
      HStack {
        Text("24 hours ago")
        Spacer()
        Text("Now")
      }.font(.caption2).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Charge over the last day")
    .accessibilityValue(Self.summary(samples))
  }

  static func summary(_ samples: [BatterySample]) -> String {
    guard let low = samples.map(\.percent).min(), let high = samples.map(\.percent).max() else { return "Nothing yet" }
    return "Between \(low)% and \(high)%"
  }
}
