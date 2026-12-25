import XCTest

@testable import Sweetmac

@MainActor final class DesktopWindowTests: XCTestCase {
  private let work = Desktop(name: "Work", apps: ["browser", "editor"])
  private let personal = Desktop(name: "Personal", apps: ["browser", "chat"])
  private var both: [Desktop] { [work, personal] }
  private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1243)

  private func frame(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 100, width: 800, height: 600) }

  private func window(
    _ id: CGWindowID, _ pid: pid_t = 1, _ app: String = "browser", on desktop: Desktop, tucked: Bool = false, shown: Bool = true
  ) -> DesktopWindow {
    DesktopWindow(
      id: id, pid: pid, app: app, title: "Window \(id)", frame: frame(CGFloat(id) * 10), desktop: desktop.id,
      tucked: tucked, shown: shown)
  }

  private func seen(_ window: DesktopWindow, at frame: CGRect? = nil) -> DesktopRules.Seen {
    .init(id: window.id, pid: window.pid, app: window.app, frame: frame ?? window.frame)
  }

  private let tuckedAt = CGRect(x: 1919, y: 1147, width: 800, height: 600)

  private func defaults() throws -> UserDefaults {
    let name = "desktop-windows-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    return defaults
  }

  // MARK: Switching

  func testASplitAppStaysWithOnlyItsOtherWindowsTucked() {
    let windows = [window(1, on: work), window(2, on: personal), window(3, 2, "editor", on: work), window(4, 3, "chat", on: personal)]
    let apps: [DesktopRules.App] = [.init(pid: 1, id: "browser"), .init(pid: 2, id: "editor"), .init(pid: 3, id: "chat")]
    let there = DesktopRules.plan(for: personal.id, desktops: both, windows: windows, apps: apps)
    XCTAssertEqual(there, .init(hide: [2], show: [1, 3], tuck: [1], restore: []))

    var after = windows
    after[0].tucked = true
    let back = DesktopRules.plan(for: work.id, desktops: both, windows: after, apps: apps)
    XCTAssertEqual(back, .init(hide: [3], show: [1, 2], tuck: [2], restore: [1]))
  }

  func testAnAppAllOnAnotherDesktopIsHiddenAndNothingMoves() {
    let windows = [window(1, on: personal), window(2, on: personal, tucked: true)]
    let plan = DesktopRules.plan(for: work.id, desktops: both, windows: windows, apps: [.init(pid: 1, id: "browser")])
    XCTAssertEqual(plan, .init(hide: [1]))
  }

  func testUnhidingASplitAppTucksItsOthersAgain() {
    let windows = [window(1, on: work), window(2, on: personal, tucked: true)]
    let app = { DesktopRules.App(pid: 1, id: "browser", hidden: $0) }
    XCTAssertEqual(DesktopRules.plan(for: work.id, desktops: both, windows: windows, apps: [app(true)]).tuck, [2])
    XCTAssertEqual(DesktopRules.plan(for: work.id, desktops: both, windows: windows, apps: [app(false)]).tuck, [])
  }

  func testMinimisedWindowsAndTabsBehindOthersAreNotMoved() {
    let windows = [window(1, on: work), window(2, on: personal, shown: false)]
    let plan = DesktopRules.plan(for: work.id, desktops: both, windows: windows, apps: [.init(pid: 1, id: "browser")])
    XCTAssertEqual(plan, .init(show: [1]))
  }

  func testWithoutWindowsWholeAppsGoAsBefore() {
    let apps: [DesktopRules.App] = [
      .init(pid: 1, id: "browser"), .init(pid: 2, id: "editor"), .init(pid: 3, id: "chat"), .init(pid: 4, id: "new"),
    ]
    let plan = DesktopRules.plan(for: personal.id, desktops: both, windows: [], apps: apps)
    XCTAssertEqual(plan, .init(hide: [2], show: [1, 3]), "One on no desktop is left alone")
  }

  func testAnAppKeptOnEveryDesktopNeverGoes() {
    let windows = [window(1, on: work), window(2, on: personal, tucked: true)]
    let plan = DesktopRules.plan(
      for: work.id, desktops: both, windows: windows, apps: [.init(pid: 1, id: "browser")], everywhere: ["browser"])
    XCTAssertEqual(plan, .init(show: [1], restore: [2]))
  }

  func testChoosingAnAppGoesToItUnlessItIsHere() {
    let third = Desktop(name: "Code")
    let windows = [window(1, on: personal), window(2, on: third), window(3, 2, "chat", on: work), window(4, 2, "chat", on: personal)]
    func home(_ pid: pid_t, _ app: String, last: UUID? = nil, everywhere: Set<String> = []) -> UUID? {
      DesktopRules.home(of: pid, app: app, windows: windows, current: work.id, last: last, everywhere: everywhere)
    }
    XCTAssertEqual(home(1, "browser"), personal.id)
    XCTAssertEqual(home(1, "browser", last: third.id), third.id, "The one you were last on is likelier")
    XCTAssertNil(home(2, "chat"))
    XCTAssertNil(home(1, "browser", everywhere: ["browser"]))
    XCTAssertNil(home(9, "none"))
  }

  // MARK: Watching

  private func look(
    _ now: [DesktopRules.Seen], before: [DesktopRules.Seen]?, _ windows: [DesktopWindow], front: pid_t? = 1,
    hidden: Set<pid_t> = [], spaceChanged: Bool = false
  ) -> DesktopRules.Look {
    DesktopRules.look(
      at: now, before: before, windows: windows, current: work.id, front: front, hidden: hidden,
      spaceChanged: spaceChanged, screens: [screen])
  }

  func testATuckedWindowIsNeverTakenIntoTheDesktopYouAreOn() {
    let windows = [window(1, on: work), window(2, on: personal, tucked: true)]
    let now = [seen(windows[0]), seen(windows[1], at: tuckedAt)]
    for before in [nil, now, [now[0]]] {
      let result = look(now, before: before, windows)
      XCTAssertEqual(result.step, .stay)
      XCTAssertEqual(result.windows, windows, "Neither its desktop nor where it goes back to changes")
      XCTAssertEqual(result.loose, [])
    }
  }

  func testAWindowStillLeavingDoesNotPullYouBack() {
    // An app slow to hide is on screen for a tick after the switch, with nothing to compare to.
    let windows = [window(1, on: personal)]
    let now = [seen(windows[0])]
    XCTAssertEqual(look(now, before: nil, windows).step, .settle)
    XCTAssertEqual(look(now, before: now, windows).step, .stay)
    XCTAssertEqual(look(now, before: now, windows).windows[0].desktop, personal.id)
  }

  func testATuckedWindowThatComesBackIsNoticed() {
    let windows = [window(1, on: work), window(2, on: personal, tucked: true)]
    let result = look([seen(windows[0]), seen(windows[1], at: frame(900))], before: nil, windows)
    XCTAssertEqual(result.loose, [2])
    XCTAssertEqual(result.windows[1].frame, windows[1].frame, "It still goes back to where it was")
  }

  func testOpeningAMinimisedWindowOfAnotherDesktopGoesThere() {
    let windows = [window(1, on: work), window(2, on: personal, shown: false)]
    let before = [seen(windows[0])], now = [seen(windows[1]), seen(windows[0])]
    XCTAssertEqual(look(now, before: before, windows).step, .go(personal.id, 2))
    // The same after moving between macOS's own Spaces is nobody's choice.
    XCTAssertEqual(look(now, before: before, windows, spaceChanged: true).step, .settle)
    XCTAssertEqual(look(now, before: before, windows, front: 7).step, .settle)
  }

  func testCyclingToATuckedWindowGoesThereButClosingOneDoesNot() {
    let windows = [window(1, on: work), window(2, on: personal, tucked: true), window(3, on: work)]
    let one = seen(windows[0]), away = seen(windows[1], at: tuckedAt), three = seen(windows[2])
    XCTAssertEqual(look([away, one, three], before: [one, away, three], windows).step, .go(personal.id, 2))
    XCTAssertEqual(look([away, three], before: [one, away, three], windows).step, .raise(3))
    XCTAssertEqual(look([away], before: [one, away], windows).step, .hide(1))
    XCTAssertEqual(look([away, one], before: [away, one], windows).step, .stay)
  }

  func testAnotherTabOfAWindowBelongsWithIt() {
    var windows = [window(1, on: work), window(2, on: personal, shown: false)]
    windows[1].frame = windows[0].frame
    let result = look([seen(windows[1])], before: [seen(windows[0])], windows)
    XCTAssertEqual(result.step, .stay)
    XCTAssertEqual(result.windows.map(\.desktop), [work.id, work.id])
    XCTAssertEqual(result.windows.map(\.shown), [false, true])
  }

  func testMissionControlSpacesAndHidingKeepTheRecord() {
    let windows = [window(1, on: work), window(2, 2, "chat", on: work)]
    let before = windows.map { seen($0) }
    XCTAssertEqual(look([], before: before, windows, spaceChanged: true).windows, windows)
    XCTAssertEqual(look([before[1]], before: before, windows, hidden: [1]).windows, windows)
    XCTAssertEqual(look([before[1]], before: before, windows).windows.map(\.shown), [false, true])
  }

  func testMovingAWindowByHandChangesWhereItGoesBackTo() {
    let windows = [window(1, on: work)]
    XCTAssertEqual(look([seen(windows[0], at: frame(500))], before: nil, windows).windows[0].frame, frame(500))
    // Never a place past the edge, whatever put it there.
    XCTAssertEqual(look([seen(windows[0], at: tuckedAt)], before: nil, windows).windows[0].frame, windows[0].frame)
  }

  // MARK: Belonging

  private func fresh(_ id: CGWindowID, title: String = "Inbox", at frame: CGRect? = nil) -> DesktopWindow {
    .init(id: id, pid: 5, app: "mail", title: title, frame: frame ?? self.frame(40), desktop: UUID())
  }

  func testANewWindowBelongsWhereYouAre() {
    var windows: [DesktopWindow] = []
    DesktopRules.adopt(fresh(1), into: &windows, current: work.id, desktops: both, screens: [screen])
    DesktopRules.adopt(fresh(2), into: &windows, current: personal.id, desktops: both, screens: [screen])
    DesktopRules.adopt(fresh(1), into: &windows, current: personal.id, desktops: both, screens: [screen])
    XCTAssertEqual(windows.map(\.desktop), [work.id, personal.id], "Two windows of one app, each on its own")
    DesktopRules.adopt(fresh(3), into: &windows, current: work.id, desktops: both, pin: personal.id, screens: [screen])
    XCTAssertEqual(windows.last?.desktop, personal.id, "An app put on a desktop opens there")
  }

  func testAWindowIsKnownAgainAfterItsAppRestarts() {
    let open = [window(1, 5, "mail", on: personal), window(2, 5, "mail", on: work), window(3, 6, "chat", on: work)]
    var windows = DesktopRules.prune(open, open: [3: 6], running: [6: "chat"])
    XCTAssertEqual(windows.map(\.pid), [0, 0, 6])
    DesktopRules.adopt(
      .init(id: 9, pid: 7, app: "mail", title: "Window 1", frame: tuckedAt, desktop: UUID()), into: &windows,
      current: work.id, desktops: both, screens: [screen])
    XCTAssertEqual(windows.last?.desktop, personal.id)
    XCTAssertEqual(windows.last?.tucked, true, "It opened out of sight, where it was when its app quit")
    XCTAssertEqual(windows.last?.frame, open[0].frame)
    XCTAssertEqual(windows.count, 3, "The old record is used up")
  }

  func testClosedWindowsAreForgottenButHiddenOnesAreNot() {
    let windows = [window(1, on: work), window(2, on: personal), window(3, 2, "chat", on: work)]
    // The second is still there for the window server; a reused number belongs to someone else.
    let kept = DesktopRules.prune(windows, open: [2: 1, 3: 9], running: [1: "browser", 2: "chat"])
    XCTAssertEqual(kept.map(\.id), [2])
    let many = (1...40).map { window(CGWindowID($0), 5, "mail", on: work) }
    XCTAssertEqual(DesktopRules.prune(many, open: [:], running: [:]).count, 12)
  }

  func testReusedNumberDoesNotChangeTheOldWindowAssignment() {
    let old = window(1, on: personal)
    let incoming = seen(window(1, 2, "mail", on: work))
    let result = look([incoming], before: [], [old], front: 2)
    XCTAssertEqual(result.windows, [old])
    XCTAssertEqual(result.step, .stay)
    XCTAssertEqual(DesktopRules.plan(
      for: work.id, desktops: both, windows: [old], apps: [.init(pid: 1, id: "mail")]), .init())
  }

  func testSameTitleWithNoMatchingFrameKeepsNewWindowOnCurrentDesktop() {
    let old = [work, personal].map { DesktopWindow(id: 0, pid: 0, app: "mail", title: "Inbox", frame: frame(500), desktop: $0.id) }
    var windows = old
    DesktopRules.adopt(
      .init(id: 4, pid: 2, app: "mail", title: "Inbox", frame: frame(50), desktop: personal.id),
      into: &windows, current: work.id, desktops: both, screens: [screen])
    XCTAssertEqual(Array(windows.dropLast()), old)
    XCTAssertEqual(windows.last?.desktop, work.id)
  }

  func testMovingAWindowTakesItsTabsAndNothingElse() throws {
    let suite = try defaults()
    let store = DesktopStore(defaults: suite)
    let first = store.desktops[0], second = store.desktops[1]
    store.remember(apps: ["browser"], front: "browser", window: 1)
    var tab = window(2, on: first, shown: false)
    tab.frame = window(1, on: first).frame
    store.windows = [window(1, on: first), tab, window(3, on: first)]
    store.move(window: 1, to: second.id)
    XCTAssertEqual(store.windows.map(\.desktop), [second.id, second.id, first.id])
    XCTAssertEqual(store.desktops.map(\.apps), [["browser"], ["browser"]])
    XCTAssertNil(store.desktops[0].frontWindow)
    XCTAssertEqual(store.desktops[1].frontWindow, 1)
    XCTAssertEqual(DesktopStore(defaults: suite).windows, store.windows)
    store.move(window: 3, to: second.id)
    XCTAssertEqual(store.desktops.map(\.apps), [[], ["browser"]], "The last one takes the app with it")

    store.setEverywhere(true, "browser")
    store.move("browser", to: first.id)
    XCTAssertEqual(Set(store.windows.map(\.desktop)), [first.id])
    XCTAssertEqual(store.everywhere, [])
    XCTAssertEqual(store.pins, ["browser": first.id])
    XCTAssertEqual(DesktopStore(defaults: suite).windows, store.windows)
  }

  func testDeletingADesktopLeavesNoWindowBehind() throws {
    let suite = try defaults()
    let store = DesktopStore(defaults: suite)
    let first = store.desktops[0], second = store.desktops[1]
    store.move("chat", to: second.id)
    store.windows = [window(1, on: first), window(2, on: second, tucked: true)]
    store.remove(second.id)
    XCTAssertEqual(store.windows.map(\.desktop), [first.id, first.id])
    let plan = DesktopRules.plan(
      for: store.current, desktops: store.desktops, windows: store.windows, apps: [.init(pid: 1, id: "browser")])
    XCTAssertEqual(plan.restore, [2])
    XCTAssertEqual(store.pins, ["chat": first.id])
    XCTAssertEqual(DesktopStore(defaults: suite).windows.map(\.desktop), [first.id, first.id])
  }

  func testDesktopsSavedBeforeThereWereWindowsStillLoad() throws {
    let suite = try defaults()
    let ids = [UUID(), UUID()]
    let old = """
      [{"id":"\(ids[0])","name":"Clients","symbol":"briefcase.fill","apps":["a","b"],"front":"b","alerts":true},
       {"id":"\(ids[1])","name":"Home","apps":["c"]}]
      """
    suite.set(Data(old.utf8), forKey: "desktops.v1")
    suite.set(ids[1].uuidString, forKey: "desktops.current")
    let store = DesktopStore(defaults: suite)
    XCTAssertEqual(store.desktops, [
      Desktop(id: ids[0], name: "Clients", symbol: "briefcase.fill", apps: ["a", "b"], front: "b", alerts: true),
      Desktop(id: ids[1], name: "Home", apps: ["c"]),
    ])
    XCTAssertEqual(store.current, ids[1])
    XCTAssertEqual(store.windows, [])
  }

  func testATuckedWindowSurvivesACrash() throws {
    let suite = try defaults()
    let store = DesktopStore(defaults: suite)
    store.windows = [window(1, on: store.desktops[1], tucked: true)]
    store.saveWindows(now: true)
    let next = DesktopStore(defaults: suite)
    XCTAssertEqual(next.windows, store.windows)
    // The app is still open, so its record is good, tucked flag, frame and all.
    XCTAssertEqual(DesktopRules.prune(next.windows, open: [1: 1], running: [1: "browser"]), store.windows)
  }

  // MARK: Places

  func testATuckedWindowShowsOnNoScreen() {
    let size = CGSize(width: 800, height: 600)
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let layouts: [[CGRect]] = [
      [main],
      [main, CGRect(x: 1920, y: 0, width: 1920, height: 1080)],
      [main, CGRect(x: -1440, y: 200, width: 1440, height: 900)],
      [main, CGRect(x: 1920, y: -300, width: 2560, height: 1440), CGRect(x: -1440, y: 0, width: 1440, height: 900)],
      [main, CGRect(x: 0, y: 1080, width: 1920, height: 1080)],
      [main, CGRect(x: 300, y: -1440, width: 2560, height: 1440)],
      [main, CGRect(x: 1920, y: 1080, width: 1920, height: 1080)],
    ]
    for (index, screens) in layouts.enumerated() {
      for screen in screens {
        let home = CGRect(origin: CGPoint(x: screen.minX + 100, y: screen.minY + 100), size: size)
        let corner = DesktopRules.corner(for: home, screens: screens)
        // As asked, and as macOS leaves it above a Dock.
        for lift: CGFloat in [0, 96] {
          let away = CGRect(x: corner.x, y: corner.y - lift, width: size.width, height: size.height)
          XCTAssertTrue(DesktopRules.isAway(away, from: screens, slack: 2), "layout \(index), \(screen), \(corner)")
          XCTAssertTrue(screens.contains { $0.intersects(away) }, "macOS brings back a window wholly off screen")
        }
      }
    }
    XCTAssertEqual(DesktopRules.corner(for: frame(0), screens: [main]), CGPoint(x: 1919, y: 1079))
    XCTAssertEqual(DesktopRules.corner(for: frame(0), screens: layouts[1]).x, -799, "Not onto the screen beside it")
  }

  func testPuttingBackIsExactUnlessItsDisplayHasGone() {
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080), side = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
    let area = CGRect(x: 0, y: 30, width: 1920, height: 980)
    let there = CGRect(x: 2500, y: 50, width: 2200, height: 1300)
    XCTAssertEqual(DesktopRules.reachable(there, screens: [main, side], areas: [area, side]), there)
    XCTAssertEqual(DesktopRules.reachable(there, screens: [main], areas: [area]), area, "It fits, and can be reached")
    let small = CGRect(x: 2500, y: 200, width: 400, height: 300)
    XCTAssertEqual(DesktopRules.reachable(small, screens: [main], areas: [area]), CGRect(x: 1520, y: 200, width: 400, height: 300))
    // Partly off a screen is how you left it.
    let edge = CGRect(x: -500, y: 200, width: 800, height: 600)
    XCTAssertEqual(DesktopRules.reachable(edge, screens: [main], areas: [area]), edge)
  }

  func testOnlyOrdinaryWindowsOfOurOwnBelongToADesktop() {
    let style: NSWindow.StyleMask = [.titled, .closable]
    func window(_ type: NSWindow.Type, _ style: NSWindow.StyleMask) -> NSWindow {
      let window = type.init(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: style, backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      return window
    }
    XCTAssertTrue(OwnWindows.isOrdinary(window(NSWindow.self, style)))
    XCTAssertFalse(OwnWindows.isOrdinary(window(NSPanel.self, style)))
    XCTAssertFalse(OwnWindows.isOrdinary(window(NSWindow.self, .borderless)))
    let floating = window(NSWindow.self, style)
    floating.level = .floating
    XCTAssertFalse(OwnWindows.isOrdinary(floating))
  }
}
