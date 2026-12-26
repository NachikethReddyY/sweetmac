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
  /// On battery, stop at this percentage.
  var batteryLimit = 20
  /// Move the pointer while you are away.
  var nudge = false
  var nudgeEvery: TimeInterval = 240

  struct World: Equatable {
    var pluggedIn = true
    var battery = 100
    var externalDisplay = false
    var running: Set<String> = []
  }

  enum Reason: Equatable { case session, recording, focus, pluggedIn, display, app(String) }

  /// Nil when nothing asks for it. `until` is the end of a session; `.distantFuture` has none.
  func reason(until: Date?, holds: Set<AwakeHold> = [], in world: World, now: Date) -> Reason? {
    if tooLow(world.pluggedIn, world.battery) { return nil }
    if let until, until > now { return .session }
    if holds.contains(.recording) { return .recording }
    if holds.contains(.focus) { return .focus }
    if whilePluggedIn && world.pluggedIn { return .pluggedIn }
    if withExternalDisplay && world.externalDisplay { return .display }
    return apps.first(where: world.running.contains).map(Reason.app)
  }

  func tooLow(_ pluggedIn: Bool, _ battery: Int) -> Bool { stopOnLowBattery && !pluggedIn && battery <= batteryLimit }

  var hasTriggers: Bool { whilePluggedIn || withExternalDisplay || !apps.isEmpty }
}

extension AwakeRules {
  /// Settings saved before a field existed keep the rest.
  init(from decoder: Decoder) throws {
    self.init()
    let saved = try decoder.container(keyedBy: CodingKeys.self)
    func read<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
      value = try saved.decodeIfPresent(T.self, forKey: key) ?? value
    }
    try read(.displayMaySleep, into: &displayMaySleep)
    try read(.stopOnLowBattery, into: &stopOnLowBattery)
    try read(.whilePluggedIn, into: &whilePluggedIn)
    try read(.withExternalDisplay, into: &withExternalDisplay)
    try read(.apps, into: &apps)
    try read(.batteryLimit, into: &batteryLimit)
    try read(.nudge, into: &nudge)
    try read(.nudgeEvery, into: &nudgeEvery)
  }
}

/// Sleep switched off altogether, which is what a closed lid needs.
enum LidState: Equatable { case off, asking, on }

/// Holds off sleep, by hand for a while or whenever a trigger holds.
@MainActor final class KeepAwake: ObservableObject {
  static let shared = KeepAwake()

  private let defaults: UserDefaults
  private let system: AwakeSystem
  private let nudge: PointerNudge
  /// Set from before sleep is switched off until it is seen to be back on.
  private static let owed = "awakeLidOwed"
  @Published private(set) var lid = LidState.off
  /// Sleep should be on again and isn't.
  @Published private(set) var stuck = false
  /// Why the last thing asked for didn't happen.
  @Published private(set) var problem: String?
  /// Rounded up, and nil without an end. Changes once a minute, for whatever shows the time left.
  @Published private(set) var minutesLeft: Int?
  private var flag: URL?
  private var length: TimeInterval = 0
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

  init(defaults: UserDefaults = .standard, system: AwakeSystem = .live, nudge: PointerNudge? = nil) {
    self.defaults = defaults
    self.system = system
    self.nudge = nudge ?? PointerNudge()
    rules = defaults.data(forKey: "awakeRules").flatMap { try? JSONDecoder().decode(AwakeRules.self, from: $0) }
      ?? AwakeRules()
  }

  func setEnabled(_ on: Bool) {
    enabled = on
    if !on { until = nil }
    update()
  }

  /// Asked for by Focus and the screen recorder. These work whether or not Switches is on.
  func hold(_ hold: AwakeHold, _ on: Bool) {
    guard holds.contains(hold) != on else { return }
    if on { holds.insert(hold) } else { holds.remove(hold) }
    update()
  }

