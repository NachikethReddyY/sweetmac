import SwiftUI
import XCTest

@testable import Sweetmac

final class CareTests: XCTestCase {
  let fm = FileManager.default
  var root: URL!

  override func setUpWithError() throws {
    root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try fm.removeItem(at: root) }

  func add(_ name: String, _ value: String) throws -> URL {
    let file = root.appendingPathComponent(name)
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(value.utf8).write(to: file)
    return file
  }

  func testDuplicateScan() throws {
    let original = try add("A/first.txt", "same")
    _ = try add("B/second.txt", "same")
    _ = try add("A/other.txt", "else")
    _ = try add(".hidden", "same")
    try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: original)
    let report = try StorageReport.scan(root)
    XCTAssertEqual(report.total, 12)
    XCTAssertEqual(report.files.count, 3)
    XCTAssertEqual(report.buckets["A"], 8)
    let groups = try report.duplicateGroups()
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups.first?.count, 2)
    XCTAssertEqual(groups.first?.first?.url.standardizedFileURL, original.standardizedFileURL)
  }

  func testCleanupAgeAndChangedPath() throws {
    let old = try add("Library/Logs/archive.log", "old")
    _ = try add("Library/Logs/current.log", "new")
    _ = try add("Documents/keep.txt", "important")
    try fm.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-32 * 86400)], ofItemAtPath: old.path)
    let result = try StorageReport.cleanup(home: root)
    XCTAssertEqual(result.files.map { $0.url.standardizedFileURL }, [old.standardizedFileURL])
    let item = try XCTUnwrap(result.files.first)
    try Data("replacement".utf8).write(to: old, options: .atomic)
    XCTAssertThrowsError(try TrashReceipt.move(item))
    XCTAssertTrue(fm.fileExists(atPath: old.path))
  }

  func testRestoreDoesNotOverwrite() throws {
    let file = try add("draft.txt", "before")
    let item = try XCTUnwrap(DiskItem(file, category: "Temp"))
    let temporaryTrash = root.appendingPathComponent("moved")
    try fm.moveItem(at: file, to: temporaryTrash)
    let receipt = TrashReceipt(original: item, destination: temporaryTrash)
    _ = try add("draft.txt", "after")
    XCTAssertThrowsError(try receipt.restore())
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "after")
    try fm.removeItem(at: file)
    try receipt.restore()
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "before")
  }

  func testTrashRoundTrip() throws {
    let url = try add("Sweetmac-test-\(UUID().uuidString).txt", "sample")
    let item = try XCTUnwrap(DiskItem(url, category: "test"))
    let receipt = try TrashReceipt.move(item)
    XCTAssertFalse(fm.fileExists(atPath: url.path))
    try receipt.restore()
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "sample")
  }

  func testUpdates() throws {
    let packages = try AvailableUpdate.brew(
      #"{"formulae":[{"name":"python@3.14","installed_versions":["3.14.0"],"current_version":"3.14.2","pinned":false}],"casks":[{"name":"example","installed_versions":["1"],"current_version":"2"}]}"#
    )
    XCTAssertEqual(try packages[0].arguments(), ["upgrade", "--cask", "example"])
    XCTAssertEqual(try packages[1].arguments(), ["upgrade", "--formula", "python@3.14"])
    XCTAssertThrowsError(
      try AvailableUpdate(channel: .formula, name: "--all", installed: "", latest: "").arguments())
    let apps = AvailableUpdate.store("12345   Sample App (1.1 -> 2.0)")
    XCTAssertEqual(try apps.first?.arguments(), ["upgrade", "12345"])
    XCTAssertEqual(
      AvailableUpdate.apple("* Label: macOS Update\n    Title: Example").first?.name, "macOS Update"
    )
  }

  @MainActor func testCareWindow() throws {
    _ = NSApplication.shared
    let model = CareModel()
    let view = NSHostingView(rootView: CareView(model: model))
    let size = NSRect(x: 0, y: 0, width: 1024, height: 700)
    let window = NSWindow(
      contentRect: size, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = view
    window.setContentSize(size.size)
    window.displayIfNeeded()
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.bounds.width, 1024)
    if let path = ProcessInfo.processInfo.environment["CARE_SCREENSHOT"] {
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
  }
}

extension CareTests {
  func testStartupDiskIgnoresSymlinksAndIncludesHiddenFiles() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("Documents")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: folder.appendingPathComponent(".hidden"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("Alias"), withDestinationURL: folder)
    let report = try StartupReport.scan(root: root)
    XCTAssertEqual(report.files, 1)
    XCTAssertEqual(report.folders["Documents"], 3)
  }
}
