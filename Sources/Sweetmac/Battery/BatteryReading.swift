import Foundation
import IOKit
import IOKit.ps

/// What the battery and the power adapter are doing. Figures this Mac doesn’t report are nil.
struct BatteryReading: Equatable {
  /// Warmer than this wears a battery out faster.
  static let warm = 40.0

  var percent = 100
  var pluggedIn = false
  var charging = false
  var full = false
  /// Above zero while power goes into the battery, below zero while it comes out.
  var batteryWatts: Double?
  /// What everything in the Mac uses.
  var systemWatts: Double?
  /// The most the connected adapter can give.
  var adapterRating: Int?
  var temperature: Double?
  var cycles: Int?
  /// In mAh: what a full charge holds now, and what it held when new.
  var capacity: Int?
  var designCapacity: Int?
  var minutesLeft: Int?
  /// Until charging stops, at the limit set in macOS if there is one.
  var minutesToFull: Int?
  var lowPower = false
  /// The charge limit set in System Settings, when it is below 100%.
  var macLimit: Int?

  var health: Int? {
    guard let capacity, let designCapacity, designCapacity > 0 else { return nil }
    return min(100, Int((Double(capacity) / Double(designCapacity) * 100).rounded()))
  }

  /// macOS stopped charging because of its limit. It lets the charge slip up to 5% before topping up.
  var isHeld: Bool {
    guard let macLimit, pluggedIn, !charging, !full else { return false }
    return percent >= macLimit - 5
  }

  /// macOS now and then charges past its own limit, to 100%, to keep its readings right.
  var passesLimit: Bool { macLimit.map { charging && percent > $0 + 1 } ?? false }

  /// Plugged in and still taking power from the battery.
  var batteryHelps: Bool { pluggedIn && (batteryWatts ?? 0) < -0.5 }
}

// MARK: - Reading

extension BatteryReading {
  /// Whether this Mac has a battery at all. It can’t change while the app runs.
  static let hasBattery = source() != nil

  /// Two small lookups and no subprocess, about a quarter of a millisecond.
  static func read() -> BatteryReading? {
    guard let source = source() else { return nil }
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    defer { if service != 0 { IOObjectRelease(service) } }
    var pack: io_registry_entry_t = 0
    IORegistryEntryGetChildEntry(service, kIOServicePlane, &pack)
    defer { if pack != 0 { IOObjectRelease(pack) } }

    var gauge: [String: Any] = [:]
    for key in keys { gauge[key] = property(service, key) }
    // macOS 27 moved some figures, temperature among them, down to the battery pack.
    let packed = property(pack, "BatteryData") as? [String: Any]
    return BatteryReading(
      source: source, gauge: gauge, pack: packed ?? [:], lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
  }

  private static let keys = [
    "Amperage", "Voltage", "PowerTelemetryData", "AdapterDetails", "BatteryData", "Temperature", "CycleCount",
    "NominalChargeCapacity", "AppleRawMaxCapacity", "DesignCapacity", "AvgTimeToEmpty", "AvgTimeToFull",
  ]

  private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
    guard entry != 0 else { return nil }
    return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
  }