  /// Looks again every few seconds only while there is something that can change.
  private func watch() {
    if until == nil && holds.isEmpty && !(enabled && rules.hasTriggers) {
      timer?.invalidate()
      timer = nil
    } else if timer == nil {
      let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
      timer.tolerance = 1
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  }

  var on: Bool { reason != nil }

  /// Nil minutes means until switched off.
  func start(minutes: Int? = nil) {
    problem = nil
    length = TimeInterval((minutes ?? 0) * 60)
    until = minutes.map { system.now().addingTimeInterval(TimeInterval($0 * 60)) } ?? .distantFuture
    update()
  }

  func stop() {
    until = nil
    update()
  }

  // MARK: Lid closed

  /// Lasts as long as the session started by hand, and starts one if there is none.
  /// macOS asks for an administrator's password.
  func setLid(_ on: Bool) {
    problem = nil
    guard on else { return releaseLid() }
    guard lid == .off else { return }
    let power = system.power()
    guard !rules.tooLow(power.pluggedIn, power.battery) else {
      problem = "The battery is at \(rules.batteryLimit)% or less. Plug in first."
      return
    }
    if until == nil { start() }
    // Left on by someone else, it is theirs to switch back.
    if !defaults.bool(forKey: Self.owed) && system.sleepDisabled() {
      problem = "Sleep is already switched off on this Mac by something else, so Sweetmac leaves it alone."
      return
    }
    let flag = system.flags.appending(path: UUID().uuidString)
    do {
      try? FileManager.default.removeItem(at: system.flags)
      try FileManager.default.createDirectory(at: system.flags, withIntermediateDirectories: true)
      try Data().write(to: flag)
    } catch {
      problem = "Sweetmac couldn’t prepare to restore sleep, so it changed nothing."
      return
    }
    self.flag = flag
    defaults.set(true, forKey: Self.owed)
    lid = .asking
    system.admin(LidClosed.script(flag: flag, app: getpid()), LidClosed.prompt) { [weak self] ran in
      guard let self else { return }
      // Turned off while macOS was asking: the watcher finds its flag gone and restores.
      guard self.flag == flag else {
        if ran { self.defaults.set(true, forKey: Self.owed) }
        return self.verifyLid()
      }
      if ran && self.system.sleepDisabled() {
        self.lid = .on
        self.stuck = false
      } else {
        self.problem = "Lid-closed mode wasn’t turned on."
        self.releaseLid()
      }
    }
  }

  private func releaseLid() {
    guard lid != .off else { return }
    lid = .off
    if let flag { try? FileManager.default.removeItem(at: flag) }
    flag = nil
    verifyLid()
  }

  /// Gives the watcher time to do its work, then checks that it did.
  private func verifyLid() {
    system.later(6) { [weak self] in
      guard let self, lid == .off, defaults.bool(forKey: Self.owed) else { return }
      if system.sleepDisabled() { restoreSleep() } else { settled() }
    }
  }

  /// Switches sleep back on by asking, for when no watcher is left to, such as after a power cut.
  func restoreSleep() {
    stuck = true
    system.admin(LidClosed.restore(), LidClosed.restorePrompt) { [weak self] _ in
      guard let self, !system.sleepDisabled() else { return }
      settled()
    }
  }

  private func settled() {
    defaults.removeObject(forKey: Self.owed)
    stuck = false
  }

  /// At launch: whatever an earlier run left switched off.
  func recover() {
    guard defaults.bool(forKey: Self.owed) else { return }
    try? FileManager.default.removeItem(at: system.flags)
    verifyLid()
  }

  /// Quitting. The watcher restores sleep without being asked.
  func terminate() {
    nudge.set(every: nil)
    if let flag { try? FileManager.default.removeItem(at: flag) }
    flag = nil
    lid = .off
    if held != nil { IOPMAssertionRelease(assertion) }
    held = nil
  }

  // MARK: What to show

  /// The share of a timed session still to go.
  var share: Double {
    guard let until, length > 0 else { return 1 }
    return min(1, max(0, until.timeIntervalSince(system.now()) / length))
  }

  var timeLeft: String? { minutesLeft.map(Self.span) }

  static func span(_ minutes: Int) -> String {
    minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
  }

  /// A few words for a tile.
  var brief: String {
    if stuck { return "Sleep still disabled" }
    if lid == .asking { return "Waiting for password" }
    guard reason != nil else { return "Off" }
    let time = timeLeft.map { "\($0) left" } ?? "On"
    return lid == .on ? "Lid closed · \(time)" : time
  }

  var status: String {
    switch reason {
    case nil: lowBattery ? "Off while the battery is at \(rules.batteryLimit)% or less" : "Sleeps as usual"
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
    (world.pluggedIn, world.battery) = system.power()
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
    if let until, until <= system.now() { self.until = nil }
    let world = world()
    let low = rules.tooLow(world.pluggedIn, world.battery)
    if low != lowBattery { lowBattery = low }
    // With Switches off its triggers don't count, only what the other utilities ask for.
    var rules = rules
    if !enabled { (rules.whilePluggedIn, rules.withExternalDisplay, rules.apps) = (false, false, []) }
    let now = rules.reason(until: until, holds: holds, in: world, now: system.now())
    if now != reason { reason = now }
    if low || until == nil { releaseLid() }
    let left = now == .session && until != .distantFuture
      ? until.map { max(1, Int(($0.timeIntervalSince(system.now()) / 60).rounded(.up))) } : nil
    if left != minutesLeft { minutesLeft = left }
    watch()
    // Focus and the recorder need the Mac awake, not you to look present.
    let present = enabled && rules.nudge && now != nil && now != .recording && now != .focus
    nudge.set(every: present ? rules.nudgeEvery : nil)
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
