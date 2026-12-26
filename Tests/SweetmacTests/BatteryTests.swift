import SwiftUI
import XCTest

@testable import Sweetmac

final class BatteryCalibrationTests: XCTestCase {
  func testStandaloneDischargeStopsAtTenWhileUnplugged() {
    var run = BatteryCalibration(dischargeOnly: true)
    XCTAssertEqual(run.stage, .discharge)
    XCTAssertFalse(run.advance(BatteryReading(percent: 11), now: .now))
    XCTAssertFalse(run.advance(BatteryReading(percent: 10, pluggedIn: true), now: .now))
    XCTAssertTrue(run.advance(BatteryReading(percent: 10), now: .now))
  }

  func testFiveStagesAndInterruptedHold() {
    let start = Date(timeIntervalSince1970: 100)
    var run = BatteryCalibration()
    func sample(_ percent: Int, pluggedIn: Bool, after seconds: TimeInterval = 0) -> Bool {
      run.advance(BatteryReading(percent: percent, pluggedIn: pluggedIn), now: start + seconds)
    }
    XCTAssertFalse(sample(80, pluggedIn: true))
    XCTAssertEqual(run.stage, .firstCharge)
    XCTAssertFalse(sample(100, pluggedIn: true))
    XCTAssertEqual(run.stage, .discharge)
    XCTAssertFalse(sample(10, pluggedIn: false))
    XCTAssertEqual(run.stage, .secondCharge)
    XCTAssertFalse(sample(100, pluggedIn: true))
    XCTAssertEqual(run.holdUntil, start + 3600)
    XCTAssertFalse(sample(100, pluggedIn: false, after: 1800))
    XCTAssertEqual(run.stage, .secondCharge)
    XCTAssertNil(run.holdUntil)
    XCTAssertFalse(sample(100, pluggedIn: true, after: 2000))
    XCTAssertFalse(sample(100, pluggedIn: true, after: 5599))
    XCTAssertEqual(run.stage, .hold)
    XCTAssertFalse(sample(100, pluggedIn: true, after: 5600))
    XCTAssertEqual(run.stage, .returnTo80)
    XCTAssertTrue(sample(80, pluggedIn: false, after: 6000))
  }
}

