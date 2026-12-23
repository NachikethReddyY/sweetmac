import XCTest

@testable import Sweetmac

final class OrbitTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  private func folder(_ name: String) throws -> URL {
    let url = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func file(_ name: String, _ text: String = "a") throws -> URL {
    let url = root.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

  func testPinningTellsWhatSomethingIs() throws {
    XCTAssertEqual(OrbitItem.pinning(try folder("Work")).kind, .folder)
    XCTAssertEqual(OrbitItem.pinning(try folder("Tool.app")).kind, .app)
    XCTAssertEqual(OrbitItem.pinning(try folder("Tool.app")).name, "Tool")
    XCTAssertEqual(OrbitItem.pinning(try file("tidy.sh")).kind, .script)
    XCTAssertEqual(OrbitItem.pinning(try file("notes.txt")).kind, .file)
  }

  func testMovingNeverWritesOverAndCanBeUndone() throws {
    let target = try folder("To")
    try Data("old".utf8).write(to: target.appendingPathComponent("a.txt"))
    let source = try file("a.txt", "new")
    let changes = try OrbitFiles.deliver([source], to: target, copy: false)
    XCTAssertEqual(changes.map(\.to.lastPathComponent), ["a 2.txt"])
    XCTAssertEqual(read(target.appendingPathComponent("a.txt")), "old")
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    try OrbitFiles.undo(changes)
    XCTAssertEqual(read(source), "new")
  }

  func testCopyKeepsTheOriginal() throws {
    let source = try file("a.txt")
    let changes = try OrbitFiles.deliver([source], to: try folder("To"), copy: true)
    XCTAssertEqual(changes.first?.moved, false)
    XCTAssertEqual(read(source), "a")
  }

  func testNothingHappensWhereItWouldMakeNoSense() throws {
    let outer = try folder("Outer")
    let inner = try folder("Outer/Inner")
    XCTAssertTrue(try OrbitFiles.deliver([outer], to: inner, copy: false).isEmpty)
    XCTAssertTrue(try OrbitFiles.deliver([outer], to: outer, copy: true).isEmpty)
    XCTAssertTrue(try OrbitFiles.deliver([inner], to: outer, copy: false).isEmpty)
  }

  func testPastingMakesAFile() throws {
    let target = try folder("To")
    let text = try OrbitFiles.paste(.text("hello"), into: target)
    XCTAssertEqual(text.first?.to.pathExtension, "txt")
    XCTAssertEqual(read(try XCTUnwrap(text.first?.to)), "hello")
    let image = try OrbitFiles.paste(.image(Data([1, 2])), into: target)
    XCTAssertEqual(image.first?.to.pathExtension, "png")
  }

  func testConcealedClipboardIsLeftAlone() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("secret", forType: .string)
    XCTAssertEqual(OrbitFiles.content(of: board), .text("secret"))
    board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
    XCTAssertNil(OrbitFiles.content(of: board))
  }

  @MainActor func testStoreKeepsItsDestinationsAndHold() throws {
    let data = try folder("Data")
    let store = OrbitStore(folder: data)
    XCTAssertEqual(store.items.map(\.name), ["Downloads", "Desktop", "Documents", "AirDrop", "Trash"])
    store.add(.airDrop)
    XCTAssertEqual(store.items.count, 5)
    XCTAssertTrue(store.move(store.items[4].id.uuidString, to: store.items[0].id))
    let held = try file("held.txt")
    store.keep([held, held])
    let again = OrbitStore(folder: data)
    XCTAssertEqual(again.items.first?.kind, .trash)
    XCTAssertEqual(again.hold.map(\.lastPathComponent), ["held.txt"])
    try FileManager.default.removeItem(at: held)
    again.prune()
    XCTAssertTrue(again.hold.isEmpty)
  }

  func testRingHoldsEveryTileApart() {
    for count in 1...12 {
      let points = (0..<count).map { OrbitGeometry.offset($0, of: count) }
      let half = OrbitGeometry.side(count: count) / 2
      for (index, a) in points.enumerated() {
        XCTAssertLessThanOrEqual(max(abs(a.width), abs(a.height)) + OrbitGeometry.tile / 2, half)
        for b in points.dropFirst(index + 1) {
          XCTAssertGreaterThan(hypot(a.width - b.width, a.height - b.height), OrbitGeometry.tile)
        }
      }
    }
  }

  func testLowSensitivityNeedsALongerShake() {
    func shakes(_ level: OrbitSensitivity) -> Bool {
      var tracker = level.tracker
      return [0, 35, 0, 35, 0].enumerated().reduce(false) {
        tracker.moved(to: CGFloat($1.element), at: Double($1.offset) * 0.1) || $0
      }
    }
    XCTAssertTrue(shakes(.high))
    XCTAssertFalse(shakes(.low))
  }
}
