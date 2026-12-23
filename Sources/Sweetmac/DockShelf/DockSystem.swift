import Foundation
import IOKit
import IOKit.ps

/// The figures the system monitor can show, in the order a narrow shelf keeps them.
enum SystemMetric: String, CaseIterable, Identifiable {
  case cpu = "CPU"
  case gpu = "GPU"
  case memory = "Memory"
  case temperature = "Temp"
  case down = "Down"
  case up = "Up"
  case disk = "Disk"
  case swap = "Swap"
  case battery = "Battery"
  var id: Self { self }
}

/// How worried to be about a figure.
enum LoadLevel: Equatable {
  case normal, high, heavy

  init(_ metric: SystemMetric, _ fraction: Double) {
    // Battery is the one that is bad when low. Temperature's share runs from 30 to 105 °C.
    let (high, heavy): (Double, Double) =
      switch metric {
      case .memory: (0.75, 0.9)
      case .disk: (0.8, 0.92)
      case .temperature: (0.53, 0.8)
      case .battery: (0.6, 0.8)
      default: (0.6, 0.85)
      }
    let load = metric == .battery ? 1 - fraction : fraction
    self = load >= heavy ? .heavy : load >= high ? .high : .normal
  }
}

/// Readings that need no permission. CPU and network are rates since the previous sample.
/// The sources follow the open source Stats app (github.com/exelban/stats, MIT).
struct SystemSampler {
  private var ticks: (busy: UInt32, total: UInt32)?
  private var traffic: (down: UInt32, up: UInt32, at: Date)?

  struct Reading: Identifiable, Equatable {
    let metric: SystemMetric
    let value: String
    /// Nil for readings that aren't a share of something.
    let fraction: Double?
    var detail = ""
    /// Bytes a second, for the figures that are rates.
    var amount: Double?
    var charging = false
    /// On mains power, whether or not macOS is charging the battery right now.
    var pluggedIn = false
    var id: SystemMetric { metric }
  }

  /// Figures this Mac can't provide, such as a battery on a desktop, are left out.
  mutating func sample() -> [Reading] {
    var list: [Reading] = []
    func percent(_ metric: SystemMetric, _ value: Double, _ detail: String = "") {
      let value = min(1, max(0, value))
      list.append(Reading(metric: metric, value: "\(Int((value * 100).rounded()))%", fraction: value, detail: detail))
    }
    func size(_ bytes: UInt64) -> String { Int64(bytes).formatted(.byteCount(style: .memory)) }

    if let now = Self.cpuTicks() {
      if let ticks, now.total != ticks.total {
        percent(.cpu, Double(now.busy &- ticks.busy) / Double(now.total &- ticks.total))
      } else {
        list.append(Reading(metric: .cpu, value: "–", fraction: 0))
      }
      ticks = now
    }
    if let gpu = Self.gpuUsed() { percent(.gpu, gpu) }
    if let used = Self.memoryUsed() {
      let total = ProcessInfo.processInfo.physicalMemory
      percent(.memory, Double(used) / Double(total), "\(size(used)) of \(size(total))")
    }
    if let celsius = ChipTemperature.read() {
      // The graph spans room temperature to the point where Apple chips slow down.
      list.append(Reading(metric: .temperature, value: "\(Int(celsius.rounded()))°C", fraction: min(1, max(0, (celsius - 30) / 75)), detail: "Average of the chip’s die sensors"))
    }

    let network = Self.networkBytes()
    let date = Date()
    if let traffic {
      let seconds = max(0.1, date.timeIntervalSince(traffic.at))
      func rate(_ metric: SystemMetric, _ bytes: UInt32) {
        list.append(
          Reading(
            metric: metric, value: Self.rate(Double(bytes) / seconds), fraction: nil, amount: Double(bytes) / seconds))
      }
      rate(.down, network.down &- traffic.down)
      rate(.up, network.up &- traffic.up)
    }
    traffic = (network.down, network.up, date)

    let home = URL(fileURLWithPath: NSHomeDirectory())
    if let disk = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
      let free = disk.volumeAvailableCapacityForImportantUsage, let total = disk.volumeTotalCapacity, total > 0
    {
      percent(.disk, 1 - Double(free) / Double(total), "\(size(UInt64(max(0, free)))) free")
    }
    if let swap = Self.swapUsed() {
      list.append(Reading(metric: .swap, value: swap == 0 ? "0 MB" : size(swap), fraction: nil, detail: "Memory moved to disk"))
    }
    if let battery = Self.battery() {
      percent(.battery, battery.share, battery.charging ? "Charging" : battery.pluggedIn ? "Plugged in, not charging" : "On battery")
      list[list.count - 1].charging = battery.charging
      list[list.count - 1].pluggedIn = battery.pluggedIn
    }
    return list
  }

