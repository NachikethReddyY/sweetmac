import SwiftUI
import XCTest

@testable import Sweetmac

/// Hiding menu bar icons. None of these may put an item in the real menu bar, so `observe` and `set`
/// are never called.
final class MenuBarTests: XCTestCase {
  private func item(_ x: CGFloat, _ width: CGFloat = 24, y: CGFloat = 950) -> CGRect {
    CGRect(x: x, y: y, width: width, height: 24)
  }

  func testTheDividerIsLongerThanTheWidestScreen() {
    XCTAssertEqual(MenuBarFit.length(for: [1512, 2560]), 5120)
    XCTAssertEqual(MenuBarFit.length(for: [100]), 500)
    XCTAssertEqual(MenuBarFit.length(for: [6016]), 10_000)
    XCTAssertEqual(MenuBarFit.length(for: []), 3456)
  }

  func testOnMacOS27TheLengthIsSharedOutInPiecesUnderHalfAScreen() {
    let notch = MenuBarFit.Bar(width: 1512, start: 850)
    let wide = MenuBarFit.Bar(width: 2560)
    XCTAssertEqual(MenuBarFit.target(right: 300, bars: [notch]), 322)
    XCTAssertEqual(MenuBarFit.target(right: 300, bars: [notch, wide]), 2220)
    XCTAssertEqual(MenuBarFit.target(right: 1500, bars: [notch]), MenuBarFit.shown)
    let limit = MenuBarFit.limit([notch, wide])
    XCTAssertLessThan(limit, 1512 / 2)
    let pieces = MenuBarFit.split(2220, limit: limit)
    XCTAssertEqual(pieces.count, MenuBarFit.pieces)
    XCTAssertEqual(pieces.reduce(0, +), 2220)
    XCTAssertLessThanOrEqual(pieces.max()!, limit)
    XCTAssertEqual(MenuBarFit.split(12, limit: limit), [12, 0, 0, 0])
    XCTAssertEqual(MenuBarFit.split(99_999, limit: limit), Array(repeating: limit, count: 4))
  }

  func testNothingHidesUnlessTheOrderIsSafe() {
    func check(_ divider: CGRect?, _ chevron: CGRect?, _ own: CGRect? = nil, _ spacers: [CGRect?] = []) -> MenuBarOrder {
      MenuBarOrder.check(divider: divider, spacers: spacers, chevron: chevron, own: own)
    }
    XCTAssertEqual(check(item(1000, 12), item(1012), item(1100)), .ready)
    XCTAssertEqual(check(item(1000, 12), item(1012)), .ready)
    XCTAssertEqual(check(item(1000, 12), item(976)), .chevronLeft)
    XCTAssertEqual(check(item(1000, 12), item(1000)), .chevronLeft)
    XCTAssertEqual(check(item(1000, 12), item(1012), item(900)), .sweetmacLeft)
    XCTAssertEqual(check(nil, item(1012)), .noRoom)
    XCTAssertEqual(check(item(1000, 12), nil), .noRoom)
    // Parked off the bar by macOS.
    XCTAssertEqual(check(item(0, 12, y: -30), item(1012)), .noRoom)
    // An icon between the line and the chevron doesn't matter when only the line grows.
    XCTAssertEqual(check(item(1000, 12), item(1060)), .ready)
  }

  func testThePiecesMustBeTogether() {
    func check(_ chevron: CGFloat, _ spacers: [CGRect?]) -> MenuBarOrder {
      MenuBarOrder.check(divider: item(1000, 12), spacers: spacers, chevron: item(chevron), own: nil)
    }
    XCTAssertEqual(check(1012, [nil, nil, nil]), .ready)
    XCTAssertEqual(check(1036, [item(1012, 8), item(1020, 8), item(1028, 8)]), .ready)
    XCTAssertEqual(check(1040, [nil, nil, nil]), .apart)
    XCTAssertEqual(check(1012, [item(900, 8), nil, nil]), .apart)
    XCTAssertEqual(check(1012, [item(1100, 8), nil, nil]), .apart)
  }

  func testIconsHideAgainOnlyWhenNotInUse() {
    let shown = Date()
    func wait(_ delay: Int, _ passed: TimeInterval, _ busy: Bool = false) -> TimeInterval? {
      MenuBarFit.wait(delay, since: shown, now: shown.addingTimeInterval(passed), busy: busy)
    }
    XCTAssertNil(wait(0, 100))
    XCTAssertEqual(try XCTUnwrap(wait(10, 4)), 6, accuracy: 0.01)
    XCTAssertEqual(wait(10, 10), 0)
    XCTAssertEqual(wait(10, 60), 0)
    XCTAssertEqual(wait(10, 60, true), 2)
    XCTAssertEqual(try XCTUnwrap(wait(30, 5, true)), 25, accuracy: 0.01)
  }

  @MainActor private func withIcons(on: Bool, _ body: (HiddenIcons, UserDefaults) throws -> Void) throws {
    let name = "menubar-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    if on { defaults.set(true, forKey: "hiddenIcons") }
    try body(HiddenIcons(defaults: defaults), defaults)
  }

  @MainActor func testSettingsAreKeptAndItStartsOff() throws {
    try withIcons(on: false) { icons, defaults in
      XCTAssertFalse(icons.on)
      XCTAssertEqual(icons.hideAfter, 10)
      XCTAssertTrue(icons.startHidden)
      icons.hideAfter = 0
      icons.startHidden = false
      let again = HiddenIcons(defaults: defaults)
      XCTAssertEqual(again.hideAfter, 0)
      XCTAssertFalse(again.startHidden)
      // Without its items there is nothing to hide.
      icons.hide()
      XCTAssertFalse(icons.hidden)
    }
    try withIcons(on: true) { icons, _ in XCTAssertTrue(icons.on) }
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawMenuBar`
  @MainActor func testDrawMenuBar() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String) throws {
      let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(0.6))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
      window.orderOut(nil)
    }
    try withIcons(on: true) { icons, _ in
      icons.show(problem: .chevronLeft)
      try draw(Form { HiddenIconsSettings(icons: icons) }.formStyle(.grouped), CGSize(width: 640, height: 470), "hidden-icons")
    }
  }
}
