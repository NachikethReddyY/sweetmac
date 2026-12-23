import XCTest

@testable import Sweetmac

final class WindowAndMapTests: XCTestCase {
  private let area = CGRect(x: 0, y: 0, width: 1200, height: 900)

  func testDraggingToAnEdgeChoosesAPlace() {
    let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
    XCTAssertEqual(WindowController.target(at: CGPoint(x: 0, y: 400), in: screen), .left)
    XCTAssertEqual(WindowController.target(at: CGPoint(x: 1199, y: 790), in: screen), .topRight)
    XCTAssertEqual(WindowController.target(at: CGPoint(x: 600, y: 799), in: screen), .maximize)
    XCTAssertEqual(WindowController.target(at: CGPoint(x: 600, y: 1), in: screen), .centerThird)
    XCTAssertNil(WindowController.target(at: CGPoint(x: 600, y: 400), in: screen))
  }

  func testStandardShortcutsLeaveOtherFeaturesTheirKeys() {
    let others = [FocusController.standardShortcut, OrbitController.standardShortcut, RemindersController.standardShortcut]
    let mine = Set(WindowCommand.builtIn.compactMap(\.standard).map { "\($0.key) \($0.flags)" })
    for other in others { XCTAssertFalse(mine.contains("\(other.key) \(other.flags)"), other.label) }
  }

  func testACustomSizeSitsWhereAsked() {
    let area = CGRect(x: 0, y: 0, width: 1000, height: 500)
    let size = CustomSize(width: 0.5, height: 0.5, x: 1, y: 0)
    XCTAssertEqual(size.frame(in: area, gap: 0), CGRect(x: 500, y: 250, width: 500, height: 250))
  }

  func testNoTwoStandardShortcutsShareKeys() {
    let keys = WindowCommand.builtIn.compactMap(\.standard).map { "\($0.key) \($0.flags)" }
    XCTAssertEqual(keys.count, Set(keys).count)
  }

  func testWindowPlacesAndCycles() {
    let size = CGSize(width: 400, height: 300)
    XCTAssertEqual(WindowAction.left.frame(in: area, window: size), CGRect(x: 0, y: 0, width: 600, height: 900))
    XCTAssertEqual(WindowAction.left.frame(in: area, window: size, step: 1).width, 800)
    XCTAssertEqual(WindowAction.topRight.frame(in: area, window: size), CGRect(x: 600, y: 450, width: 600, height: 450))
    XCTAssertEqual(WindowAction.center.frame(in: area, window: size), CGRect(x: 400, y: 300, width: 400, height: 300))
    let left = WindowAction.left.frame(in: area, window: size, gap: 10)
    let right = WindowAction.right.frame(in: area, window: size, gap: 10)
    XCTAssertEqual(left.minX, 10)
    XCTAssertEqual(right.minX - left.maxX, 10)
  }

  func testPointerDirection() {
    XCTAssertNil(WindowAction.toward(CGSize(width: 5, height: 5)))
    XCTAssertEqual(WindowAction.toward(CGSize(width: -90, height: 0)), .left)
    XCTAssertEqual(WindowAction.toward(CGSize(width: 50, height: 50)), .topRight)
    XCTAssertEqual(WindowAction.toward(CGSize(width: 0, height: -90)), .bottom)
  }

  func testCoordinateFlipIsItsOwnInverse() {
    let rect = CGRect(x: 10, y: 20, width: 100, height: 50)
    let flipped = WindowController.flipped(rect, mainHeight: 900)
    XCTAssertEqual(flipped.minY, 830)
    XCTAssertEqual(WindowController.flipped(flipped, mainHeight: 900), rect)
  }

  func testTreemapFillsTheSpaceInProportion() {
    let rects = Treemap.layout([6, 6, 4, 3, 2, 2, 1], in: CGRect(x: 0, y: 0, width: 600, height: 400))
    XCTAssertEqual(rects.reduce(0) { $0 + $1.width * $1.height }, 240_000, accuracy: 1)
    XCTAssertEqual(rects[0].width * rects[0].height, 60_000, accuracy: 1)
    for (index, rect) in rects.enumerated() {
      for other in rects.dropFirst(index + 1) {
        let overlap = rect.intersection(other)
        XCTAssertLessThan(overlap.isNull ? 0 : overlap.width * overlap.height, 0.01)
      }
    }
  }

  func testDiskScanTotalsAndRemoval() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let inner = root.appendingPathComponent("inner")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    try Data(count: 500_000).write(to: inner.appendingPathComponent("big"))
    try Data(count: 10).write(to: root.appendingPathComponent(".small"))
    var tree = try DiskNode.scan(root)
    XCTAssertEqual(tree.children?.map(\.name), ["inner", "1 small files"])
    let big = try XCTUnwrap(tree.children?.first?.children?.first)
    XCTAssertGreaterThanOrEqual(big.bytes, 500_000)
    let before = tree.bytes
    XCTAssertEqual(tree.remove(big.id), big.bytes)
    XCTAssertEqual(tree.bytes, before - big.bytes)
  }
}
