import XCTest
@testable import Sweetmac

final class FinderToolsTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("finder-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private func file(_ name: String, _ text: String = "") throws -> URL {
    let url = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }
  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  }

  func testNewTextFileInAFolderOrBesideAFileNeverOverwrites() throws {
    let first = try FinderActions.newTextFile(at: folder)
    try Data("kept".utf8).write(to: first)
    XCTAssertEqual(try FinderActions.newTextFile(at: first).lastPathComponent, "Untitled 2.txt")
    XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "kept")
    XCTAssertEqual(try names(), ["Untitled 2.txt", "Untitled.txt"])
  }

  func testPaths() {
    XCTAssertEqual(FinderActions.paths([URL(fileURLWithPath: "/a b"), URL(fileURLWithPath: "/c")]), "/a b\n/c")
  }

  func testRenameKeepsExtensions() throws {
    let urls = [try file("IMG_1.jpg"), try file("IMG_2.png")]
    try FinderActions.rename(FinderActions.renames(urls, find: "IMG_", replace: "", pattern: "Trip {n} ({name})"))
    XCTAssertEqual(try names(), ["Trip 1 (1).jpg", "Trip 2 (2).png"])
  }

  func testFilesCanTradeNames() throws {
    let a = try file("a.txt", "A"), b = try file("b.txt", "B")
    try FinderActions.rename([(a, b), (b, a)])
    XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "B")
    XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "A")
  }

  func testBadRenamesChangeNothing() throws {
    let urls = [try file("a.txt"), try file("b.txt")]
    _ = try file("taken.txt")
    for pattern in ["same", "", "x/y", ".{name}"] {
      XCTAssertThrowsError(try FinderActions.rename(FinderActions.renames(urls, find: "", replace: "", pattern: pattern)), pattern)
    }
    XCTAssertThrowsError(try FinderActions.rename(FinderActions.renames([urls[0]], find: "a", replace: "taken", pattern: "{name}")))
    XCTAssertEqual(try names(), ["a.txt", "b.txt", "taken.txt"])
  }

  @MainActor func testConvertKeepsTheOriginalAndReportsFailures() async throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = folder.appendingPathComponent("p.png")
    try image.representation(using: .png, properties: [:])!.write(to: png)
    let result = await FinderActions.convert([png, try file("bad.jpg", "no")], image: .jpg, audio: .m4a, video: .full)
    XCTAssertEqual(result.made.map(\.lastPathComponent), ["p.jpg"])
    XCTAssertEqual(result.failed.count, 1)
    XCTAssertEqual(try names(), ["bad.jpg", "p.jpg", "p.png"])
  }

  func testItemsAreOnUntilTurnedOff() {
    let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
    defer { defaults.removePersistentDomain(forName: folder.lastPathComponent) }
    XCTAssertTrue(FinderTool.copyPath.isOn(defaults))
    defaults.set(false, forKey: FinderTool.copyPath.key)
    XCTAssertFalse(FinderTool.copyPath.isOn(defaults))
  }

  @MainActor func testTheBundleDeclaresEveryItem() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..")
    let script = try String(contentsOf: root.appendingPathComponent("build.sh"), encoding: .utf8)
    for tool in FinderTool.allCases {
      XCTAssertTrue(script.contains("<string>\(tool.title)</string>"), tool.title)
      XCTAssertTrue(script.contains("<key>NSUserData</key><string>\(tool.rawValue)</string>"), tool.rawValue)
    }
    XCTAssertTrue(FinderServices.shared.responds(to: NSSelectorFromString("finderTool:userData:error:")))
  }
}
