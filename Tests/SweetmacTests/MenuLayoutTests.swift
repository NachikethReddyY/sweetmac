import XCTest

@testable import Sweetmac

final class MenuLayoutTests: XCTestCase {
  private func layout(_ items: [(String, TileSize)]) -> MenuLayout {
    MenuLayout(items: items.map { .init(id: $0.0, size: $0.1) })
  }

  func testPackingFillsTheFirstGapThatFits() {
    let packed = MenuLayout.pack(layout([("a", .large), ("b", .small), ("c", .full), ("d", .wide), ("e", .small)]).items)
    XCTAssertEqual(packed.cells["a"], .init(column: 0, row: 0, columns: 2, rows: 2))
    XCTAssertEqual(packed.cells["b"], .init(column: 2, row: 0, columns: 1, rows: 1))
    XCTAssertEqual(packed.cells["c"], .init(column: 0, row: 2, columns: 4, rows: 1))
    XCTAssertEqual(packed.cells["d"], .init(column: 2, row: 1, columns: 2, rows: 1))
    XCTAssertEqual(packed.cells["e"], .init(column: 3, row: 0, columns: 1, rows: 1))
    XCTAssertEqual(packed.rows, 3)
    XCTAssertEqual(MenuLayout.pack([]).rows, 0)
  }

  func testEditing() {
    var menu = layout([("a", .small), ("b", .small), ("c", .small)])
    menu.move("a", onto: "c")
    XCTAssertEqual(menu.items.map(\.id), ["b", "c", "a"])
    menu.move("a", onto: "b")
    XCTAssertEqual(menu.items.map(\.id), ["a", "b", "c"])
    menu.add("a", size: .wide)
    menu.add("d", size: .wide)
    menu.remove("b")
    XCTAssertEqual(menu.items.map(\.id), ["a", "c", "d"])
    menu.resize("a", among: [.small, .wide])
    XCTAssertEqual(menu.items[0].size, .wide)
    menu.resize("a", among: [.small, .wide])
    XCTAssertEqual(menu.items[0].size, .small)
  }

  /// A tile whose utility is off is hidden but keeps its place, and an unsupported size is replaced.
  func testShownKeepsWhatIsUnavailable() {
    let menu = layout([("off", .wide), ("on", .large)])
    XCTAssertEqual(menu.shown(["on": [.small, .wide]]), [.init(id: "on", size: .small)])
    XCTAssertEqual(menu.items.count, 2)
  }

  func testSavingAndTheStandardLayout() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "menu-layout-tests"))
    defer { defaults.removePersistentDomain(forName: "menu-layout-tests") }
    XCTAssertNil(MenuLayout.load(defaults))
    layout([("a", .full), ("a", .small), ("b", .wide)]).save(defaults)
    XCTAssertEqual(MenuLayout.load(defaults), layout([("a", .full), ("b", .wide)]))

    let standard = MenuLayout.standard(["playing": [.large, .full], "timers": [.wide], "other": [.small]])
    XCTAssertEqual(standard, layout([("playing", .full), ("timers", .wide)]))
  }
}