  private static func source() -> [String: Any]? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    return list.lazy.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
      .first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
  }

  /// `source` is macOS’s own summary, `gauge` and `pack` what the battery’s chip reports.
  init?(source: [String: Any], gauge: [String: Any], pack: [String: Any], lowPower: Bool = false) {
    guard let now = source[kIOPSCurrentCapacityKey] as? Int else { return nil }
    let top = source[kIOPSMaxCapacityKey] as? Int ?? 100
    percent = top > 0 ? min(100, Int((Double(now) / Double(top) * 100).rounded())) : 0
    pluggedIn = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
    charging = pluggedIn && source[kIOPSIsChargingKey] as? Bool == true
    full = pluggedIn && (percent >= 100 || source[kIOPSIsChargedKey] as? Bool == true)
    self.lowPower = lowPower

    let inner = gauge["BatteryData"] as? [String: Any] ?? [:]
    // Negative figures are stored as huge unsigned ones, which `int64Value` turns back.
    func figure(_ key: String) -> Int? {
      ((gauge[key] ?? inner[key] ?? pack[key]) as? NSNumber).map { Int($0.int64Value) }
    }
    let power = gauge["PowerTelemetryData"] as? [String: Any] ?? [:]
    /// Milliwatts as watts, unless they are more than any Mac could use.
    func watts(_ key: String) -> Double? {
      guard let value = (power[key] as? NSNumber)?.int64Value, abs(value) < 300_000 else { return nil }
      return Double(value) / 1000
    }

    let current = figure("Amperage") ?? 0
    var flow = watts("BatteryPower").map { abs($0) }
    if flow ?? 0 == 0, let volts = figure("Voltage") { flow = abs(Double(current) * Double(volts)) / 1_000_000 }
    batteryWatts = flow.map { current < 0 ? -$0 : $0 }
    systemWatts = watts("SystemLoad").flatMap { $0 > 0 ? $0 : nil }
    // The chip reports once a minute, so just after the cable goes in or out it is still telling
    // the old story. Better no figure than a wrong one.
    if let flow = batteryWatts {
      let drawn = watts("SystemPowerIn")
      if (pluggedIn && drawn == 0) || (charging && flow < 0) || (!pluggedIn && flow > 0) {
        batteryWatts = nil
        systemWatts = nil
      }
    }
    if !pluggedIn, systemWatts == nil { systemWatts = batteryWatts.map { -$0 } }

    if pluggedIn, let rating = (gauge["AdapterDetails"] as? [String: Any])?["Watts"] as? Int, rating > 0 {
      adapterRating = rating
    }
    // Hundredths of a degree Celsius.
    temperature = figure("Temperature").map { Double($0) / 100 }.flatMap { (1..<90).contains($0) ? $0 : nil }
    cycles = figure("CycleCount")
    capacity = [figure("NominalChargeCapacity"), figure("AppleRawMaxCapacity")].compactMap { $0 }.first { $0 > 0 }
    designCapacity = figure("DesignCapacity").flatMap { $0 > 0 ? $0 : nil }

    /// Both sources use -1, 0 or 65535 for “not known yet”.
    func minutes(_ values: Int?...) -> Int? { values.compactMap { $0 }.first { (1...2880).contains($0) } }
    if !pluggedIn {
      minutesLeft = minutes(figure("AvgTimeToEmpty"), source[kIOPSTimeToEmptyKey] as? Int)
    } else if charging {
      minutesToFull = minutes(figure("AvgTimeToFull"), source[kIOPSTimeToFullChargeKey] as? Int)
    }
  }

  /// Adds the limit set in macOS. The battery’s own estimate runs to 100%, so it is worked out again.
  func limited(to limit: Int?) -> BatteryReading {
    guard let limit, (1..<100).contains(limit) else { return self }
    var copy = self
    copy.macLimit = limit
    if let minutesToFull, percent < 100, !copy.passesLimit {
      let share = Double(max(0, limit - percent)) / Double(100 - percent)
      copy.minutesToFull = share > 0 ? max(1, Int((Double(minutesToFull) * share).rounded())) : nil
    }
    return copy
  }
}

/// The charge limit in System Settings → Battery, on macOS 26.4 and later. There is no public way to
/// ask, so this looks through the same private class Settings uses, and gives up if it has changed.
/// It only ever reads.
enum MacChargeLimit {
  private static let queue = DispatchQueue(label: "com.sweetmac.battery.limit", qos: .utility)
  private static let client: NSObject? = {
    guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW) != nil,
      let type = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type
    else { return nil }
    let start = NSSelectorFromString("initWithClientName:")
    guard type.instancesRespond(to: start) else { return nil }
    let made = type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
    return made?.perform(start, with: "Sweetmac")?.takeUnretainedValue() as? NSObject
  }()

  /// 80 to 100, or nil when the limit is off or can’t be read.
  static func read() async -> Int? {
    await withCheckedContinuation { done in queue.async { done.resume(returning: look()) } }
  }

  private static func look() -> Int? {
    guard let client,
      let on = method(client, "isMCLCurrentlyEnabled:", encoding: "Q24@0:8^@16"),
      let limit = method(client, "getMCLLimitWithError:", encoding: "C24@0:8^@16")
    else { return nil }
    typealias On = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt64
    typealias Limit = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt8
    guard unsafeBitCast(on.0, to: On.self)(client, on.1, nil) == 1 else { return nil }
    let value = Int(unsafeBitCast(limit.0, to: Limit.self)(client, limit.1, nil))
    return (50...100).contains(value) ? value : nil
  }

  private static func method(_ object: NSObject, _ name: String, encoding: String) -> (IMP, Selector)? {
    let selector = NSSelectorFromString(name)
    guard let method = class_getInstanceMethod(type(of: object), selector),
      let types = method_getTypeEncoding(method), String(cString: types) == encoding
    else { return nil }
    return (method_getImplementation(method), selector)
  }
}