final class BatteryTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  /// What a MacBook Air on macOS 27 really reported on battery, negative figures and all.
  private let unplugged: [String: Any] = [
    "Type": "InternalBattery", "Current Capacity": 76, "Max Capacity": 100, "Is Charging": false,
    "Power Source State": "Battery Power", "Time to Empty": 1200, "Time to Full Charge": 0,
  ]
  private let gauge: [String: Any] = [
    "Amperage": NSNumber(value: UInt64(18_446_744_073_709_550_499)), "Voltage": 12031, "CycleCount": 390,
    "AvgTimeToEmpty": 172, "AvgTimeToFull": 65535, "AdapterDetails": ["FamilyCode": 0],
    "PowerTelemetryData": [
      "SystemLoad": 14314, "SystemPowerIn": 0, "BatteryPower": NSNumber(value: UInt64(18_446_744_073_709_537_302)),
    ],
    "BatteryData": ["DesignCapacity": 5760, "NominalChargeCapacity": 4906, "AppleRawMaxCapacity": 4762],
  ]
  private let pack: [String: Any] = ["Temperature": 4269]

  // MARK: Reading

  func testRealFiguresOnBattery() throws {
    let reading = try XCTUnwrap(BatteryReading(source: unplugged, gauge: gauge, pack: pack))
    XCTAssertEqual(reading.percent, 76)
    XCTAssertFalse(reading.pluggedIn)
    XCTAssertEqual(try XCTUnwrap(reading.batteryWatts), -14.314, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(reading.systemWatts), 14.314, accuracy: 0.001)
    XCTAssertEqual(reading.temperature, 42.69)
    XCTAssertEqual(reading.cycles, 390)
    XCTAssertEqual(reading.capacity, 4906)
    XCTAssertEqual(reading.health, 85)
    XCTAssertEqual(reading.minutesLeft, 172)
    XCTAssertNil(reading.minutesToFull)
    XCTAssertNil(reading.adapterRating)
  }

  func testOlderMacsKeepTheirFiguresElsewhere() throws {
    let reading = try XCTUnwrap(BatteryReading(
      source: unplugged,
      gauge: [
        "Amperage": NSNumber(value: Int64(-1000)), "Voltage": 12000, "Temperature": 3050, "DesignCapacity": 5000,
        "AppleRawMaxCapacity": 4500, "AvgTimeToEmpty": 65535,
      ], pack: [:]))
    XCTAssertEqual(try XCTUnwrap(reading.batteryWatts), -12, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(reading.systemWatts), 12, accuracy: 0.001)
    XCTAssertEqual(reading.temperature, 30.5)
    XCTAssertEqual(reading.health, 90)
    XCTAssertEqual(reading.minutesLeft, 1200, "Falls back on macOS’s own estimate")
    let bare = try XCTUnwrap(BatteryReading(source: unplugged, gauge: [:], pack: [:]))
    XCTAssertNil(bare.systemWatts)
    XCTAssertNil(bare.health)
    XCTAssertNil(bare.temperature)
    XCTAssertNil(BatteryReading(source: [:], gauge: [:], pack: [:]))
  }

  private func plugged(charging: Bool, percent: Int = 60, amps: Int64, load: Int, input: Int, battery: Int64) throws -> BatteryReading {
    var source = unplugged
    source["Power Source State"] = "AC Power"
    source["Is Charging"] = charging
    source["Current Capacity"] = percent
    return try XCTUnwrap(BatteryReading(
      source: source,
      gauge: [
        "Amperage": NSNumber(value: amps), "Voltage": 12500, "AvgTimeToFull": 80, "AdapterDetails": ["Watts": 70],
        "PowerTelemetryData": ["SystemLoad": load, "SystemPowerIn": input, "BatteryPower": NSNumber(value: battery)],
      ], pack: [:]))
  }

  func testPluggedIn() throws {
    let reading = try plugged(charging: true, amps: 2400, load: 9000, input: 39000, battery: 30000)
    XCTAssertEqual(reading.batteryWatts, 30)
    XCTAssertEqual(reading.adapterRating, 70)
    XCTAssertEqual(reading.minutesToFull, 80)
    XCTAssertNil(reading.minutesLeft)
    XCTAssertEqual(PowerFlow.flows(reading), [
      .init(from: .adapter, to: .mac, watts: 9), .init(from: .adapter, to: .battery, watts: 30),
    ])
  }

  func testTheMinuteAfterPluggingInHasNoWrongFigures() throws {
    // macOS says charging at once, while the chip still reports the draw from before.
    let stale = try plugged(charging: true, amps: -1200, load: 14000, input: 0, battery: -14000)
    XCTAssertNil(stale.batteryWatts)
    XCTAssertNil(stale.systemWatts)
    XCTAssertFalse(stale.batteryHelps)
    XCTAssertNil(try XCTUnwrap(BatteryReading(source: unplugged, gauge: ["Amperage": 2000, "Voltage": 12000], pack: [:])).systemWatts)
  }

  func testTheLimitInMacOS() throws {
    let charging = try plugged(charging: true, amps: 2400, load: 9000, input: 39000, battery: 30000)
    XCTAssertEqual(charging.limited(to: 80).minutesToFull, 40, "Half of the way to full")
    XCTAssertEqual(charging.limited(to: 100), charging)
    XCTAssertEqual(charging.limited(to: nil), charging)
    let paused = try plugged(charging: false, percent: 78, amps: 0, load: 9000, input: 9500, battery: 0)
    XCTAssertTrue(paused.limited(to: 80).isHeld)
    XCTAssertFalse(paused.isHeld)
    XCTAssertFalse(try plugged(charging: false, percent: 60, amps: 0, load: 9000, input: 9500, battery: 0).limited(to: 80).isHeld)
  }

  /// This Mac, whatever it is.
  func testReadsThisMac() async throws {
    guard let reading = BatteryReading.read() else { throw XCTSkip("No battery here.") }
    XCTAssertTrue((0...100).contains(reading.percent))
    XCTAssertTrue((reading.systemWatts ?? 10) > 0)
    XCTAssertTrue((reading.health ?? 90) > 30)
    let began = Date()
    for _ in 0..<100 { _ = BatteryReading.read() }
    let each = Date().timeIntervalSince(began) * 10
    let limit = await MacChargeLimit.read()
    print("BATTERY \(reading)\nBATTERY limit \(limit.map(String.init) ?? "none"), \(each) ms a reading")
    XCTAssertLessThan(each, 20)
  }

  // MARK: Words

  private func sample(_ change: (inout BatteryReading) -> Void) -> BatteryReading {
    var reading = BatteryReading()
    change(&reading)
    return reading
  }

  func testTheStoryFitsTheState() {
    func check(_ expected: String, line: UInt = #line, awake: Bool = false, _ change: (inout BatteryReading) -> Void) {
      XCTAssertEqual(BatteryStory.tell(sample(change), keptAwake: awake), expected, line: line)
    }
    check("Your Mac is running on its battery. At this pace it lasts about 2 hr 52 min.") { $0.percent = 76; $0.minutesLeft = 172 }
    check("Your Mac is running on its battery.") { $0.percent = 76 }
    check("Your Mac is running on its battery. The charge is getting low. Low Power Mode is on.") {
      $0.percent = 18; $0.minutesLeft = 40; $0.lowPower = true
    }
    check("Your Mac is running on its battery. The charge is very low, so plug in soon.") { $0.percent = 9 }
    check("The power adapter is running your Mac and charging the battery. About 45 min to a full charge.") {
      $0.percent = 60; $0.pluggedIn = true; $0.charging = true; $0.minutesToFull = 45
    }
    check("The power adapter is running your Mac and charging the battery. About 1 hr to the 80% limit set in macOS.") {
      $0.percent = 60; $0.pluggedIn = true; $0.charging = true; $0.minutesToFull = 60; $0.macLimit = 80
    }
    check("The power adapter is running your Mac and charging the battery. About 20 min to a full charge. It is past the 80% limit, which macOS allows now and then to keep its readings right.") {
      $0.percent = 90; $0.pluggedIn = true; $0.charging = true; $0.minutesToFull = 20; $0.macLimit = 80
    }
    check("The battery is full. Your Mac is running on the power adapter.") { $0.pluggedIn = true; $0.full = true }
    check("Charging is paused at the 80% limit set in macOS. Your Mac is running on the power adapter.") {
      $0.percent = 79; $0.pluggedIn = true; $0.macLimit = 80
    }
    check("Your Mac is running on the power adapter. The battery isn’t charging right now, which macOS does at times to protect it.") {
      $0.percent = 50; $0.pluggedIn = true
    }
    check("Your Mac needs more power than the adapter is giving, so the battery is helping.") {
      $0.percent = 50; $0.pluggedIn = true; $0.batteryWatts = -6
    }
    check("The battery is above the 80% limit set in macOS, so your Mac is using some of its charge first.") {
      $0.percent = 95; $0.pluggedIn = true; $0.batteryWatts = -9; $0.macLimit = 80
    }
    check(
      "Your Mac is running on its battery. The battery is warm at 43°C, which wears it out faster. Keep Awake is on, so your Mac won’t go to sleep by itself.",
      awake: true) { $0.percent = 76; $0.temperature = 42.7 }
  }

  func testTitlesAndFlows() {
    XCTAssertEqual(BatteryStory.title(sample { $0.percent = 50 }), "On battery")
    XCTAssertEqual(BatteryStory.title(sample { $0.pluggedIn = true; $0.percent = 80; $0.macLimit = 80 }), "Paused at the 80% limit")
    XCTAssertEqual(BatteryStory.time(60), "1 hr")
    XCTAssertEqual(BatteryStory.time(5), "5 min")
    XCTAssertEqual(PowerFlow.flows(sample { $0.systemWatts = 12 }), [.init(from: .battery, to: .mac, watts: 12)])
    // The adapter gives what the battery doesn’t.
    XCTAssertEqual(PowerFlow.flows(sample { $0.pluggedIn = true; $0.systemWatts = 40; $0.batteryWatts = -10 }), [
      .init(from: .adapter, to: .mac, watts: 30), .init(from: .battery, to: .mac, watts: 10),
    ])
  }

  // MARK: Notices

  private let all = BatteryRules(warnsWhenWarm: true, warnsWhenFull: true, remindsCharged: true, remindsDrained: true)

  func testRemindsOnceWhenChargingReachesTheLevel() {
    var watch = BatteryWatch()
    func step(_ percent: Int, charging: Bool = true, plugged: Bool = true, limit: Int? = nil) -> [BatteryNotice] {
      watch.notices(sample { $0.percent = percent; $0.pluggedIn = plugged; $0.charging = charging; $0.macLimit = limit }, rules: all, now: start)
    }
    XCTAssertEqual(step(78), [])
    XCTAssertEqual(step(80), [.charged(80)])
    XCTAssertEqual(step(81), [])
    // Slipping a little and topping up again is not news.
    XCTAssertEqual(step(75), [])
    XCTAssertEqual(step(80), [])
    // The next time it is plugged in, it is.
    XCTAssertEqual(step(79, charging: false, plugged: false), [])
    XCTAssertEqual(step(79), [])
    XCTAssertEqual(step(80), [.charged(80)])
    // macOS stops a little short of its own limit.
    XCTAssertEqual(step(60, charging: false, plugged: false), [])
    XCTAssertEqual(step(70, limit: 80), [])
    XCTAssertEqual(step(78, charging: false, limit: 80), [.charged(78)])
    XCTAssertEqual(step(78, charging: false, limit: 80), [])
  }

  func testNothingIsSaidAtTheStart() {
    var watch = BatteryWatch()
    XCTAssertEqual(watch.notices(sample { $0.percent = 95; $0.pluggedIn = true }, rules: all, now: start), [])
    watch = BatteryWatch()
    XCTAssertEqual(watch.notices(sample { $0.percent = 12 }, rules: all, now: start), [])
  }

  func testRemindsOnceWhenTheBatteryFalls() {
    var watch = BatteryWatch()
    func step(_ percent: Int, plugged: Bool = false) -> [BatteryNotice] {
      watch.notices(sample { $0.percent = percent; $0.pluggedIn = plugged }, rules: all, now: start)
    }
    XCTAssertEqual(step(22), [])
    XCTAssertEqual(step(19), [.drained(19)], "A step can skip the level itself")
    XCTAssertEqual(step(21), [])
    XCTAssertEqual(step(20), [])
    XCTAssertEqual(step(30, plugged: true), [])
    XCTAssertEqual(step(25), [])
    XCTAssertEqual(step(20), [.drained(20)])
  }

  func testWarmAndFullForLong() {
    var watch = BatteryWatch()
    func warm(_ celsius: Double) -> [BatteryNotice] {
      watch.notices(sample { $0.percent = 50; $0.temperature = celsius }, rules: all, now: start)
    }
    XCTAssertEqual(warm(39), [])
    XCTAssertEqual(warm(41), [.warm(41)])
    XCTAssertEqual(warm(39), [])
    XCTAssertEqual(warm(41), [], "Hovering around the mark is not news")
    XCTAssertEqual(warm(35), [])
    XCTAssertEqual(warm(40), [.warm(40)])

    func full(_ hours: Double, _ full: Bool = true) -> [BatteryNotice] {
      watch.notices(sample { $0.pluggedIn = true; $0.full = full }, rules: all, now: start + hours * 3600)
    }
    XCTAssertEqual(full(0), [])
    XCTAssertEqual(full(3.9), [])
    XCTAssertEqual(full(4), [.stillPluggedIn])
    XCTAssertEqual(full(9), [])
    XCTAssertEqual(full(10, false), [])
    XCTAssertNil(watch.fullSince)
    XCTAssertEqual(full(11), [])
    XCTAssertEqual(full(15), [.stillPluggedIn])
  }

  func testNoticesAreOffUntilChosen() {
    var watch = BatteryWatch()
    for percent in [79, 80, 100] {
      XCTAssertEqual(watch.notices(sample { $0.percent = percent; $0.pluggedIn = true; $0.charging = true; $0.temperature = 45 }, rules: .init(), now: start), [])
    }
    var rules = BatteryRules()
    rules.warnsWhenWarm = true
    XCTAssertEqual(watch.notices(sample { $0.temperature = 45 }, rules: rules, now: start), [.warm(45)])
  }

  // MARK: History

  private func folder() -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "battery-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }

  func testHistoryKeepsADayAtFiveMinutes() {
    let folder = folder()
    var history = BatteryHistory(folder: folder, now: start)
    XCTAssertTrue(history.add(sample { $0.percent = 80 }, now: start))
    XCTAssertFalse(history.add(sample { $0.percent = 79 }, now: start + 60))
    XCTAssertTrue(history.add(sample { $0.percent = 79; $0.pluggedIn = true }, now: start + 90), "The cable going in is always kept")
    XCTAssertTrue(history.add(sample { $0.percent = 82; $0.pluggedIn = true }, now: start + 400))
    history.save()
    XCTAssertEqual(BatteryHistory(folder: folder, now: start + 400).samples, history.samples)
    XCTAssertEqual(BatteryHistory(folder: folder, now: start + 90_000).samples, [])
    for step in 1...400 { history.add(sample { $0.pluggedIn = true }, now: start + 400 + Double(step) * 300) }
    XCTAssertLessThanOrEqual(history.samples.count, 289)
    // A clock set back starts afresh instead of waiting to catch up.
    XCTAssertTrue(history.add(sample { $0.percent = 50 }, now: start))
    XCTAssertEqual(history.samples.map(\.percent), [50])
  }

  // MARK: The controller

  @MainActor private func controller(_ reading: BatteryReading?, limit: Int? = nil, samples: [(Double, Int, Bool)] = []) throws
    -> (BatteryController, () -> Int)
  {
    let name = "battery-tests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    defaults.set(false, forKey: "batteryMenuBar")
    let folder = folder()
    var history = BatteryHistory(folder: folder)
    for (hours, percent, plugged) in samples {
      history.add(sample { $0.percent = percent; $0.pluggedIn = plugged }, now: Date() - hours * 3600)
    }
    var count = 0
    let battery = BatteryController(
      defaults: defaults, history: history, read: { count += 1; return reading }, readLimit: { limit })
    return (battery, { count })
  }

  @MainActor func testSamplesOnlyWhileSeen() throws {
    let (battery, reads) = try controller(sample { $0.percent = 50 })
    battery.setEnabled(true)
    XCTAssertFalse(battery.isSampling)
    let idle = reads()
    RunLoop.current.run(until: Date() + 2.6)
    XCTAssertLessThanOrEqual(reads() - idle, 1, "Only a notice from macOS may read it")
    battery.setVisible(true, "panel")
    battery.setVisible(true, "page")
    XCTAssertTrue(battery.isSampling)
    let before = reads()
    RunLoop.current.run(until: Date() + 3)
    XCTAssertGreaterThan(reads(), before)
    battery.setVisible(false, "panel")
    XCTAssertTrue(battery.isSampling)
    battery.setVisible(false, "page")
    XCTAssertFalse(battery.isSampling)
    battery.setEnabled(false)
  }

  @MainActor func testTheLimitInMacOSIsPickedUp() throws {
    let (battery, _) = try controller(sample { $0.percent = 79; $0.pluggedIn = true }, limit: 80)
    battery.setVisible(true, "page")
    RunLoop.current.run(until: Date() + 0.3)
    XCTAssertEqual(battery.reading?.macLimit, 80)
    battery.setVisible(false, "page")
  }

  @MainActor func testAMacWithoutABattery() throws {
    let (battery, _) = try controller(nil)
    battery.setEnabled(true)
    battery.setVisible(true, "page")
    XCTAssertNil(battery.reading)
    battery.setVisible(false, "page")
    battery.setEnabled(false)
  }

  // MARK: Drawing

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawBattery`
  @MainActor func testDrawBattery() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String) throws {
      for dark in [false, true] {
        let host = NSHostingView(rootView: view
          .background(Color(nsColor: .windowBackgroundColor))
          .environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(
          contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
          backing: .buffered, defer: false)
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = host
        var rendered: NSBitmapImageRep?
        appearance.performAsCurrentDrawingAppearance {
          host.layoutSubtreeIfNeeded()
          guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
          host.cacheDisplay(in: host.bounds, to: bitmap)
          rendered = bitmap
        }
        let bitmap = try XCTUnwrap(rendered)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: folder).appending(path: "battery-\(name)-\(dark ? "dark" : "light").png"))
      }
    }
    let day: [(Double, Int, Bool)] = [
      (23, 64, false), (21, 48, false), (19, 31, false), (18, 24, true), (17.2, 58, true), (16.5, 80, true), (12, 79, true),
      (8, 80, false), (6, 66, false), (5, 52, false), (4, 41, true), (3, 78, true), (2, 88, false), (0.2, 77, false), (0, 76, false),
    ]
    func panel(_ name: String, limit: Int? = nil, height: CGFloat = 660, remind: Bool = false, _ change: (inout BatteryReading) -> Void) throws {
      var reading = sample(change)
      (reading.cycles, reading.capacity, reading.designCapacity) = (390, 4906, 5760)
      let (battery, _) = try controller(reading, limit: limit, samples: day)
      battery.rules.remindsCharged = remind
      battery.setVisible(true, "panel")
      RunLoop.current.run(until: Date() + 0.2)
      try draw(BatteryPanelView(battery: battery).padding(20), CGSize(width: 370, height: height), name)
      if name == "charging" { try draw(BatteryPage(battery: battery), CGSize(width: 760, height: 1360), "page") }
      battery.setVisible(false, "panel")
    }
    try panel("unplugged") { $0.percent = 76; $0.temperature = 31.4; $0.systemWatts = 14.3; $0.batteryWatts = -14.3; $0.minutesLeft = 172 }
    try panel("charging", limit: 80, remind: true) {
      $0.percent = 52; $0.pluggedIn = true; $0.charging = true; $0.temperature = 33.8; $0.systemWatts = 9.2
      $0.batteryWatts = 31.5; $0.minutesToFull = 80; $0.adapterRating = 70
    }
    try panel("full", remind: true) {
      $0.percent = 100; $0.pluggedIn = true; $0.full = true; $0.temperature = 30.2; $0.systemWatts = 7.8; $0.batteryWatts = 0; $0.adapterRating = 70
    }
    try panel("warm", limit: 80) {
      $0.percent = 18; $0.temperature = 42.7; $0.systemWatts = 24.1; $0.batteryWatts = -24.1; $0.minutesLeft = 31; $0.lowPower = true
    }
    let icons = [
      sample { $0.percent = 100 }, sample { $0.percent = 52 }, sample { $0.percent = 8 },
      sample { $0.percent = 52; $0.pluggedIn = true; $0.charging = true }, sample { $0.percent = 100; $0.pluggedIn = true },
    ]
    try draw(
      VStack(spacing: 16) {
        HStack(spacing: 14) { ForEach(0..<5) { Image(nsImage: BatteryController.icon(icons[$0])) } }.foregroundStyle(.primary)
        BatteryBannerView(notice: .charged(80), close: {})
        BatteryBannerView(notice: .warm(42.7), close: {})
        HStack(spacing: 30) {
          UtilityLockup(tool: .battery, state: .available, open: {}, perform: {})
          ToolArtwork(tool: .battery, spread: true, scanning: false)
        }
      }.padding(20), CGSize(width: 640, height: 420), "pieces")
  }
}
