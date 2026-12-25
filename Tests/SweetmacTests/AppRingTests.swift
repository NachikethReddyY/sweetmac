import SwiftUI
import XCTest

@testable import Sweetmac

@MainActor final class AppRingTests: XCTestCase {
  private let room = CGSize(width: 1440, height: 860)

  private func ring(_ count: Int, of total: Int? = nil, scale: CGFloat = 1) -> RingLayout {
    RingLayout(style: .ring, count: count, of: total ?? count, scale: scale, room: room)
  }

  private func defaults() throws -> UserDefaults {
    let name = "AppRingTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    return defaults
  }

  private func items(_ count: Int) -> [AppRing.Item] {
    let names = [
      "App Store", "Google Chrome", "Calendar", "Music", "Mail", "Notes", "Photos", "Safari", "Shortcuts", "Things", "TV", "Finder",
      "Maps", "Messages", "Preview", "Reminders", "Terminal", "Calculator", "Clock", "Books", "Contacts", "Dictionary", "Stocks", "Weather",
    ]
    return (0..<count).map { at in
      let name = names[at % names.count] + (at < names.count ? "" : " \(at)")
      let path = ["/System/Applications/\(name).app", "/Applications/\(name).app", "/System/Applications/Utilities/\(name).app"]
        .first(where: FileManager.default.fileExists) ?? "/System/Library/CoreServices/Finder.app"
      return .init(
        id: "test.\(at)", name: name, icon: NSWorkspace.shared.icon(forFile: path), letter: String(name.prefix(1)), running: at != 3)
    }
  }

  // MARK: Geometry

  func testEveryWedgeIsChosenByItsOwnMiddle() {
    for count in [1, 2, 4, 11, 16, 17, 24, 40, 70] {
      let layout = ring(count)
      XCTAssertEqual(layout.wedges.count, count)
      for (at, wedge) in layout.wedges.enumerated() {
        let point = wedge.point(0.5)
        XCTAssertEqual(layout.index(at: CGPoint(x: layout.centre.x + point.x, y: layout.centre.y + point.y)), at, "\(at) of \(count)")
      }
    }
  }

  func testDirectionIsEnough() {
    let layout = ring(11), wedge = layout.wedges[3]
    func out(_ far: CGFloat) -> CGPoint {
      CGPoint(x: layout.centre.x + sin(wedge.angle) * far, y: layout.centre.y - cos(wedge.angle) * far)
    }
    XCTAssertNil(layout.index(at: layout.centre))
    XCTAssertNil(layout.index(at: out(20)))
    // Well short of the tile, and well past it.
    XCTAssertEqual(layout.index(at: out(40)), 3)
    XCTAssertEqual(layout.index(at: out(900), anywhere: true), 3)
    XCTAssertNil(layout.index(at: out(900)))
  }

  func testAFewAppsLeaveTheOtherSideEmpty() {
    let layout = ring(4)
    XCTAssertNil(layout.index(at: CGPoint(x: layout.centre.x - 100, y: layout.centre.y + 40)))
    // A little before the first still means the first.
    XCTAssertEqual(layout.index(at: CGPoint(x: layout.centre.x - 60, y: layout.centre.y - 100)), 0)
  }

  func testNothingLeavesTheSpaceItIsDrawnIn() {
    for scale in [0.7, 1, 1.5] as [CGFloat] {
      for count in [1, 11, 16, 24, 70] {
        let layout = ring(count, scale: scale)
        XCTAssertLessThanOrEqual(layout.size.height, room.height + 0.01)
        let space = CGRect(origin: .zero, size: layout.size)
        for wedge in layout.wedges {
          XCTAssertTrue(space.contains(WedgeShape.bounds(wedge).offsetBy(dx: layout.centre.x, dy: layout.centre.y)))
          XCTAssertGreaterThan(wedge.icon, 14)
        }
      }
    }
  }

  func testStaysOnScreenAtEveryEdge() {
    let screen = CGRect(x: -1440, y: 200, width: 1440, height: 860)
    for x in [-1440, -1439, -700, -1] as [CGFloat] {
      for y in [200, 201, 600, 1059] as [CGFloat] {
        XCTAssertTrue(screen.contains(RingLayout.frame(ring(24).size, near: CGPoint(x: x, y: y), in: screen)))
      }
    }
    let middle = RingLayout.frame(ring(4).size, near: CGPoint(x: -700, y: 600), in: screen)
    XCTAssertEqual(middle.midX, -700)
    XCTAssertEqual(middle.midY, 600)
  }

  func testNarrowingKeepsTheRingInPlace() {
    XCTAssertEqual(ring(24).size, ring(3, of: 24).size)
    XCTAssertEqual(ring(24).centre, ring(3, of: 24).centre)
  }

  func testListFitsAndIsChosenByRow() {
    for count in [1, 14, 24, 70, 200] {
      let layout = RingLayout(style: .list, count: count, of: count, scale: 1, room: room)
      XCTAssertLessThanOrEqual(layout.size.height, room.height + 0.01)
      XCTAssertLessThanOrEqual(layout.size.width, room.width + 0.01)
      for at in 0..<count {
        let cell = layout.cell(at)
        XCTAssertTrue(layout.card.insetBy(dx: -0.01, dy: -0.01).contains(cell), "\(at) of \(count)")
        XCTAssertEqual(layout.index(at: CGPoint(x: cell.midX, y: cell.midY)), at)
      }
      XCTAssertNil(layout.index(at: .zero))
    }
  }

  // MARK: Apps

