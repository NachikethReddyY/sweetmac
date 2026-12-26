import XCTest

@testable import Sweetmac

/// Keeping awake against a stand-in for this Mac: nothing here touches power settings or the pointer.
@MainActor final class KeepAwakeTests: XCTestCase {
  private final class Mac {
    var pluggedIn = true
    var battery = 100
    var now = Date(timeIntervalSince1970: 1_000_000)
    var disabled = false
    var allows = true
    var scripts: [String] = []
    var waiting: [@MainActor () -> Void] = []
    let flags = FileManager.default.temporaryDirectory.appending(path: "lid-\(UUID().uuidString)")

    var system: AwakeSystem {
      AwakeSystem(
        power: { (self.pluggedIn, self.battery) }, now: { self.now }, sleepDisabled: { self.disabled },
        admin: { script, _, done in
          self.scripts.append(script)
          if self.allows { self.disabled = script.contains("disablesleep 1 ||") }
          MainActor.assumeIsolated { done(self.allows) }
        },
        later: { _, work in self.waiting.append(work) }, flags: flags)
    }

    var flagged: Bool { !((try? FileManager.default.contentsOfDirectory(atPath: flags.path)) ?? []).isEmpty }
    /// What the watcher does once its flag has gone.
    @MainActor func watch() { if !flagged { disabled = false } }
    @MainActor func pass() {
      let work = waiting
      waiting = []
      work.forEach { $0() }
    }
  }

  private var suite = ""
  private var defaults: UserDefaults!

  override func setUp() {
    suite = "awake-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() { defaults.removePersistentDomain(forName: suite) }

  private func awake(_ mac: Mac) -> KeepAwake {
    let awake = KeepAwake(defaults: defaults, system: mac.system, nudge: PointerNudge(input: Hand().input))
    awake.setEnabled(true)
    return awake
  }

  private func assertRestores(_ mac: Mac, _ awake: KeepAwake, by end: () -> Void, line: UInt = #line) {
    awake.setLid(true)
    XCTAssertEqual(awake.lid, .on, line: line)
    XCTAssertTrue(mac.disabled && mac.flagged, line: line)
    end()
    XCTAssertEqual(awake.lid, .off, line: line)
    XCTAssertFalse(mac.flagged, line: line)
    mac.watch()
    mac.pass()
    XCTAssertFalse(mac.disabled || awake.stuck, line: line)
    XCTAssertFalse(defaults.bool(forKey: "awakeLidOwed") && awake.lid == .off && !mac.waiting.isEmpty, line: line)
  }

  func testSleepComesBackHoweverTheSessionEnds() {
    let mac = Mac()
    let awake = awake(mac)
    assertRestores(mac, awake) { awake.stop() }
    assertRestores(mac, awake) { awake.setLid(false) }
    awake.stop()
    awake.start(minutes: 15)
    assertRestores(mac, awake) {
      mac.now += 901
      awake.hold(.focus, true)
      awake.hold(.focus, false)
    }
    awake.start()
    assertRestores(mac, awake) {
      (mac.pluggedIn, mac.battery) = (false, 20)
      awake.rules.batteryLimit = 25
    }
    (mac.pluggedIn, mac.battery) = (true, 100)
    assertRestores(mac, awake) { awake.setEnabled(false) }
    assertRestores(mac, awake) {
      awake.terminate()
    }
  }

  func testLidNeedsBatteryAndPermission() {
    let mac = Mac()
    let awake = awake(mac)
    defer { awake.stop() }
    (mac.pluggedIn, mac.battery) = (false, 10)
    awake.setLid(true)
    XCTAssertTrue(mac.scripts.isEmpty)
    XCTAssertNotNil(awake.problem)
    mac.pluggedIn = true
    mac.allows = false
    awake.setLid(true)
    XCTAssertEqual(awake.lid, .off)
    XCTAssertFalse(mac.flagged)
    mac.pass()
    XCTAssertFalse(defaults.bool(forKey: "awakeLidOwed"))
    // Someone else's setting is left alone, and never restored.
    mac.disabled = true
    mac.scripts = []
    awake.setLid(true)
    awake.stop()
    mac.pass()
    XCTAssertTrue(mac.disabled && mac.scripts.isEmpty)
  }

  func testTheNextLaunchRestoresWhatWasLeftOff() {
    let mac = Mac()
    mac.disabled = true
    defaults.set(true, forKey: "awakeLidOwed")
    mac.allows = false
    let awake = KeepAwake(defaults: defaults, system: mac.system)
    awake.recover()
    mac.pass()
    XCTAssertTrue(awake.stuck)
    XCTAssertEqual(mac.scripts, [LidClosed.restore()])
    mac.allows = true
    awake.restoreSleep()
    XCTAssertFalse(mac.disabled || awake.stuck || defaults.bool(forKey: "awakeLidOwed"))
  }

  /// The real watcher, run unprivileged against a `pmset` that only writes down what it was told.
  func testTheWatcherRestoresWhenTheFlagGoesOrTheAppDies() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "it's \(UUID().uuidString)")
    let flags = folder.appending(path: "flags")
    try FileManager.default.createDirectory(at: flags, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = folder.appending(path: "log")
    let pmset = folder.appending(path: "pmset")
    try "#!/bin/sh\necho \"$3\" >> \(LidClosed.quoted(log.path))\n".write(to: pmset, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pmset.path)
    func said() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
    func start(_ flag: URL, app: Int32) throws {
      try Data().write(to: flag)
      _ = AwakeSystem.run("/bin/sh", ["-c", LidClosed.script(flag: flag, app: app, pmset: pmset.path, every: 0.1)])
    }
    func settle() { Thread.sleep(forTimeInterval: 0.6) }

    let flag = flags.appending(path: "one")
    try start(flag, app: getpid())
    settle()
    XCTAssertEqual(said(), "1\n")
    try FileManager.default.removeItem(at: flag)
    settle()
    XCTAssertEqual(said(), "1\n0\n")

    try FileManager.default.removeItem(at: log)
    let app = Process()
    app.executableURL = URL(fileURLWithPath: "/bin/sleep")
    app.arguments = ["60"]
    try app.run()
    try start(flag, app: app.processIdentifier)
    app.terminate()
    app.waitUntilExit()
    settle()
    XCTAssertEqual(said(), "1\n0\n")
  }

