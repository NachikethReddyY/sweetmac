import AppKit
import IOKit.ps

enum DockTab: String, CaseIterable, Identifiable {
  case cpu = "CPU"
  case gpu = "GPU"
  case memory = "Memory"
  case network = "Network"
  case disk = "Disk"
  case battery = "Battery"
  var id: Self { self }
}

/// Which apps are behind a figure. Helpers are added to the app that contains them.
struct ProcessSampler {
  struct Row: Identifiable, Equatable {
    let name: String
    /// The app or program, for its icon.
    let path: String
    let value: Double
    var id: String { name }
  }

  private var previous: [pid_t: Double] = [:]
  private var previousDate: Date?
  private var previousTab: DockTab?

  /// Nil until there are two samples to compare, for the figures that are rates.
  mutating func sample(_ tab: DockTab) -> [Row]? {
    if previousTab != tab {
      previous = [:]
      previousDate = nil
      previousTab = tab
    }
    switch tab {
    // macOS has no per-app energy figure to offer, so Battery lists what keeps the chip busy.
    case .cpu, .battery: return Self.top(Self.ps().map { ($0.pid, $0.cpu) })
    case .memory: return Self.top(Self.ps().map { ($0.pid, Self.footprint($0.pid) ?? $0.resident) })
    case .gpu: return rates(Self.gpuTime()) { $0 / 1e9 * 100 }
    case .network: return rates(Self.networkBytes()) { $0 }
    case .disk:
      return rates(Dictionary(uniqueKeysWithValues: Self.ps().compactMap { process in
        Self.usage(process.pid).map { (process.pid, Double($0.ri_diskio_bytesread + $0.ri_diskio_byteswritten)) }
      })) { $0 }
    }
  }

  /// Turns running totals into amounts per second.
  private mutating func rates(_ totals: [pid_t: Double], _ convert: (Double) -> Double) -> [Row]? {
    let now = Date()
    defer {
      previous = totals
      previousDate = now
    }
    guard let previousDate else { return nil }
    let seconds = max(0.1, now.timeIntervalSince(previousDate))
    return Self.top(totals.compactMap { pid, total in
      previous[pid].map { (pid, convert(max(0, total - $0) / seconds)) }
    })
  }

  private static func top(_ values: [(pid_t, Double)]) -> [Row] {
    var apps: [String: (path: String, value: Double)] = [:]
    for (pid, value) in values where value > 0 {
      let (name, path) = identity(pid)
      apps[name] = (path, (apps[name]?.value ?? 0) + value)
    }
    return apps.sorted { $0.value.value > $1.value.value }.prefix(6)
      .map { Row(name: $0.key, path: $0.value.path, value: $0.value.value) }
  }

  private static func identity(_ pid: pid_t) -> (String, String) {
    var buffer = [CChar](repeating: 0, count: 4096)
    if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
      let path = String(cString: buffer)
      // The outermost app, so that helpers count towards it.
      if let range = path.range(of: ".app/") {
        let app = String(path[..<range.lowerBound]) + ".app"
        return (((app as NSString).lastPathComponent as NSString).deletingPathExtension, app)
      }
      return ((path as NSString).lastPathComponent, path)
    }
    if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 { return (String(cString: buffer), "") }
    return ("Process \(pid)", "")
  }

  private static func output(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
  }

  /// `ps` can see every process; the system calls only show your own.
  private static func ps() -> [(pid: pid_t, cpu: Double, resident: Double)] {
    output("/bin/ps", ["-A", "-o", "pid=,pcpu=,rss="]).split(separator: "\n").compactMap { line in
      let fields = line.split(separator: " ")
      guard fields.count == 3, let pid = pid_t(fields[0]), let cpu = Double(fields[1]), let kilobytes = Double(fields[2])
      else { return nil }
      return (pid, cpu, kilobytes * 1024)
    }
  }

  private static func usage(_ pid: pid_t) -> rusage_info_v4? {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? info : nil
  }

  /// The figure Activity Monitor calls Memory.
  private static func footprint(_ pid: pid_t) -> Double? { usage(pid).map { Double($0.ri_phys_footprint) } }

  /// Nanoseconds of GPU time used by each process so far.
  private static func gpuTime() -> [pid_t: Double] {
    var totals: [pid_t: Double] = [:]
    var accelerators: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS
    else { return totals }
    defer { IOObjectRelease(accelerators) }
    while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
      defer { IOObjectRelease(accelerator) }
      var clients: io_iterator_t = 0
      guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
      defer { IOObjectRelease(clients) }
      while case let client = IOIteratorNext(clients), client != 0 {
        defer { IOObjectRelease(client) }
        func property(_ name: String) -> Any? {
          IORegistryEntryCreateCFProperty(client, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        // The creator reads "pid 600, WindowServer".
        guard let creator = property("IOUserClientCreator") as? String,
          let pid = creator.split(separator: ",").first?.split(separator: " ").last.flatMap({ pid_t($0) }),
          let usage = property("AppUsage") as? [[String: Any]]
        else { continue }
        totals[pid, default: 0] += usage.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) }
      }
    }
    return totals
  }

  private static func networkBytes() -> [pid_t: Double] {
    var totals: [pid_t: Double] = [:]
    for line in output("/usr/bin/nettop", ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"]).split(separator: "\n") {
      let fields = line.split(separator: ",")
      // The first field reads "name.pid".
      guard fields.count >= 3, let pid = fields[0].split(separator: ".").last.flatMap({ pid_t($0) }),
        let down = Double(fields[1]), let up = Double(fields[2])
      else { continue }
      totals[pid] = down + up
    }
    return totals
  }
}

enum BatteryDetail {
  static func summary() -> String {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for source in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
      guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
        details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
      else { continue }
      let charging = details[kIOPSIsChargingKey] as? Bool == true
      var parts = [charging ? "Charging"
        : details[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue ? "Plugged in" : "On battery"]
      if let minutes = details[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int, minutes > 0 {
        parts.append("\(minutes / 60)h \(minutes % 60)m \(charging ? "to full" : "left")")
      }
      let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
      if battery != 0 {
        defer { IOObjectRelease(battery) }
        if let cycles = IORegistryEntryCreateCFProperty(battery, "CycleCount" as CFString, kCFAllocatorDefault, 0)?
          .takeRetainedValue() as? Int
        {
          parts.append("\(cycles) cycles")
        }
      }
      return parts.joined(separator: " · ")
    }
    return "No battery"
  }
}