  /// Short and rounded, never running to four digits.
  static func rate(_ bytes: Double) -> String {
    if bytes < 999.5 { return "\(Int(bytes.rounded())) B/s" }
    if bytes < 999_500 { return "\(Int((bytes / 1000).rounded())) KB/s" }
    let megabytes = bytes / 1_000_000
    return megabytes < 9.95 ? String(format: "%.1f MB/s", megabytes) : "\(Int(megabytes.rounded())) MB/s"
  }

  private static func cpuTicks() -> (busy: UInt32, total: UInt32)? {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    let (user, system, idle, nice) = info.cpu_ticks
    let busy = user &+ system &+ nice
    return (busy, busy &+ idle)
  }

  private static func gpuUsed() -> Double? {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
    else { return nil }
    defer { IOObjectRelease(iterator) }
    var busiest: Double?
    while case let service = IOIteratorNext(iterator), service != 0 {
      defer { IOObjectRelease(service) }
      let property = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
      if let stats = property?.takeRetainedValue() as? [String: Any],
        let used = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? Int
      {
        busiest = max(busiest ?? 0, Double(used) / 100)
      }
    }
    return busiest
  }

  /// App memory, wired and compressed, which is Activity Monitor's "Memory Used".
  private static func memoryUsed() -> UInt64? {
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    let app = UInt64(info.internal_page_count) - min(UInt64(info.internal_page_count), UInt64(info.purgeable_count))
    return (app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * UInt64(getpagesize())
  }

  private static func swapUsed() -> UInt64? {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : nil
  }

  /// Totals for Ethernet and Wi-Fi only, so VPN traffic isn't counted twice.
  private static func networkBytes() -> (down: UInt32, up: UInt32) {
    var first: UnsafeMutablePointer<ifaddrs>?
    var total: (down: UInt32, up: UInt32) = (0, 0)
    guard getifaddrs(&first) == 0 else { return total }
    defer { freeifaddrs(first) }
    for pointer in sequence(first: first, next: { $0?.pointee.ifa_next }) {
      guard let interface = pointer?.pointee, interface.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
        String(cString: interface.ifa_name).hasPrefix("en"), let data = interface.ifa_data
      else { continue }
      let counters = data.assumingMemoryBound(to: if_data.self).pointee
      total.down &+= counters.ifi_ibytes
      total.up &+= counters.ifi_obytes
    }
    return total
  }

  private static func battery() -> (share: Double, charging: Bool, pluggedIn: Bool)? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for source in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
      if let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
        details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        let now = details[kIOPSCurrentCapacityKey] as? Int, let max = details[kIOPSMaxCapacityKey] as? Int, max > 0
      {
        return (
          Double(now) / Double(max), details[kIOPSIsChargingKey] as? Bool == true,
          details[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
      }
    }
    return nil
  }
}

/// Apple silicon reports die temperatures only through IOKit's undocumented HID sensors, so the
/// functions are looked up by name. If macOS drops them, the reading just disappears.
private enum ChipTemperature {
  private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
  private typealias Match = @convention(c) (CFTypeRef, CFDictionary) -> Int32
  private typealias Services = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
  private typealias Property = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
  private typealias Event = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
  private typealias Value = @convention(c) (CFTypeRef, Int32) -> Double

  private static func function<T>(_ name: String, _ type: T.Type) -> T? {
    // RTLD_DEFAULT, which Swift doesn't import.
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
  }

  private static let sensors: [CFTypeRef] = {
    guard let create = function("IOHIDEventSystemClientCreate", Create.self),
      let match = function("IOHIDEventSystemClientSetMatching", Match.self),
      let services = function("IOHIDEventSystemClientCopyServices", Services.self),
      let property = function("IOHIDServiceClientCopyProperty", Property.self),
      let client = create(kCFAllocatorDefault)?.takeRetainedValue()
    else { return [] }
    // Apple's vendor page, temperature sensor usage.
    _ = match(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
    // The services stop answering once their client is released.
    owner = client
    let found = services(client)?.takeRetainedValue() as [CFTypeRef]? ?? []
    return found.filter {
      (property($0, "Product" as CFString)?.takeRetainedValue() as? String)?.contains("tdie") == true
    }
  }()
  nonisolated(unsafe) private static var owner: CFTypeRef?

  static func read() -> Double? {
    guard let event = function("IOHIDServiceClientCopyEvent", Event.self),
      let value = function("IOHIDEventGetFloatValue", Value.self)
    else { return nil }
    let temperature: Int64 = 15
    let readings = sensors.compactMap { sensor -> Double? in
      guard let found = event(sensor, temperature, 0, 0)?.takeRetainedValue() else { return nil }
      let celsius = value(found, Int32(temperature << 16))
      return (1...130).contains(celsius) ? celsius : nil
    }
    return readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count)
  }
}
