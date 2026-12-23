import SwiftUI
import XCTest

@testable import Sweetmac

final class DockShelfTests: XCTestCase {
  func testLayoutAndShelvedFilesPersist() throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: name)
      try? FileManager.default.removeItem(at: folder)
    }
    let file = folder.appendingPathComponent("a.txt")
    try Data("a".utf8).write(to: file)

    let store = DockShelfStore(defaults: defaults)
    store.config.left.append(DockWidget(kind: .system))
    store.add([file, file, URL(string: "https://example.com")!])
    store.add([file])

    let restored = DockShelfStore(defaults: defaults)
    XCTAssertEqual(restored.config, store.config)
    XCTAssertEqual(restored.files.map(\.lastPathComponent), ["a.txt"])
    restored.remove(restored.files)
    XCTAssertTrue(DockShelfStore(defaults: defaults).files.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Removing keeps the original")
  }

  func testPanelsSitBesideTheDock() throws {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
    let rest = DockGeometry.frames(screen: screen, visible: visible, dock: 320...1120, gap: 8)
    XCTAssertEqual(rest[.left]?.maxX, 312)
    XCTAssertEqual(rest[.left]?.minX, 8)
    XCTAssertEqual(rest[.right]?.minX, 1128)
    XCTAssertEqual(rest[.right]?.maxX, 1432)
    // A magnified Dock grows unevenly, and each shelf gives way by its own side.
    let magnified = DockGeometry.frames(screen: screen, visible: visible, dock: 280...1250, gap: 8)
    XCTAssertEqual(magnified[.left]?.width, 264)
    XCTAssertEqual(magnified[.right]?.minX, 1258)
    XCTAssertEqual(magnified[.right]?.width, 174)
    XCTAssertTrue(DockGeometry.frames(screen: screen, visible: visible, dock: 40...1400, gap: 8).isEmpty)
    let sideDock = DockGeometry.frames(
      screen: screen, visible: CGRect(x: 70, y: 0, width: 1370, height: 875), dock: nil, gap: 8)
    XCTAssertEqual(sideDock[.left]?.minX, 78)
  }

  func testFullScreenWindowsHideTheShelves() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    XCTAssertTrue(DockGeometry.covers(screen, screen: screen))
    XCTAssertTrue(DockGeometry.covers(CGRect(x: 0, y: 38, width: 1512, height: 944), screen: screen))
    // Zoomed above a visible Dock, and a half-width tile.
    XCTAssertFalse(DockGeometry.covers(CGRect(x: 0, y: 38, width: 1512, height: 870), screen: screen))
    XCTAssertFalse(DockGeometry.covers(CGRect(x: 0, y: 38, width: 756, height: 944), screen: screen))
  }

  func testHiddenShelvesComeBackAtTheBottomEdge() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    func revealed(_ y: CGFloat, showing: Bool) -> Bool {
      DockGeometry.revealed(pointer: CGPoint(x: 100, y: y), screen: screen, shelfHeight: 64, showing: showing)
    }
    XCTAssertTrue(revealed(0, showing: false))
    XCTAssertFalse(revealed(40, showing: false))
    XCTAssertTrue(revealed(40, showing: true))
    XCTAssertFalse(revealed(200, showing: true))
  }

  func testRatesStayShort() {
    XCTAssertEqual(SystemSampler.rate(989), "989 B/s")
    XCTAssertEqual(SystemSampler.rate(999.7), "1 KB/s")
    XCTAssertEqual(SystemSampler.rate(93_400), "93 KB/s")
    XCTAssertEqual(SystemSampler.rate(999_700), "1.0 MB/s")
    XCTAssertEqual(SystemSampler.rate(42_600_000), "43 MB/s")
  }

  func testLoadColoursAndTextColour() {
    XCTAssertEqual(LoadLevel(.cpu, 0.3), .normal)
    XCTAssertEqual(LoadLevel(.cpu, 0.7), .high)
    XCTAssertEqual(LoadLevel(.cpu, 0.9), .heavy)
    XCTAssertEqual(LoadLevel(.battery, 0.9), .normal)
    XCTAssertEqual(LoadLevel(.battery, 0.1), .heavy)
    XCTAssertTrue(DockTone.needsLightText(brightness: 0.47))
    XCTAssertFalse(DockTone.needsLightText(brightness: 0.9))
  }

  func testAppsBehindTheFigures() {
    var sampler = ProcessSampler()
    XCTAssertFalse(sampler.sample(.memory)?.isEmpty ?? true)
    for tab in [DockTab.gpu, .network, .disk] {
      XCTAssertNil(sampler.sample(tab))
      Thread.sleep(forTimeInterval: 1)
      let rows = sampler.sample(tab)
      XCTAssertNotNil(rows)
      print(tab.rawValue, (rows ?? []).prefix(3).map { "\($0.name) \(Int($0.value))" })
    }
  }

  @MainActor func testScreenshotPreviewAndPicturesCanBeDropped() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
      NSColor.red.setFill()
      rect.fill()
      return true
    }
    let png = try XCTUnwrap(
      image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
    let shot = folder.appendingPathComponent("shot.png")
    try png.write(to: shot)

    let preview = try XCTUnwrap(ShotPreview.provider(file: shot))
    let dropped = await DockDrop.file(from: preview, saveTo: folder)
    XCTAssertEqual(dropped?.standardizedFileURL.path, shot.standardizedFileURL.path)

    let loose = await DockDrop.file(from: NSItemProvider(object: image), saveTo: folder.appendingPathComponent("kept"))
    let saved = try XCTUnwrap(loose)
    XCTAssertNotNil(NSImage(contentsOf: saved))
    XCTAssertEqual(saved.deletingLastPathComponent().lastPathComponent, "kept")
  }

  func testLifeStats() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2030, month: 1, day: 1, hour: 12)))
    let birthday = try XCTUnwrap(calendar.date(from: DateComponents(year: 1990, month: 1, day: 1, hour: 12)))
    let stats = LifeStat.stats(birthday: birthday, years: 80, now: now, calendar: calendar)
    XCTAssertEqual(stats.first { $0.label == "Life" }?.value, "50.0%")
    XCTAssertEqual(stats.first { $0.label == "Today" }?.value, "50%")
    XCTAssertNil(LifeStat.stats(birthday: nil, years: 80, now: now).first { $0.label == "Age" })
  }

  func testSystemReadingsAndCommands() {
    var sampler = SystemSampler()
    _ = sampler.sample()
    Thread.sleep(forTimeInterval: 0.3)
    let readings = sampler.sample()
    XCTAssertTrue([SystemMetric.cpu, .memory, .disk, .down, .up].allSatisfy { metric in readings.contains { $0.metric == metric } })
    XCTAssertTrue(readings.compactMap(\.fraction).allSatisfy { (0...1).contains($0) })
    print(readings.map { "\($0.metric.rawValue)=\($0.value) \($0.detail)" })
    XCTAssertEqual(DockCommand.run("printf '1\\n2\\n3\\n4\\n5\\n'"), "1\n2\n3\n4")
    XCTAssertEqual(DockCommand.run("sleep 5", timeout: 0.5), "Timed out")
  }

  @MainActor func testShelfRenders() async throws {
    guard let path = ProcessInfo.processInfo.environment["DOCK_CAPTURE"] else {
      throw XCTSkip("Set DOCK_CAPTURE to a folder to capture the Dock shelf.")
    }
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = DockShelfStore(defaults: defaults)
    store.config.left = [DockWidget(kind: .files), DockWidget(kind: .system)]
    store.config.right = DockConfig().right
    store.config.birthday = Date(timeIntervalSinceNow: -25 * 365.25 * 86_400)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    store.add(["README.md", "Package.swift", "Artwork/Sweetmac.icns"].map { root.appendingPathComponent($0) })

    func capture(_ view: some View, _ file: String, _ size: CGSize) async throws {
      let host = NSHostingView(rootView: view)
      host.sizingOptions = []
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      try await Task.sleep(for: .seconds(3))
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: path + "/\(file).png"))
      window.close()
    }
    try await capture(DockDetail(tab: .memory) {}, "detail", CGSize(width: 380, height: 340))
    try await capture(DockShelfView(side: .right, store: store) {}, "squashed", CGSize(width: 180, height: 70))
    for side in DockSide.allCases {
      try await capture(
        DockShelfView(side: side, store: store) {}, side.rawValue, CGSize(width: side == .left ? 560 : 440, height: 70))
    }
    try await capture(
      DockShelfSettings(store: store), "settings", CGSize(width: 700, height: 760))
  }
}
