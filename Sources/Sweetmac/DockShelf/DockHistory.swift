import SwiftUI

/// The monitor's readings and how they have moved, shared by the shelf and its panel.
@MainActor final class DockHistory: ObservableObject {
  static let shared = DockHistory()
  /// Three minutes at a reading every two seconds.
  static let length = 90

  @Published private(set) var readings: [SystemSampler.Reading] = []
  private(set) var past: [SystemMetric: [Double]] = [:]
  private var sampler = SystemSampler()

  func sample() {
    let next = sampler.sample()
    for reading in next {
      let value =
        reading.fraction ?? reading.amount
        ?? Double(reading.value.prefix { $0.isNumber }).map { $0 / 100 }
      if let value { past[reading.metric] = Array(((past[reading.metric] ?? []) + [value]).suffix(Self.length)) }
    }
    readings = next
  }
}

/// A bar for each of the latest readings, the newest at the right.
struct HistoryBars: View {
  let values: [Double]
  var count: Int
  /// What fills the height. Nil takes the largest value shown.
  var top: Double? = 1
  var color: Color
  /// Bars hang from the top instead, for the lower half of a mirrored graph.
  var hanging = false

  var body: some View {
    Canvas { context, size in
      let shown = values.suffix(count)
      let limit = max(top ?? (shown.max() ?? 0), .leastNonzeroMagnitude)
      let step = size.width / CGFloat(count)
      for (index, value) in shown.enumerated() {
        let height = max(1, size.height * min(1, max(0, value / limit)))
        let x = size.width - CGFloat(shown.count - index) * step
        context.fill(
          Path(CGRect(x: x, y: hanging ? 0 : size.height - height, width: max(1, step - 0.8), height: height)),
          with: .color(color))
      }
    }
    .accessibilityHidden(true)
  }
}

/// A share as a ring with the figure inside it.
struct RingGauge: View {
  let value: String
  let label: String
  let share: Double
  let color: Color

  var body: some View {
    ZStack {
      Circle().stroke(.primary.opacity(0.12), lineWidth: 7)
      Circle().trim(from: 0, to: min(1, max(0, share)))
        .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
        .rotationEffect(.degrees(-90))
      VStack(spacing: 0) {
        Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit()
        Text(label.uppercased()).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
      }
    }
    .frame(width: 92, height: 92)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(label) \(value)")
  }
}
