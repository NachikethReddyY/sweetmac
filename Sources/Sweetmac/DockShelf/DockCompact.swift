import SwiftUI

extension DockLayout {
  /// Below this height the dials and small print can't be read, so everything is drawn simpler.
  static let compactHeight: CGFloat = 56

  /// What a shelf shows: no player while nothing plays, no activities while nothing is under way.
  static func shown(_ widgets: [DockWidget], playing: Bool, active: Bool = false, cards: Bool = false) -> [DockWidget] {
    widgets.filter {
      ($0.kind != .music || playing) && ($0.kind != .activities || active) && ($0.kind != .stack || cards)
    }
  }

  /// The monitor's figures, kept with their kin. The network speeds follow as a group.
  static let figures: [[SystemMetric]] = [[.cpu, .gpu, .memory], [.battery, .disk, .temperature]]

  /// In the units the contents are drawn in, which the text's size on screen sets.
  static func rowWidth(hidden: Set<String>, zoom: CGFloat) -> CGFloat {
    let shows = { (metric: SystemMetric) in !hidden.contains(metric.rawValue) }
    let counts = figures.map { $0.filter(shows).count }.filter { $0 > 0 }
    let network = [SystemMetric.down, .up].contains(where: shows)
    let groups = counts.count + (network ? 1 : 0)
    let points =
      CGFloat(counts.reduce(0, +)) * StatRow.item + (network ? StatRow.network : 0)
      + CGFloat(max(0, groups - 1)) * StatRow.gap + 14
    return max(40, points / max(0.01, zoom))
  }
}

private struct ZoomKey: EnvironmentKey {
  static let defaultValue: CGFloat = 1
}

private struct CompactKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// How much the shelf's contents are scaled. Text divides by it, to keep its size on screen.
  var dockZoom: CGFloat {
    get { self[ZoomKey.self] }
    set { self[ZoomKey.self] = newValue }
  }

  var dockCompact: Bool {
    get { self[CompactKey.self] }
    set { self[CompactKey.self] = newValue }
  }
}

/// The monitor: each figure named above its value, with a bar for its share. Sizes are in points
/// on screen, so they stay readable however small the Dock is.
struct StatRow: View {
  static let item: CGFloat = 40
  static let network: CGFloat = 66
  /// A hairline and the room around it.
  static let gap: CGFloat = 11

  let hidden: Set<String>
  @Environment(\.dockZoom) private var zoom
  @ObservedObject private var history = DockHistory.shared

  private var readings: [SystemSampler.Reading] { history.readings }

  private func reading(_ metric: SystemMetric) -> SystemSampler.Reading? {
    hidden.contains(metric.rawValue) ? nil : readings.first { $0.metric == metric }
  }

  private func pt(_ size: CGFloat) -> CGFloat { size / max(0.01, zoom) }

  var body: some View {
    let groups = DockLayout.figures.map { $0.compactMap(reading) }.filter { !$0.isEmpty }
    let speeds = [reading(.down), reading(.up)].compactMap { $0 }
    HStack(spacing: 0) {
      ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
        if index > 0 { hairline }
        ForEach(group) { figure($0) }
      }
      if !speeds.isEmpty {
        if !groups.isEmpty { hairline }
        VStack(alignment: .leading, spacing: pt(1)) {
          ForEach(speeds) { speed in
            Text("\(speed.metric == .down ? "↓" : "↑") \(speed.value.replacingOccurrences(of: "/s", with: ""))")
          }
        }
        .font(.system(size: pt(11), weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .frame(width: pt(Self.network), alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { DockShelfController.shared.showDetail(.network) }
        .help(speeds.map { "\($0.metric.rawValue) \($0.value)" }.joined(separator: "\n"))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { if history.readings.isEmpty { history.sample() } }
  }

  private var hairline: some View {
    Rectangle().fill(.primary.opacity(0.25)).frame(width: pt(1), height: pt(26))
      .frame(width: pt(Self.gap))
  }

  private func figure(_ reading: SystemSampler.Reading) -> some View {
    // Temperature has no share of its own; a hundred degrees fills the bar.
    let share = reading.fraction ?? Double(reading.value.prefix { $0.isNumber }).map { $0 / 100 } ?? 0
    // A battery running out is said in the words and the number, not only the bar.
    let low = reading.metric == .battery && reading.tint == LoadColor.red
    return VStack(spacing: pt(2)) {
      Text(Self.name(reading)).font(.system(size: pt(9), weight: .medium)).opacity(low ? 1 : 0.8)
        .foregroundStyle(low ? LoadColor.red : .primary)
      Text(reading.value.replacingOccurrences(of: "C", with: ""))
        .font(.system(size: pt(11), weight: .semibold)).monospacedDigit()
        .foregroundStyle(low ? LoadColor.red : .primary)
      // What moves by the second shows where it has been; what barely moves, how full it is.
      if reading.metric == .battery || reading.metric == .disk {
        Capsule().fill(.primary.opacity(0.22))
          .overlay(alignment: .leading) {
            Capsule().fill(reading.tint).frame(width: pt(28) * min(1, max(0, share)))
          }
          .frame(width: pt(28), height: pt(3))
          .frame(height: pt(9), alignment: .bottom)
      } else {
        HistoryBars(values: history.past[reading.metric] ?? [], count: 14, color: reading.tint)
          .frame(width: pt(28), height: pt(9))
      }
    }
    .lineLimit(1).minimumScaleFactor(0.8)
    .frame(width: pt(Self.item))
    .contentShape(Rectangle())
    .onTapGesture { DockShelfController.shared.showDetail(Self.tab(reading.metric)) }
    .help("\(reading.metric.rawValue) \(reading.value)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(reading.metric.rawValue) \(reading.value)")
  }

  private static func name(_ reading: SystemSampler.Reading) -> String {
    switch reading.metric {
    case .cpu: "CPU"
    case .gpu: "GPU"
    case .memory: "RAM"
    // A bolt says it is on mains power.
    case .battery: reading.pluggedIn ? "BAT ⚡︎" : "BAT"
    case .disk: "SSD"
    case .temperature: "TEMP"
    default: ""
    }
  }

  private static func tab(_ metric: SystemMetric) -> DockTab {
    switch metric {
    case .memory: .memory
    case .battery: .battery
    case .disk: .disk
    default: .cpu
    }
  }

}
