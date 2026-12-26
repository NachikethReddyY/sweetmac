import AppKit
import IOKit.ps
import IOKit.pwr_mgt

/// Another utility that needs the Mac awake for as long as it is at work.
enum AwakeHold: Hashable { case focus, recording }

/// Why the Mac is being kept awake.
struct AwakeRules: Codable, Equatable {
  var displayMaySleep = false
  var stopOnLowBattery = true
  /// Triggers: stay awake by itself while any of these holds.
  var whilePluggedIn = false
  var withExternalDisplay = false
  var apps: [String] = []

  struct World: Equatable {
    var pluggedIn = true
    var battery = 100
    var externalDisplay = false
    var running: Set<String> = []
  }

  enum Reason: Equatable { case session, recording, focus, pluggedIn, display, app(String) }

  /// Nil when nothing asks for it. `until` is the end of a session; `.distantFuture` has none.
  func reason(until: Date?, holds: Set<AwakeHold> = [], in world: World, now: Date) -> Reason? {
    if stopOnLowBattery && !world.pluggedIn && world.battery <= 20 { return nil }
    if let until, until > now { return .session }
    if holds.contains(.recording) { return .recording }
    if holds.contains(.focus) { return .focus }
    if whilePluggedIn && world.pluggedIn { return .pluggedIn }
    if withExternalDisplay && world.externalDisplay { return .display }
    return apps.first(where: world.running.contains).map(Reason.app)
  }
}

/// Holds off sleep, by hand for a while or whenever a trigger holds.
@MainActor final class KeepAwake: ObservableObject {
  static let shared = KeepAwake()

  private let defaults = UserDefaults.standard
  @Published var rules: AwakeRules {
    didSet {
      defaults.set(try? JSONEncoder().encode(rules), forKey: "awakeRules")
      update()
    }
  }
  /// The end of the session started by hand.
  @Published private(set) var until: Date?
  @Published private(set) var reason: AwakeRules.Reason?
  /// The battery is too low for anything to hold the Mac awake.
  @Published private(set) var lowBattery = false

  private var assertion = IOPMAssertionID(0)
  private var held: Bool?
  private var timer: Timer?
  private var enabled = false
  private var holds: Set<AwakeHold> = []

  private init() {
    rules = defaults.data(forKey: "awakeRules").flatMap { try? JSONDecoder().decode(AwakeRules.self, from: $0) }
      ?? AwakeRules()
  }

  func setEnabled(_ on: Bool) {
    enabled = on
    if !on { until = nil }
    watch()
  }

  /// Asked for by Focus and the screen recorder. These work whether or not Switches is on.
  func hold(_ hold: AwakeHold, _ on: Bool) {
    guard holds.contains(hold) != on else { return }
    if on { holds.insert(hold) } else { holds.remove(hold) }
    watch()
  }

  private func watch() {
    if !enabled && holds.isEmpty {
      timer?.invalidate()
      timer = nil
    } else if timer == nil {
      let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
      timer.tolerance = 1
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
    update()
  }

  var on: Bool { reason != nil }

  /// Nil minutes means until switched off.
  func start(minutes: Int? = nil) {
    until = minutes.map { Date().addingTimeInterval(TimeInterval($0 * 60)) } ?? .distantFuture
    update()
  }

  func stop() {
    until = nil
    update()
  }

  var status: String {
    switch reason {
    case nil: lowBattery ? "Off while the battery is at 20% or less" : "Sleeps as usual"
    case .session:
      until == .distantFuture ? "Until you turn it off" : "Until \(until!.formatted(date: .omitted, time: .shortened))"
    case .recording: "While the screen is being recorded"
    case .focus: "During a focus session"
    case .pluggedIn: "While plugged in"
    case .display: "While a display is connected"
    case .app(let id):
      "While \(NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName ?? id) is open"
    }
  }

  private func world() -> AwakeRules.World {
    var world = AwakeRules.World()
    // Only the apps it stays awake for matter, and asking about every one is slow.
    world.running = Set(rules.apps.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty })
    var displays = [CGDirectDisplayID](repeating: 0, count: 8)
    var count: UInt32 = 0
    CGGetActiveDisplayList(8, &displays, &count)
    world.externalDisplay = displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    (world.pluggedIn, world.battery) = Self.power()
    return world
  }

  /// A Mac without a battery reads as plugged in and full.
  static func power() -> (pluggedIn: Bool, battery: Int) {
    var power = (pluggedIn: true, battery: 100)
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for source in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
      guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
        continue
      }
      power.pluggedIn = values[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
      power.battery = values[kIOPSCurrentCapacityKey] as? Int ?? 100
    }
    return power
  }

  private func update() {
    if let until, until <= Date() { self.until = nil }
    let world = world()
    let low = rules.stopOnLowBattery && !world.pluggedIn && world.battery <= 20
    if low != lowBattery { lowBattery = low }
    // With Switches off its triggers don't count, only what the other utilities ask for.
    var rules = rules
    if !enabled { (rules.whilePluggedIn, rules.withExternalDisplay, rules.apps) = (false, false, []) }
    let now = rules.reason(until: until, holds: holds, in: world, now: Date())
    if now != reason { reason = now }
    // A display that slept would leave a hole in the recording.
    let wanted: Bool? = now == nil ? nil : rules.displayMaySleep && !holds.contains(.recording)
    guard wanted != held else { return }
    if held != nil { IOPMAssertionRelease(assertion) }
    held = nil
    guard let wanted else { return }
    let kind = wanted ? kIOPMAssertionTypePreventUserIdleSystemSleep : kIOPMAssertionTypePreventUserIdleDisplaySleep
    if IOPMAssertionCreateWithName(
      kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Sweetmac is keeping this Mac awake" as CFString,
      &assertion) == kIOReturnSuccess
    {
      held = wanted
    }
  }
}
