import Carbon.HIToolbox
import XCTest

@testable import Sweetmac

@MainActor final class SwitcherTests: XCTestCase {
  private func action(
    _ code: Int, _ flags: CGEventFlags, open: CGEventFlags? = nil, commandTab: Bool = false, searching: Bool = false,
    _ character: String = ""
  ) -> SwitcherRules.Action? {
    SwitcherRules.action(
      code: code, flags: flags, open: open, commandTab: commandTab, searching: searching, character: character)
  }

  func testOptionTabOpensAndCommandTabOnlyWhenAsked() {
    XCTAssertEqual(action(kVK_Tab, .maskAlternate), .open(back: false, appOnly: false))
    XCTAssertEqual(action(kVK_Tab, [.maskAlternate, .maskShift]), .open(back: true, appOnly: false))
    XCTAssertEqual(action(kVK_ANSI_Grave, .maskAlternate), .open(back: false, appOnly: true))
    XCTAssertNil(action(kVK_ANSI_Grave, .maskCommand))
    XCTAssertNil(action(kVK_Tab, .maskCommand))
    XCTAssertEqual(action(kVK_Tab, .maskCommand, commandTab: true), .open(back: false, appOnly: false))
    // Other apps' shortcuts, and Tab on its own, are left alone.
    XCTAssertNil(action(kVK_Tab, []))
    XCTAssertNil(action(kVK_Tab, [.maskAlternate, .maskControl]))
    XCTAssertNil(action(kVK_ANSI_A, .maskAlternate))
  }

  func testKeysWhileOpen() {
    XCTAssertEqual(action(kVK_Tab, .maskAlternate, open: .maskAlternate), .move(1))
    XCTAssertEqual(action(kVK_DownArrow, .maskAlternate, open: .maskAlternate), .row(1))
    XCTAssertEqual(action(kVK_Escape, .maskAlternate, open: .maskAlternate), .cancel)
    XCTAssertEqual(action(kVK_ANSI_W, .maskAlternate, open: .maskAlternate, "w"), .close)
    XCTAssertEqual(action(kVK_ANSI_Q, .maskAlternate, open: .maskAlternate, "q"), .quit)
    // While searching, the same letters are typed instead.
    XCTAssertEqual(action(kVK_ANSI_Q, .maskAlternate, open: .maskAlternate, searching: true, "q"), .type("q"))
    // Once the key is let go, typing belongs to the app again.
    XCTAssertNil(action(kVK_Return, [], open: .maskAlternate))
  }

  func testRowsPackAndVerticalMovesStayClose() {
    let widths: [CGFloat] = [100, 100, 100, 300, 50]
    let rows = SwitcherRules.rows(widths, into: 320, spacing: 10)
    XCTAssertEqual(rows, [[0, 1, 2], [3], [4]])
    XCTAssertEqual(SwitcherRules.vertical(2, by: 1, rows: rows, widths: widths, spacing: 10), 3)
    XCTAssertEqual(SwitcherRules.vertical(3, by: -1, rows: rows, widths: widths, spacing: 10), 1)
    XCTAssertEqual(SwitcherRules.vertical(4, by: 1, rows: rows, widths: widths, spacing: 10), 1)
  }

  func testStepWrapsBothWays() {
    XCTAssertEqual(SwitcherRules.step(0, by: -1, count: 3), 2)
    XCTAssertEqual(SwitcherRules.step(2, by: 1, count: 3), 0)
    XCTAssertEqual(SwitcherRules.step(1, by: 5, count: 3), 0)
    XCTAssertEqual(SwitcherRules.step(0, by: 1, count: 0), 0)
  }

  func testRecentAppsComeFirst() {
    XCTAssertEqual(SwitcherRules.order([1, 2, 3], recent: [3, 9, 1]), [3, 1, 2])
  }

  func testAHiddenAppBelongsToTheDesktopThatHoldsIt() {
    let work = Desktop(name: "Work", apps: ["a"]), home = Desktop(name: "Home", apps: ["b"])
    let all = [work, home]
    XCTAssertEqual(SwitcherRules.home(of: "b", desktops: all, current: work.id, hidden: true), home.id)
    XCTAssertEqual(SwitcherRules.home(of: "b", desktops: all, current: work.id, hidden: false), work.id)
    XCTAssertEqual(SwitcherRules.home(of: "z", desktops: all, current: work.id, hidden: true), work.id)
  }
}
