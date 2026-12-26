import SwiftUI

/// The latest readings while the notch is open, and how each has moved.
struct NotchStats {
  /// Half a minute at a reading a second.
  static let length = 30

  private(set) var readings: [SystemSampler.Reading] = []
  /// Shares of one, or bytes a second for the network, oldest first.
  private(set) var past: [SystemMetric: [Double]] = [:]

  mutating func take(_ next: [SystemSampler.Reading]) {
    readings = next
    // Processor use has no figure until there are two readings to compare.
    for reading in next where reading.value != "–" {
      guard let value = reading.fraction ?? reading.amount else { continue }
      past[reading.metric] = Array(((past[reading.metric] ?? []) + [value]).suffix(Self.length))
    }
  }

  subscript(metric: SystemMetric) -> SystemSampler.Reading? { readings.first { $0.metric == metric } }

  /// The small figures. Swap joins them when it evens out the rows.
  var tiles: [SystemSampler.Reading] {
    let list = [SystemMetric.gpu, .temperature, .disk, .battery].compactMap { self[$0] }
    return list.count.isMultiple(of: 2) ? list : list + [self[.swap]].compactMap { $0 }
  }

  /// What fills the network graph, so a trickle on a quiet line doesn't look like a flood.
  var busiest: Double { ((past[.down] ?? []) + (past[.up] ?? [])).reduce(100_000, max) }
}

extension SystemSampler.Reading {
  /// A battery on mains power is nothing to worry about, however low.
  private var worry: LoadLevel { pluggedIn ? .normal : level }

  var notchTint: Color {
    switch worry {
    case .normal: NotchStyle.green
    case .high: NotchStyle.orange
    case .heavy: LoadColor.red
    }
  }

  /// The small print, which also says in words what the colour does.
  var notchDetail: String {
    let words: (String, String, String)? =
      switch metric {
      case .gpu: ("Light use", "Busy", "Very busy")
      case .temperature: ("Normal", "Warm", "Hot")
      default: nil
      }
    if let words {
      return switch worry {
      case .normal: words.0
      case .high: words.1
      case .heavy: words.2
      }
    }
    switch metric {
    case .cpu: return "\(ProcessInfo.processInfo.activeProcessorCount) cores"
    case .battery: return charging ? "Charging" : pluggedIn ? "Plugged in" : "On battery"
    case .swap: return "In use"
    default: return detail
    }
  }

  /// Read out in full, with a warning where the screen shows a colour.
  var notchSpoken: String {
    if value == "–" { return "Measuring" }
    let warning: String? =
      switch (metric, worry) {
      case (.gpu, _), (.temperature, _), (_, .normal): nil
      case (.battery, .high): "Getting low"
      case (.battery, .heavy): "Low"
      case (_, .high): "High"
      case (_, .heavy): "Very high"
      }
    return [value, notchDetail, warning].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
  }
}

/// How hard the Mac is working: the busiest figures over the last half minute, the rest beside them.
struct StatsPage: View {
  let stats: NotchStats

  private static let gap: CGFloat = 8
  private static let tile: CGFloat = 120
  private static let down = Color(red: 0.4, green: 0.72, blue: 1)
  private static let up = Color(red: 0.78, green: 0.6, blue: 1)