  private final class Hand {
    var idle: TimeInterval = 1000
    var down = false
    var locked = false
    var trusted = true
    var moves = 0
    var waits: [TimeInterval] = []
    var next: (@MainActor () -> Void)?

    var input: PointerNudge.Input {
      .init(
        idle: { self.idle }, buttonDown: { self.down }, locked: { self.locked }, trusted: { self.trusted },
        move: { self.moves += 1 },
        later: { seconds, work in
          self.waits.append(seconds)
          self.next = work
          return { self.next = nil }
        })
    }

    @MainActor func fire() {
      let work = next
      next = nil
      work?()
    }
  }

  func testThePointerMovesOnlyWhenAway() {
    let hand = Hand()
    let nudge = PointerNudge(input: hand.input)
    nudge.set(every: 5)
    XCTAssertEqual(nudge.every, 30)
    nudge.set(every: 120)
    hand.idle = 20
    hand.fire()
    XCTAssertEqual(hand.moves, 0)
    XCTAssertEqual(hand.waits.last, 100)
    hand.idle = 130
    hand.down = true
    hand.fire()
    hand.down = false
    hand.locked = true
    hand.fire()
    hand.locked = false
    hand.trusted = false
    hand.fire()
    XCTAssertEqual(hand.moves, 0)
    hand.trusted = true
    hand.fire()
    XCTAssertEqual(hand.moves, 1)
    nudge.set(every: nil)
    XCTAssertNil(hand.next)
  }

  func testTheNudgeRunsOnlyWhileKeptAwakeByChoice() {
    let hand = Hand()
    let nudge = PointerNudge(input: hand.input)
    let awake = KeepAwake(defaults: defaults, system: Mac().system, nudge: nudge)
    awake.setEnabled(true)
    awake.rules.nudge = true
    XCTAssertNil(nudge.every)
    awake.hold(.recording, true)
    XCTAssertNil(nudge.every)
    awake.hold(.recording, false)
    awake.start(minutes: 90)
    XCTAssertEqual(nudge.every, 240)
    XCTAssertEqual(awake.brief, "1 h 30 min left")
    awake.stop()
    XCTAssertNil(nudge.every)
  }

  func testOldSettingsAndTheLockDelayStillRead() throws {
    let old = #"{"displayMaySleep":true,"stopOnLowBattery":false,"whilePluggedIn":false,"withExternalDisplay":false,"apps":["a"]}"#
    let rules = try JSONDecoder().decode(AwakeRules.self, from: Data(old.utf8))
    XCTAssertEqual(rules.apps, ["a"])
    XCTAssertTrue(rules.displayMaySleep)
    XCTAssertEqual(rules.batteryLimit, 20)
    XCTAssertEqual(LockDelay.parse("x screenLock delay is 300 seconds"), .after(300))
    XCTAssertEqual(LockDelay.parse("screenLock delay is immediate"), .immediately)
    XCTAssertEqual(LockDelay.parse("screenLock is off"), .never)
    XCTAssertTrue(LidClosed.disabled(in: "System-wide power settings:\n SleepDisabled\t\t1\n"))
  }
}
