import SwiftUI

/// The panel that opens from the monitor: one tab per figure, with the apps behind it.
struct DockDetail: View {
  @State var tab: DockTab
  let close: () -> Void
  @ObservedObject private var history = DockHistory.shared
  private var readings: [SystemSampler.Reading] { history.readings }
  @State private var rows: [ProcessSampler.Row]?
  @State private var battery = ""

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    VStack(alignment: .leading, spacing: 10) {
      Picker("Figure", selection: $tab) {
        ForEach(DockTab.allCases) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      card
      Text(note).font(.caption).foregroundStyle(.secondary)
      Divider()
      VStack(spacing: 6) {
        if let rows {
          ForEach(rows) { row in
            HStack(spacing: 8) {
              Image(nsImage: NSWorkspace.shared.icon(forFile: row.path)).resizable().frame(width: 18, height: 18)
              Text(row.name).lineLimit(1)
              Spacer()
              Text(format(row.value)).monospacedDigit().foregroundStyle(.secondary)
            }
          }
          if rows.isEmpty { Text("Nothing is using it right now.").foregroundStyle(.secondary) }
        } else {
          ProgressView().controlSize(.small)
        }
        Spacer(minLength: 0)
      }.frame(maxHeight: .infinity, alignment: .top)
      HStack {
        Button("Activity Monitor") {
          NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
          close()
        }
        Spacer()
        Button("Close", action: close)
      }.controlSize(.small)
    }
    .padding(14)
    .frame(width: 380, height: 460)
    .background(.regularMaterial, in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    .environment(\.controlActiveState, .key)
    .task {
      if history.readings.isEmpty { history.sample() }
      while !Task.isCancelled {
        battery = BatteryDetail.summary()
        try? await Task.sleep(for: .seconds(2))
      }
    }
    .task(id: tab) {
      rows = nil
      var sampler = ProcessSampler()
      let tab = tab
      while !Task.isCancelled {
        let current = sampler
        // Reading every process blocks, so keep it off Swift's small shared pool.
        let (next, found) = await withCheckedContinuation { done in
          DispatchQueue.global(qos: .utility).async {
            var copy = current
            let found = copy.sample(tab)
            done.resume(returning: (copy, found))
          }
        }
        guard !Task.isCancelled else { return }
        sampler = next
        if let found { rows = found }
        try? await Task.sleep(for: .seconds(found == nil ? 1 : 2))
      }
    }
  }

  private func share(_ metric: SystemMetric) -> Double {
    readings.first { $0.metric == metric }?.fraction ?? 0
  }

  private func tint(_ metric: SystemMetric) -> Color {
    readings.first { $0.metric == metric }.map { $0.level == .normal && !$0.pluggedIn ? .blue : $0.tint } ?? .blue
  }

  /// The figure for the tab, drawn as it is best read: over time, or as how full it is.
  private var card: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(tab.rawValue.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.blue)
        Spacer()
        Text(headline).font(.system(size: 12, weight: .medium)).monospacedDigit()
      }
      switch tab {
      case .cpu, .gpu:
        HistoryBars(
          values: history.past[tab == .cpu ? .cpu : .gpu] ?? [], count: DockHistory.length, color: .blue)
          .frame(height: 70)
      case .network:
        HistoryBars(values: history.past[.up] ?? [], count: DockHistory.length, top: nil, color: .pink)
          .frame(height: 34)
        HistoryBars(
          values: history.past[.down] ?? [], count: DockHistory.length, top: nil, color: .blue, hanging: true)
          .frame(height: 34)
      case .memory, .disk, .battery:
        let metric: SystemMetric = tab == .memory ? .memory : tab == .disk ? .disk : .battery
        HStack {
          Spacer()
          RingGauge(value: value(metric), label: tab.rawValue, share: share(metric), color: tint(metric))
          Spacer()
        }
      }
    }
    .padding(10)
    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func value(_ metric: SystemMetric) -> String {
    readings.first { $0.metric == metric }?.value ?? "–"
  }

  private func detail(_ metric: SystemMetric) -> String {
    readings.first { $0.metric == metric }?.detail ?? ""
  }

  private var headline: String {
    switch tab {
    case .cpu: "CPU \(value(.cpu)) · \(value(.temperature))"
    case .gpu: "GPU \(value(.gpu))"
    case .memory: detail(.memory)
    case .network: "↓ \(value(.down))   ↑ \(value(.up))"
    case .disk: detail(.disk)
    case .battery: "Battery \(value(.battery))"
    }
  }

  private var note: String {
    switch tab {
    case .cpu:
      let thermal = switch ProcessInfo.processInfo.thermalState {
      case .nominal: "normal"
      case .fair: "warm"
      case .serious: "hot, slowing down"
      case .critical: "critical"
      @unknown default: "unknown"
      }
      let up = Int(ProcessInfo.processInfo.systemUptime)
      return "Thermal state \(thermal) · up \(up / 86_400)d \(up % 86_400 / 3600)h. App figures are per core."
    case .gpu: return "Share of GPU time used by each app."
    case .memory:
      var pressure: Int32 = 0
      var size = MemoryLayout<Int32>.size
      sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
      return "Pressure \(pressure >= 4 ? "critical" : pressure >= 2 ? "high" : "normal") · swap in use \(value(.swap))"
    case .network: return "Traffic per second for each app."
    case .disk: return "Reading and writing per second, for apps running as you."
    case .battery: return "\(battery). Busiest apps use the most power:"
    }
  }

  private func format(_ value: Double) -> String {
    switch tab {
    case .cpu, .gpu, .battery: value < 10 ? String(format: "%.1f%%", value) : "\(Int(value.rounded()))%"
    case .memory: Int64(value).formatted(.byteCount(style: .memory))
    case .network, .disk: SystemSampler.rate(value)
    }
  }
}
