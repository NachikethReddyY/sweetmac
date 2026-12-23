import SwiftUI

/// The panel that opens from the monitor: one tab per figure, with the apps behind it.
struct DockDetail: View {
  @State var tab: DockTab
  let close: () -> Void
  @State private var readings: [SystemSampler.Reading] = []
  @State private var rows: [ProcessSampler.Row]?
  @State private var battery = ""

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    VStack(alignment: .leading, spacing: 10) {
      Picker("Figure", selection: $tab) {
        ForEach(DockTab.allCases) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      Text(headline).font(.title3.weight(.semibold)).monospacedDigit()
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
    .frame(width: 380, height: 340)
    .background(.regularMaterial, in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    .environment(\.controlActiveState, .key)
    .task {
      var sampler = SystemSampler()
      while !Task.isCancelled {
        readings = sampler.sample()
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
