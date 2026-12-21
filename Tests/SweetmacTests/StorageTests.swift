import XCTest

@testable import Sweetmac

final class StorageTests: XCTestCase {
  func testRestoreAndClear() throws {
    let manager = FileManager.default
    let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: dir) }
    let history = History(directory: dir)
    history.collections.append("Saved")
    history.colors["Saved"] = 2
    history.insert(.text("hello"))
    history.clips[0].collection = "Saved"
    history.insert(.files([URL(fileURLWithPath: "/tmp/example")]))
    XCTAssertFalse(history.storageError)
    let restored = History(directory: dir)
    XCTAssertEqual(restored.clips.map(\.payload), history.clips.map(\.payload))
    XCTAssertEqual(restored.clips.map(\.date), history.clips.map(\.date))
    XCTAssertEqual(restored.clips.last?.collection, "Saved")
    XCTAssertEqual(restored.collections, history.collections)
    XCTAssertEqual(restored.colors, history.colors)
    XCTAssertEqual(try manager.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int, 0o700)
    restored.clips.removeFirst()
    XCTAssertEqual(History(directory: dir).clips.count, 1)
    restored.clips.removeAll()
    XCTAssertTrue(History(directory: dir).clips.isEmpty)
    XCTAssertEqual(try manager.contentsOfDirectory(atPath: dir.path), ["tabs.plist"])
  }
}

extension StorageTests {
  func testRetentionCacheAndSearchAfterRestart() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = History(directory: dir)
    // Insert directly to avoid sending synthetic image bytes to Vision.
    for n in 0..<4 {
      original.clips.append(
        Clip(
          payload: .image(Data(repeating: UInt8(n), count: 17 * 1024 * 1024)),
          source: "Preview", icon: nil, index: ImageIndex(text: "Trip number \(n)")))
    }
    for n in 0..<123 { original.insert(.text("Note \(n)")) }
    XCTAssertFalse(original.storageError)
    let restored = History(directory: dir)
    XCTAssertEqual(restored.clips.count, 127)
    XCTAssertGreaterThan(restored.diskBytes, 64 * 1024 * 1024)
    XCTAssertEqual(restored.cachedCount, 20)
    restored.query = "images from Preview trip"
    XCTAssertEqual(restored.visible.count, 4)
    XCTAssertEqual(restored.visible.last?.payload.bytes, 17 * 1024 * 1024)
    XCTAssertEqual(restored.cachedCount, 20)
    restored.insert(.text("Note 0"))
    XCTAssertEqual(restored.clips.count, 127)
    restored.clips.removeAll()
    XCTAssertEqual(restored.cachedCount, 0)
    XCTAssertTrue(History(directory: dir).clips.isEmpty)
  }
}

extension StorageTests {
  func testUpgradePreservesContentAndCompactsOversizedIcon() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let history = History(directory: root)
    history.insert(.text("unchanged"))
    let id = try XCTUnwrap(history.clips.first?.id)
    let file = root.appendingPathComponent(id.uuidString + ".clip")
    let sidecar = root.appendingPathComponent(id.uuidString + ".meta")
    try FileManager.default.removeItem(at: sidecar)
    var record = try XCTUnwrap(
      PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        as? [String: Any])
    record["icon"] = Data(repeating: 1, count: 200000)
    try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0).write(
      to: file)
    let upgraded = History(directory: root)
    XCTAssertFalse(upgraded.storageError)
    XCTAssertEqual(upgraded.clips.first?.payload, .text("unchanged"))
    XCTAssertLessThan(upgraded.diskBytes, 100000)
    XCTAssertEqual(History(directory: root).clips.first?.id, id)
  }
}
