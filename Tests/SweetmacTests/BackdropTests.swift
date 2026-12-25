import AppKit
import SwiftUI
import XCTest

@testable import Sweetmac

final class BackdropTests: XCTestCase {
  private typealias Seen = BackdropRules.Seen
  private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)

  private func window(
    _ id: Int, _ pid: pid_t, _ app: String, _ frame: CGRect = CGRect(x: 100, y: 100, width: 600, height: 400), layer: Int = 0,
    strip: Bool = false
  ) -> Seen { Seen(id: id, pid: pid, app: app, frame: frame, layer: layer, strip: strip) }

  private func at(_ x: CGFloat, _ y: CGFloat = 80) -> CGRect { CGRect(x: x, y: y, width: 500, height: 400) }

  private func decide(
    _ windows: [Seen], pid: pid_t = 1, screens: [CGRect]? = nil, each: Bool = true, _ options: BackdropRules.Options = .init()
  ) -> BackdropRules.Decision {
    BackdropRules.decide(
      windows, pid: pid, screens: (screens ?? [screen]).map { .init(frame: $0, top: 33) }, each: each, options: options)
  }

  // MARK: Order

  func testCoverGoesBehindTheFrontWindow() {
    let windows = [window(10, 1, "a", at(0)), window(11, 1, "a", at(300)), window(20, 2, "b", at(600))]
    XCTAssertEqual(decide(windows), .init(covers: [0: .init(below: 10, frame: screen)]))
    // Another app's window on top of it stays as it is until that app is used.
    XCTAssertEqual(decide(windows, pid: 2).covers[0]?.below, 20)
  }

  func testTinyHelperIsNotTheFrontWindow() {
    let windows = [window(9, 1, "a", CGRect(x: 0, y: 0, width: 60, height: 44)), window(10, 1, "a")]
    XCTAssertEqual(decide(windows).covers[0]?.below, 10)
  }

  func testAppWideCoversWhatIsBetween() {
    let windows = [window(10, 1, "a", at(0)), window(20, 2, "b", at(300)), window(11, 1, "a", at(600)), window(30, 3, "c", at(900))]
    let decision = decide(windows, .init(appWide: true))
    XCTAssertEqual(decision.covers[0]?.below, 11)
    XCTAssertEqual(decision.patches, [20])
  }

  func testHiddenBetweenNeedsNoPatch() {
    let windows = [window(10, 1, "a", at(0)), window(20, 2, "b", CGRect(x: 50, y: 120, width: 200, height: 200)), window(11, 1, "a", at(600))]
    XCTAssertEqual(decide(windows, .init(appWide: true)).patches, [])
  }

  func testGroupsStayTogether() {
    let windows = [window(10, 1, "editor", at(0)), window(20, 2, "simulator", at(400)), window(30, 3, "mail", at(800))]
    let options = BackdropRules.Options(groups: [["editor", "simulator"], ["mail", "calendar"]])
    XCTAssertEqual(decide(windows, options).covers[0]?.below, 20)
    XCTAssertEqual(decide(windows, pid: 3, options).covers[0]?.below, 30)
  }

  func testIgnoredApps() {
    let windows = [window(10, 1, "a", at(0)), window(20, 2, "b", at(300)), window(30, 3, "player", at(600))]
    let options = BackdropRules.Options(ignored: ["player"])
    XCTAssertEqual(decide(windows, options), .init(covers: [0: .init(below: 30, frame: screen)], patches: [20]))
    XCTAssertEqual(decide(windows, pid: 3, options), .init())
  }

  func testPromptsAreNeverCovered() {
    let windows = [window(10, 1, "a", at(0)), window(20, 2, "b", at(300)), window(30, 3, "com.apple.UserNotificationCenter", at(600))]
    XCTAssertEqual(decide(windows).covers[0]?.below, 30)
    // Even behind more windows than there are patches for.
    let many = [windows[0]] + (0..<9).map { window(40 + $0, 4, "d", at(CGFloat($0) * 60, 300)) } + [windows[2]]
    let decision = decide(many)
    XCTAssertEqual(decision.covers[0]?.below, 30)
    XCTAssertEqual(decision.patches.count, BackdropRules.mostPatches)
  }

  func testFarBackWindowsAreGivenUpRatherThanManyPatches() {
    let between = (0..<9).map { window(40 + $0, 4, "d", at(CGFloat($0) * 60, 300)) }
    let windows = [window(10, 1, "a", at(0))] + between + [window(11, 1, "a", at(900))]
    XCTAssertEqual(decide(windows, .init(appWide: true)), .init(covers: [0: .init(below: 10, frame: screen)]))
  }

  func testSheetKeepsItsWindow() {
    let parent = CGRect(x: 100, y: 100, width: 800, height: 600)
    let windows = [window(12, 1, "a", CGRect(x: 300, y: 150, width: 400, height: 300)), window(10, 1, "a", parent), window(11, 1, "a", at(500))]
    XCTAssertEqual(decide(windows).covers[0]?.below, 10)
  }

  func testNothingToCover() {
    XCTAssertEqual(decide([window(20, 2, "b")]), .init(), "the desktop is in use")
    XCTAssertEqual(decide([]), .init())
    let full = window(10, 1, "a", CGRect(x: 0, y: 33, width: 1470, height: 923))
    XCTAssertEqual(decide([full, window(20, 2, "b")]), .init(), "full screen")
    XCTAssertNotEqual(decide([window(10, 1, "a", CGRect(x: 0, y: 33, width: 1470, height: 850))]), .init())
  }

  // MARK: Screens and Stage Manager

  func testScreens() {
    let second = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
    let windows = [window(10, 1, "a", at(0)), window(20, 2, "b", at(1600)), window(21, 2, "b", at(2000)), window(30, 3, "c", at(700))]
    let each = decide(windows, screens: [screen, second])
    XCTAssertEqual(each.covers, [0: .init(below: 10, frame: screen), 1: .init(below: 20, frame: second)])
    let all = decide(windows, screens: [screen, second], each: false)
    XCTAssertEqual(all.covers, [0: .init(below: 10, frame: screen), 1: .init(below: 10, frame: second)])
    // A full screen window leaves only its own screen alone.
    let full = window(10, 1, "a", screen)
    XCTAssertEqual(decide([full, windows[1]], screens: [screen, second], each: false).covers.keys.sorted(), [1])
  }

  func testStageManagerStrip() {
    let thumbs = [window(50, 9, "wm", CGRect(x: 12, y: 200, width: 150, height: 110), layer: 0, strip: true),
      window(51, 9, "wm", CGRect(x: 12, y: 400, width: 160, height: 110), layer: 0, strip: true)]
    let windows = thumbs + [window(10, 1, "a", at(500))]
    let left = decide(windows)
    XCTAssertEqual(left.covers[0]?.frame, CGRect(x: 180, y: 0, width: 1290, height: 956))
    XCTAssertEqual(left.patches, [])
    let covered = decide(windows, .init(blursStrip: true))
    XCTAssertEqual(covered, .init(covers: [0: .init(below: 10, frame: screen)], patches: [50, 51]))
    let right = BackdropRules.trim(screen, around: [CGRect(x: 1300, y: 200, width: 150, height: 100)])
    XCTAssertEqual(right, CGRect(x: 0, y: 0, width: 1292, height: 956))
  }

  func testPlaced() {
    XCTAssertTrue(BackdropRules.isPlaced(99, below: 10, in: [10, 98, 99, 20], covers: [98, 99]))
    XCTAssertFalse(BackdropRules.isPlaced(99, below: 10, in: [10, 20, 99], covers: [98, 99]))
    XCTAssertFalse(BackdropRules.isPlaced(99, below: 10, in: [99, 10], covers: [99]))
    XCTAssertFalse(BackdropRules.isPlaced(99, below: 10, in: [99, 20], covers: [99]))
  }

  // MARK: Shake

  /// A pointer path at 60 readings a second.
  private func shakes(
    _ detector: inout ShakeDetector, from start: TimeInterval = 0, seconds: Double, _ path: (Double) -> CGPoint
  ) -> Int {
    stride(from: 0, to: seconds, by: 1.0 / 60).reduce(0) { count, time in
      detector.moved(to: path(time), at: start + time) ? count + 1 : count
    }
  }
  private func sweep(_ width: Double, _ turns: Double, tilt: Double = 0.1) -> (Double) -> CGPoint {
    { CGPoint(x: 500 + width / 2 * sin($0 * .pi * turns), y: 400 + width / 2 * tilt * sin($0 * .pi * turns)) }
  }

  func testShakeCountsOnce() {
    var detector = ShakeDetector(sensitivity: 0.5)
    XCTAssertEqual(shakes(&detector, seconds: 3.4, sweep(320, 9)), 1)
    // Resting and shaking again is another one.
    XCTAssertEqual(shakes(&detector, from: 4.5, seconds: 1, sweep(320, 9)), 1)
  }

  func testOrdinaryMovementIsNotAShake() {
    for sensitivity in [0, 0.5, 1] {
      func count(_ seconds: Double, _ path: (Double) -> CGPoint) -> Int {
        var detector = ShakeDetector(sensitivity: sensitivity)
        return shakes(&detector, seconds: seconds, path)
      }
      XCTAssertEqual(count(0.3) { CGPoint(x: $0 * 5000, y: 300) }, 0, "one flick across")
      XCTAssertEqual(count(5, sweep(700, 2.5)), 0, "to and fro between two places")
      XCTAssertEqual(count(3, sweep(40, 12)), 0, "a tremble")
      XCTAssertEqual(count(3) { CGPoint(x: 500 + 150 * cos($0 * 25), y: 400 + 150 * sin($0 * 25)) }, 0, "circles")
      XCTAssertEqual(count(3) { CGPoint(x: 500, y: 400 + 200 * sin($0 * 25)) }, 0, "up and down")
    }
    // Two quick corrections after overshooting a button.
    var detector = ShakeDetector(sensitivity: 1)
    let turns: [CGFloat] = [0, 200, 420, 640, 560, 480, 560, 600, 590, 590, 590]
    XCTAssertFalse(turns.enumerated().contains { detector.moved(to: CGPoint(x: $1, y: 300), at: Double($0) * 0.03) })
  }

  func testSensitivity() {
    func count(_ sensitivity: Double, _ width: Double) -> Int {
      var detector = ShakeDetector(sensitivity: sensitivity)
      return shakes(&detector, seconds: 1, sweep(width, 8))
    }
    XCTAssertEqual(count(1, 110), 1)
    XCTAssertEqual(count(0.5, 110), 0)
    XCTAssertEqual(count(0.5, 200), 1)
    XCTAssertEqual(count(0, 170), 0)
    XCTAssertEqual(count(0, 400), 1)
  }

  func testWhoseShake() {
    func meaning(_ held: NSEvent.ModifierFlags, _ toggle: ShakeKey = .none, orbit: Bool = false) -> ShakeMeaning? {
      ShakeDetector.meaning(held: held, toggle: toggle, peek: .shift, orbitTakesPlain: orbit)
    }
    XCTAssertEqual(meaning([]), .toggle)
    XCTAssertEqual(meaning([.capsLock]), .toggle)
    XCTAssertEqual(meaning(.shift), .peek)
    XCTAssertNil(meaning([.shift, .command]))
    XCTAssertNil(meaning([], orbit: true), "Orbit answers plain shakes")
    XCTAssertEqual(meaning(.control, .control, orbit: true), .toggle)
    XCTAssertNil(meaning([], .control))
  }

  // MARK: Settings

  @MainActor func testSettingsAreKept() throws {
    let name = "backdrop-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = BackdropStore(defaults: defaults)
    XCTAssertEqual(store.mode, .balanced)
    XCTAssertTrue(store.isStandard)
    store.mode = .deep
    store.look.blur = 0.3
    store.mode = .light
    XCTAssertEqual(store.look, BackdropMode.light.standard, "each mode has its own")
    store.mode = .deep
    store.screens = .all
    store.muted = true
    XCTAssertTrue(store.toggleIgnored("player"))
    store.groups = [BackdropGroup(apps: ["editor"])]
    store.add("simulator", to: store.groups[0].id)
    store.add("simulator", to: store.groups[0].id)

    let again = BackdropStore(defaults: defaults)
    XCTAssertEqual(again.look.blur, 0.3)
    XCTAssertEqual(again.screens, .all)
    XCTAssertTrue(again.muted)
    XCTAssertEqual(again.ignored, ["player"])
    XCTAssertEqual(again.groups.map(\.apps), [["editor", "simulator"]])
    XCTAssertEqual(again.options.groups, [["editor", "simulator"]])
    again.resetLook()
    XCTAssertTrue(again.isStandard)
    XCTAssertFalse(again.toggleIgnored("player"))
    again.remove("editor", from: again.groups[0].id)
    again.remove("simulator", from: again.groups[0].id)
    XCTAssertEqual(again.groups, [])
  }

  @MainActor func testShakeKeysDiffer() throws {
    let name = "backdrop-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = BackdropStore(defaults: defaults)
    store.toggleKey = .shift
    XCTAssertEqual(store.peekKey, .none)
    store.peekKey = .shift
    XCTAssertEqual(store.toggleKey, .none)
  }

  func testModesAndReducedTransparency() {
    XCTAssertEqual(BackdropMode.light.next, .balanced)
    XCTAssertEqual(BackdropMode.deep.next, .light)
    let paint = BackdropPaint(look: BackdropMode.light.standard, tint: .shade, blur: .soft, muted: false).reduced()
    XCTAssertEqual(paint.look, BackdropLook(blur: 0, tint: 0.6, grain: 0))
  }

  /// Made but never put on screen.
  @MainActor func testPanelTakesNothing() {
    _ = NSApplication.shared
    let panel = BackdropPanel()
    XCTAssertTrue(panel.ignoresMouseEvents)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)
    XCTAssertEqual(panel.level, .normal)
    XCTAssertTrue(panel.collectionBehavior.contains(.transient))
    XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    XCTAssertFalse(panel.isVisible)
  }

  /// The other utilities' own standard keys, compared as key and modifiers.
  @MainActor func testShortcutsDoNotClash() throws {
    let name = "backdrop-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let own = BackdropController(defaults: defaults).shortcuts.map(\.keys.key)
    XCTAssertEqual(own.map(\.label), ["⌃⌥⌘F", "⌃⌥⌘M", "⌃⌥⌘E", "⌃⌥⌘C"])
    let others = [
      NoteShortcut.standard, FocusController.standardShortcut, OrbitController.standardShortcut,
      GlobalShortcut(id: 1, name: "clipboardShortcut", standard: GlobalShortcut.clipboard.key, defaults: defaults).key,
    ] + ShotCommand.allCases.compactMap(\.standard) + WindowCommand.builtIn.compactMap(\.standard)
    for key in own { XCTAssertFalse(others.contains { $0.key == key.key && $0.flags == key.flags }, key.label) }
  }

  // MARK: Pictures

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawBackdrop`
  @MainActor func testDrawBackdrop() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String) throws {
      for dark in [false, true] {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(
          contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: .borderless,
          backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: folder).appending(path: "backdrop-\(name)-\(dark ? "dark" : "light").png"))
        window.orderOut(nil)
      }
    }
    let name = "backdrop-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let controller = BackdropController(defaults: defaults)
    let store = controller.store
    let scene = CGSize(width: 640, height: 260)
    try draw(BackdropSample(store: store, softened: false), scene, "off")
    for mode in BackdropMode.allCases {
      store.mode = mode
      try draw(BackdropSample(store: store, front: mode == .deep ? .mail : .note), scene, mode.rawValue.lowercased())
    }
    store.mode = .balanced
    store.muted = true
    try draw(BackdropSample(store: store), scene, "muted")
    store.muted = false
    store.blur = .frosted
    try draw(BackdropSample(store: store), scene, "frosted")
    store.blur = .soft
    store.ignored = ["com.apple.finder", "com.apple.QuickTimePlayerX"]
    store.groups = [BackdropGroup(apps: ["com.apple.TextEdit", "com.apple.Preview"])]
    try draw(BackdropPage(controller: controller), CGSize(width: 720, height: 1860), "settings")
    try draw(UtilityIcon(tool: .backdrop, size: 96).padding(20), CGSize(width: 136, height: 136), "icon")
    try draw(ToolArtwork(tool: .backdrop, spread: false, scanning: false).padding(20), CGSize(width: 260, height: 160), "artwork")
  }
}
