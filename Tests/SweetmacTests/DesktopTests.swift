import XCTest

@testable import Sweetmac

@MainActor final class DesktopTests: XCTestCase {
  func testEachDesktopRemembersItsApps() throws {
    let name = "desktops-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = DesktopStore(defaults: defaults)
    XCTAssertEqual(store.desktops.map(\.name), ["Work", "Personal"])
    let first = store.desktops[0].id, second = store.desktops[1].id

    let empty = store.go(to: second, showing: ["editor", "browser"], front: "browser")
    XCTAssertEqual(empty?.apps, [])
    let back = store.go(to: first, showing: ["chat"], front: "gone")
    XCTAssertEqual(back?.apps, ["editor", "browser"])
    XCTAssertEqual(back?.front, "browser")
    XCTAssertNil(store.go(to: first, showing: [], front: nil))

    let reopened = DesktopStore(defaults: defaults)
    XCTAssertEqual(reopened.current, first)
    XCTAssertEqual(reopened.desktops[1].apps, ["chat"])

    store.remove(first)
    XCTAssertEqual(store.desktops.count, 2, "The one you are on stays")
    XCTAssertEqual(store.add()?.name, "Code")
    store.move("chat", to: first)
    XCTAssertEqual(store.desktops[0].apps, ["editor", "browser", "chat"])
    XCTAssertEqual(store.desktops[1].apps, [])
    while store.add() != nil {}
    XCTAssertEqual(store.desktops.count, DesktopStore.limit)
  }

  func testABannerIsMatchedToTheAppThatSentIt() {
    let apps = [(id: "a", name: "Slack"), (id: "b", name: "WhatsApp")]
    XCTAssertEqual(ShelfAlerts.sender(of: "WhatsApp, Sam, on my way", among: apps)?.id, "b")
    XCTAssertNil(ShelfAlerts.sender(of: "Slacker, hello", among: apps))
    XCTAssertNil(ShelfAlerts.sender(of: "Mail, Slack, weekly digest", among: apps))
  }

  private let area = CGRect(x: 0, y: 70, width: 1600, height: 900)

  func testTiledWindowsFillTheScreenWithoutOverlapping() {
    for count in 1...7 {
      for frames in [TilingMath.split(count: count, in: area), TilingMath.grid(count: count, in: area)] {
        XCTAssertEqual(frames.count, count)
        for (index, frame) in frames.enumerated() {
          XCTAssertTrue(area.contains(frame), "\(count)")
          for other in frames.dropFirst(index + 1) { XCTAssertFalse(frame.intersects(other), "\(count)") }
        }
      }
    }
  }

  func testColumnsKeepTheirWidthAndScrollToTheFocus() {
    let halves: [CGFloat] = [0.5, 0.5, 0.5]
    let start = TilingMath.columns(shares: halves, focus: 0, offset: 0, in: area)
    XCTAssertEqual(start.offset, 0)
    XCTAssertEqual(start.frames[1].maxX, area.maxX - TilingMath.gap, accuracy: 1)
    XCTAssertGreaterThan(start.frames[2].minX, area.maxX - TilingMath.gap)

    let end = TilingMath.columns(shares: halves, focus: 2, offset: start.offset, in: area)
    XCTAssertEqual(end.frames[2].width, start.frames[2].width)
    XCTAssertEqual(end.frames[2].maxX, area.maxX - TilingMath.gap, accuracy: 1)
    // The strip only moves when it has to.
    let back = TilingMath.columns(shares: halves, focus: 1, offset: end.offset, in: area)
    XCTAssertEqual(back.offset, end.offset)
  }

}