  func testOrder() {
    let running = [("m", "Mail"), ("s", "Safari"), ("c", "Calendar"), ("x", "Xcode")].map { (id: $0.0, name: $0.1) }
    func order(_ uses: [String: Int], _ most: Bool, pinned: [String] = [], hidden: Set<String> = []) -> [String] {
      RingRules.order(running: running, pinned: pinned, hidden: hidden, uses: uses, mostUsed: most)
    }
    XCTAssertEqual(order(["x": 90], false), ["c", "m", "s", "x"])
    XCTAssertEqual(order(["x": 90, "s": 20], true), ["x", "s", "c", "m"])
    // One more switch doesn't move an app past another used about as much.
    XCTAssertEqual(order(["s": 20, "m": 21], true), order(["s": 22, "m": 21], true))
    XCTAssertEqual(order([:], false, pinned: ["z", "s"], hidden: ["m"]), ["z", "s", "c", "x"])
  }

  func testUsesFade() {
    let next = RingRules.counted("a", in: ["a": 3999, "b": 1, "c": 10])
    XCTAssertEqual(next, ["a": 2000, "c": 5])
  }

  func testTypingNarrows() {
    let names = ["Calendar", "Google Chrome", "Clock", "Safari", "Visual Studio Code"]
    XCTAssertEqual(RingRules.matches("c", in: names), [0, 2])
    XCTAssertEqual(RingRules.matches("cl", in: names), [2])
    XCTAssertEqual(RingRules.matches("chr", in: names), [1])
    XCTAssertEqual(RingRules.matches("vsc", in: names), [4])
    XCTAssertEqual(RingRules.matches("q", in: names), [])
    XCTAssertEqual(RingRules.matches("", in: names), [0, 1, 2, 3, 4])
  }

  // MARK: Showing for another utility

  private let corner = CGPoint.zero

  func testShownForAnotherUtility() throws {
    _ = NSApplication.shared
    let ring = AppRing(defaults: try defaults()), apps = items(5)
    var chosen: String?
    ring.unseen = true
    ring.onChoose = { chosen = $0.id }
    ring.show(apps, near: corner)
    XCTAssertTrue(ring.isOpen)
    XCTAssertEqual(ring.panel?.canBecomeKey, false)
    XCTAssertFalse(ring.key(53, "\u{1b}"))
    ring.highlight("test.2")
    XCTAssertEqual(ring.highlighted, "test.2")
    let frame = try XCTUnwrap(ring.panel?.frame), point = ring.layout.wedges[1].point(0.5)
    ring.click(at: CGPoint(x: frame.midX, y: frame.midY))
    XCTAssertTrue(ring.isOpen)
    ring.click(at: CGPoint(x: frame.midX + point.x, y: frame.midY - point.y))
    XCTAssertEqual(chosen, "test.1")
    XCTAssertFalse(ring.isOpen)
    XCTAssertEqual(ring.panel?.isVisible, false)
  }

  func testShowIsQuickOnceWarm() throws {
    _ = NSApplication.shared
    let ring = AppRing(defaults: try defaults()), apps = items(24)
    ring.unseen = true
    func time(_ work: () -> Void) -> Double { Double(ContinuousClock().measure(work).components.attoseconds) / 1e15 }
    func show() -> Double {
      time {
        ring.show(apps, near: corner)
        ring.panel?.displayIfNeeded()
        CATransaction.flush()
      }
    }
    let cold = show()
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    ring.hide()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    var warm: [Double] = []
    for _ in 0..<5 {
      warm.append(show())
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
      ring.hide()
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    print("App Ring, 24 apps: first \(cold) ms, then \(warm) ms.")
    XCTAssertLessThan(warm.sorted()[2], 100)
  }

  // MARK: Drawing

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawAppRing`
  func testDrawAppRing() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String, dark: Bool, wait: Double = 0.9, act: () -> Void = {}) throws {
      let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
      act()
      RunLoop.current.run(until: Date().addingTimeInterval(wait))
      host.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "ring-\(name)-\(dark ? "dark" : "light").png"))
      window.orderOut(nil)
    }
    func shot(_ name: String, _ count: Int, of total: Int? = nil, style: RingStyle = .ring, lifted: Int? = nil, wait: Double = 0.9) throws {
      for dark in [false, true] {
        let ring = AppRing(defaults: try defaults())
        ring.style = style
        ring.preview(items(total ?? count), count: count, room: room)
        let size = CGSize(width: ring.layout.size.width + 120, height: ring.layout.size.height + 60)
        let colors: [Color] =
          dark ? [Color(red: 0.03, green: 0.05, blue: 0.14), Color(red: 0.2, green: 0.1, blue: 0.3), .black]
          : [Color(red: 0.2, green: 0.45, blue: 0.95), Color(red: 0.98, green: 0.6, blue: 0.4), Color(red: 1, green: 0.86, blue: 0.6)]
        try draw(
          ZStack {
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            RingView(ring: ring, usesGlass: false)
          }, size, name, dark: dark, wait: wait
        ) {
          ring.preview(items(total ?? count), count: count, room: room, dealt: true, lifted: lifted)
        }
      }
    }
    try shot("4", 4)
    try shot("11", 11)
    try shot("11-chosen", 11, lifted: 2)
    try shot("24", 24, lifted: 14)
    try shot("narrowed", 3, of: 24, lifted: 0)
    try shot("dealing", 11, wait: 0.13)
    try shot("list", 11, style: .list, lifted: 1)
    let ring = AppRing(defaults: try defaults())
    for dark in [false, true] {
      try draw(AppRingPage(ring: ring).background(Color(nsColor: .windowBackgroundColor)), CGSize(width: 760, height: 1000), "page", dark: dark)
      try draw(
        HStack { UtilityLockup(tool: .appring, state: .available, open: {}, perform: {}); ToolArtwork(tool: .appring, spread: true, scanning: false) }
          .padding(20).background(Color(nsColor: .windowBackgroundColor)), CGSize(width: 640, height: 180), "discover", dark: dark)
    }
  }
}