  var body: some View {
    let tiles = stats.tiles
    let columns = tiles.count > 2 ? 2 : 1
    if stats.readings.isEmpty {
      VStack(spacing: 6) {
        Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 22))
        Text("Reading this Mac…").font(.system(size: 13, weight: .semibold))
        Text("Figures appear a second after the notch opens.").font(.system(size: 11)).foregroundStyle(.secondary)
      }
    } else {
      cards(tiles, columns)
    }
  }

  private func cards(_ tiles: [SystemSampler.Reading], _ columns: Int) -> some View {
    HStack(spacing: Self.gap) {
      if let cpu = stats[.cpu] { share(cpu, "CPU", "cpu") }
      if let memory = stats[.memory] { share(memory, "Memory", "memorychip") }
      network
      if !tiles.isEmpty {
        VStack(spacing: Self.gap) {
          ForEach(Array(stride(from: 0, to: tiles.count, by: columns)), id: \.self) { row in
            HStack(spacing: Self.gap) {
              ForEach(tiles[row..<min(row + columns, tiles.count)]) { small($0) }
            }
          }
        }.frame(width: CGFloat(columns) * Self.tile + CGFloat(columns - 1) * Self.gap)
      }
    }
  }

  private func title(_ name: String, _ symbol: String) -> some View {
    HStack(spacing: 5) {
      Image(systemName: symbol).font(.system(size: 10)).frame(width: 13)
      Text(name).font(.system(size: 11, weight: .semibold))
    }.foregroundStyle(.secondary).minimumScaleFactor(0.8)
  }

  private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 0, content: content)
      .lineLimit(1).padding(10)
      // Never stretched to fill the room of figures this Mac can't give.
      .frame(maxWidth: 140, maxHeight: .infinity, alignment: .topLeading)
      .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .accessibilityElement(children: .ignore)
  }

  private func share(_ reading: SystemSampler.Reading, _ name: String, _ symbol: String) -> some View {
    card {
      title(name, symbol)
      Text(reading.value).font(.system(size: 22, weight: .bold)).monospacedDigit()
        .foregroundStyle(reading.value == "–" ? Color.secondary : reading.notchTint).padding(.top, 3)
      Text(reading.value == "–" ? "Measuring…" : reading.notchDetail).font(.system(size: 10)).monospacedDigit()
        .foregroundStyle(.secondary).minimumScaleFactor(0.8)
      NotchGraph(values: stats.past[reading.metric] ?? [], tint: reading.notchTint, slots: NotchStats.length)
        .padding(.top, 8)
    }
    .accessibilityLabel(name).accessibilityValue(reading.notchSpoken)
  }

  /// Always here: the speeds follow a second after the notch opens.
  private var network: some View {
    let values = { (metric: SystemMetric) in (stats.past[metric] ?? []).map { $0 / stats.busiest } }
    return card {
      title("Network", "network")
      if stats[.down] == nil && stats[.up] == nil {
        Text("Measuring…").font(.system(size: 10)).foregroundStyle(.secondary).padding(.top, 6)
      } else {
        VStack(alignment: .leading, spacing: 1) {
          speed(.down, "arrow.down", Self.down)
          speed(.up, "arrow.up", Self.up)
        }.padding(.top, 6)
      }
      ZStack {
        NotchGraph(values: values(.down), tint: Self.down, slots: NotchStats.length)
        NotchGraph(values: values(.up), tint: Self.up, slots: NotchStats.length)
      }.padding(.top, 8)
    }
    .accessibilityLabel("Network")
    .accessibilityValue(
      stats[.down].map { "\($0.value) down, \(stats[.up]?.value ?? "–") up" } ?? "Measuring")
  }

  private func speed(_ metric: SystemMetric, _ symbol: String, _ tint: Color) -> some View {
    HStack(spacing: 5) {
      Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tint).frame(width: 13)
      Text(stats[metric]?.value ?? "–").font(.system(size: 13, weight: .bold)).monospacedDigit()
        .foregroundStyle(stats[metric] == nil ? .secondary : .primary).minimumScaleFactor(0.8)
    }.frame(height: 17)
  }

  private func small(_ reading: SystemSampler.Reading) -> some View {
    let (name, symbol) =
      switch reading.metric {
      case .gpu: ("GPU", "square.3.layers.3d")
      case .temperature: ("Chip", "thermometer.medium")
      case .disk: ("Disk", "internaldrive")
      case .swap: ("Swap", "arrow.left.arrow.right")
      default: ("Battery", reading.pluggedIn ? "battery.100percent.bolt" : "battery.75percent")
      }
    return card {
      HStack(spacing: 0) {
        title(name, symbol)
        Spacer(minLength: 4)
        Text(reading.value).font(.system(size: 13, weight: .bold)).monospacedDigit()
          .foregroundStyle(reading.fraction == nil ? .white : reading.notchTint).minimumScaleFactor(0.8)
      }
      Spacer(minLength: 0)
      if let share = reading.fraction {
        GeometryReader { space in
          Capsule().fill(.white.opacity(0.14))
          Capsule().fill(reading.notchTint).frame(width: space.size.width * min(1, max(0, share)))
        }.frame(height: 4)
      }
      Spacer(minLength: 0)
      Text(reading.notchDetail).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
        .minimumScaleFactor(0.8)
    }
    .accessibilityLabel(reading.metric == .temperature ? "Chip temperature" : name)
    .accessibilityValue(reading.notchSpoken)
  }
}
