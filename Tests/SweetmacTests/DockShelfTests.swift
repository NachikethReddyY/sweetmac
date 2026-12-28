import SwiftUI
import XCTest

@testable import Sweetmac

final class DockShelfTests: XCTestCase {
  func testCardsFollowYourOrderAndUrgentOnesGoFirst() {
    let present: Set<StackCard> = [.player, .event, .download]
    XCTAssertEqual(StackRules.pages(present: present, priority: [], off: [], urgent: []), [.event, .player, .download])
    XCTAssertEqual(
      StackRules.pages(present: present, priority: [.download, .player], off: [], urgent: []),
      [.download, .player, .event])
    XCTAssertEqual(
      StackRules.pages(present: present, priority: [.download], off: [.player], urgent: [.event]), [.event, .download])
    XCTAssertEqual(StackRules.pages(present: [], priority: [], off: [], urgent: [.event]), [])
    XCTAssertEqual(StackRules.priority([.player, .player]).count, StackCard.allCases.count)
  }

  func testTheCardYouFlippedToStaysWhileItExists() {
    XCTAssertEqual(StackRules.front(pages: [.event, .player], picked: .player), .player)
    XCTAssertEqual(StackRules.front(pages: [.event, .player], picked: .timer), .event)
    XCTAssertNil(StackRules.front(pages: [], picked: .player))
  }

  func testThePlayerAndActivitiesGatherIntoTheSmartCardOnce() throws {
    let name = "stack-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = DockShelfStore(defaults: defaults)
    store.config.left = [DockWidget(kind: .clock), DockWidget(kind: .activities)]
    store.config.right = [DockWidget(kind: .music), DockWidget(kind: .files)]
    store.addStack()
    XCTAssertEqual(store.config.left.map(\.kind), [.clock])
    XCTAssertEqual(store.config.right.map(\.kind), [.stack, .files])
    XCTAssertTrue(store.config.hasPlayer)
    store.setCard(.player, shown: false)
    XCTAssertFalse(store.config.hasPlayer)
    store.moveCard(.event, by: -1)
    XCTAssertEqual(StackRules.priority(store.config.cards).first, .event, "Already first")
    store.promote(.download)
    XCTAssertEqual(StackRules.priority(store.config.cards).prefix(2), [.download, .event])
    store.config.right = [DockWidget(kind: .music)]
    store.addStack()
    XCTAssertEqual(store.config.right.map(\.kind), [.music], "Only once")
    let reopened = DockShelfStore(defaults: defaults)
    XCTAssertEqual(reopened.config.off, [.player])
  }

  func testAFolderListIsSortedAndSkipsHiddenFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("peek-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for (name, age) in [("b.txt", 30.0), ("a.txt", 90.0), (".hidden", 1.0), ("c.txt", 5.0)] {
      let file = folder.appendingPathComponent(name)
      try Data().write(to: file)
      try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
    }
    XCTAssertEqual(FolderEntry.list(folder, byName: false)?.map(\.url.lastPathComponent), ["c.txt", "b.txt", "a.txt"])
    XCTAssertEqual(FolderEntry.list(folder, byName: true)?.map(\.url.lastPathComponent), ["a.txt", "b.txt", "c.txt"])
    XCTAssertEqual(FolderEntry.list(folder, byName: true, limit: 2)?.count, 2)
    XCTAssertNil(FolderEntry.list(folder.appendingPathComponent("gone"), byName: true))
  }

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
    let rest = DockGeometry.frames(screen: screen, visible: visible, dock: 320...1120, gap: 8, height: 64)
    XCTAssertEqual(rest[.left]?.maxX, 312)
    XCTAssertEqual(rest[.left]?.minX, 8)
    XCTAssertEqual(rest[.right]?.minX, 1128)
    XCTAssertEqual(rest[.right]?.maxX, 1432)
    // A magnified Dock grows unevenly, and each shelf gives way by its own side.
    let magnified = DockGeometry.frames(screen: screen, visible: visible, dock: 280...1250, gap: 8, height: 64)
    XCTAssertEqual(magnified[.left]?.width, 264)
    XCTAssertEqual(magnified[.right]?.minX, 1258)
    XCTAssertEqual(magnified[.right]?.width, 174)
    XCTAssertTrue(DockGeometry.frames(screen: screen, visible: visible, dock: 40...1400, gap: 8, height: 64).isEmpty)
    let sideDock = DockGeometry.frames(
      screen: screen, visible: CGRect(x: 70, y: 0, width: 1370, height: 875), dock: nil, gap: 8, height: 64)
    XCTAssertEqual(sideDock[.left]?.minX, 78)
  }

  func testMagnificationFollowsTheDockAndNeverReorders() {
    XCTAssertEqual(DockGeometry.magnification(on: false, largeSize: 128, height: 48), 1)
    XCTAssertEqual(DockGeometry.magnification(on: true, largeSize: 51, height: 48), 1.5)
    XCTAssertEqual(DockGeometry.magnification(on: true, largeSize: 40, height: 86), 1)
    XCTAssertEqual(DockGeometry.magnify(distance: 0, magnification: 2, height: 64).scale, 2)
    XCTAssertEqual(DockGeometry.magnify(distance: 500, magnification: 2, height: 64).scale, 1)
    var last = -CGFloat.infinity
    for distance in stride(from: CGFloat(-200), through: 200, by: 5) {
      let place = distance + DockGeometry.magnify(distance: distance, magnification: 2, height: 64).shift
      XCTAssertGreaterThan(place, last)
      last = place
    }
  }

  func testSavedLayoutIsRearrangedOnce() throws {
    let name = "arrange-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = DockShelfStore(defaults: defaults)
    store.config.left = [DockWidget(kind: .files)]
    store.config.right = [DockWidget(kind: .system), DockWidget(kind: .downloads)]
    store.arrange()
    XCTAssertEqual(store.config.left.map(\.kind), [.system, .music])
    XCTAssertEqual(store.config.right.map(\.kind), [.files, .downloads])
    store.config.left = []
    store.arrange()
    XCTAssertTrue(store.config.left.isEmpty)
  }

  func testPlayerReadsSourcesAndOnlyPutsPlainIdsBack() {
    let line = "12\t34\thttps://www.youtube.com/watch?v=abc\tpaused\ttrue\t(3) A song - YouTube\n9\t1\thttps://vimeo.com/x\t\tfalse\tEmpty"
    let tabs = MediaScript.tabs(from: line, browser: "com.ardia.browser")
    XCTAssertEqual(tabs.map(\.title), ["A song"])
    XCTAssertEqual(tabs.first?.playing, false)
    XCTAssertEqual(tabs.first?.artwork?.absoluteString, "https://i.ytimg.com/vi/abc/mqdefault.jpg")
    let odd = MediaSource(place: .tab(browser: "b", window: "1\" & quit", tab: "2"), title: "", detail: "")
    XCTAssertFalse(MediaScript.control(odd, .play).contains("1\" &"))
    XCTAssertEqual(MediaScript.player(.spotify, from: "").detail, "Stopped")
    XCTAssertEqual(MediaScript.player(.spotify, from: "Song\nBand\nplaying\n").playing, true)
  }

  func testRevealingATabQuotesItsTitle() {
    let script = MediaScript.reveal("com.ardia.browser", title: "A \"quoted\" show")
    XCTAssertTrue(script.contains("focus t"))
    XCTAssertTrue(script.contains("\\\"quoted\\\""))
  }

  func testSilenceHidesThePlayer() {
    let widgets = [DockWidget(kind: .system), DockWidget(kind: .music)]
    XCTAssertEqual(DockLayout.shown(widgets, playing: false).map(\.kind), [.system])
    XCTAssertEqual(DockLayout.shown(widgets, playing: true).map(\.kind), [.system, .music])
  }

  func testSectionsGrowWithWhatTheyHold() throws {
    let files = DockWidget(kind: .files)
    let empty = try XCTUnwrap(DockLayout.natural(files, content: DockContent()))
    let two = try XCTUnwrap(DockLayout.natural(files, content: DockContent(files: 2)))
    XCTAssertEqual(empty, 60)
    XCTAssertGreaterThan(two, empty)
    XCTAssertEqual(DockLayout.natural(files, content: DockContent(files: 100)), 340)

    let widgets = [DockWidget(kind: .activities), DockWidget(kind: .clock)]
    XCTAssertEqual(DockLayout.shown(widgets, playing: false).map(\.kind), [.clock])
    XCTAssertEqual(DockLayout.shown(widgets, playing: false, active: true).map(\.kind), [.activities, .clock])

    // A shelf takes the room it needs when there is room to take.
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1243)
    let frames = DockGeometry.frames(
      screen: screen, visible: screen, dock: 771...1149, gap: 8, height: 46, wanted: [.left: 900])
    XCTAssertEqual(frames[.left]?.width, (900 * 46 / 64.0).rounded(.down))
    XCTAssertEqual(frames[.right]?.width, 560)
  }

  func testEventsAreShownShortlyBeforeTheyStart() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    XCTAssertTrue(DockActivities.soon(now.addingTimeInterval(1800), now: now))
    XCTAssertFalse(DockActivities.soon(now.addingTimeInterval(7200), now: now))
    XCTAssertFalse(DockActivities.soon(now.addingTimeInterval(-600), now: now))
    XCTAssertEqual(DockActivities.countdown(to: now.addingTimeInterval(90), now: now), "2 min")
    XCTAssertEqual(DockActivities.countdown(to: now, now: now), "Now")
  }

  func testExtrasAreAddedToASavedShelfOnce() throws {
    let name = "extras-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = DockShelfStore(defaults: defaults)
    store.config.left = [DockWidget(kind: .system), DockWidget(kind: .music)]
    store.addExtras()
    XCTAssertEqual(store.config.left.map(\.kind), [.clock, .system, .activities, .music])
    store.config.right = [DockWidget(kind: .actions), DockWidget(kind: .files)]
    store.dropActions()
    store.config.left = [DockWidget(kind: .music), DockWidget(kind: .clock)]
    store.config.right = [DockWidget(kind: .desktops), DockWidget(kind: .files)]
    store.movePlayer()
    XCTAssertEqual(store.config.left.map(\.kind), [.clock])
    XCTAssertEqual(store.config.right.map(\.kind), [.desktops, .music, .files])
    store.config.left = [DockWidget(kind: .music), DockWidget(kind: .clock)]
    store.config.right = [DockWidget(kind: .desktops), DockWidget(kind: .files)]
    store.swapSides()
    XCTAssertEqual(store.config.left.map(\.kind), [.clock, .desktops])
    XCTAssertEqual(store.config.right.map(\.kind), [.music, .files])
    store.config.right = [DockWidget(kind: .files)]
    XCTAssertEqual(store.config.right.map(\.kind), [.files])
    store.config.left = []
    store.addExtras()
    XCTAssertTrue(store.config.left.isEmpty)
  }

  @MainActor func testWhatMacOSSaysIsPlayingWins() throws {
    let reply = #"{"app":"b","title":"(2) Show - YouTube","playing":false,"rate":1,"duration":60,"artId":"x","art":null}"#
    let now = try XCTUnwrap(NowPlaying.parse(reply)).now
    XCTAssertTrue(now.playing)
    XCTAssertNil(NowPlaying.parse(""))

    let tab = { (title: String, playing: Bool?) in
      MediaSource(place: .tab(browser: "b", window: "1", tab: title), title: title, detail: "site", playing: playing)
    }
    // A browser that won't say is left out; what macOS names is added, borrowing its tab's details.
    let merged = DockMedia.merge(players: [], tabs: [tab("Other", nil), tab("Show", nil)], now: now)
    XCTAssertEqual(merged.map(\.title), ["Show"])
    XCTAssertEqual(merged.first?.detail, "site")
    XCTAssertEqual(merged.first?.remote, true)
    // A tab that already reports itself isn't listed twice.
    XCTAssertEqual(DockMedia.merge(players: [], tabs: [tab("Show", true)], now: now).count, 1)
  }

  func testSectionsFillTheShelfWithoutOverlapping() {
    let filled = DockLayout.sections([nil, 190, 100], width: 640, spacing: 10, towardEnd: true)
    XCTAssertEqual(filled.map(\.width), [330, 190, 100])
    XCTAssertEqual(filled.map(\.x), [0, 340, 540])
    // With nothing to stretch, they gather beside the Dock.
    XCTAssertEqual(DockLayout.sections([100, 100], width: 640, spacing: 10, towardEnd: true).first?.x, 430)
    XCTAssertEqual(DockLayout.sections([100, 100], width: 640, spacing: 10, towardEnd: false).first?.x, 0)
    let tight = DockLayout.sections([300, nil, 200], width: 300, spacing: 10, towardEnd: false)
    XCTAssertEqual(tight[1].width, DockLayout.narrowest, accuracy: 0.001)
    XCTAssertEqual(tight[2].x + tight[2].width, 300, accuracy: 0.001)
  }

  func testShelvesAreAsTallAsTheDock() {
    XCTAssertEqual(DockGeometry.height(dock: 37, reserved: 90, tileSize: 64), 37)
    XCTAssertEqual(DockGeometry.height(dock: nil, reserved: 54, tileSize: 64), 48)
    XCTAssertEqual(DockGeometry.height(dock: nil, reserved: 0, tileSize: 34), 48)
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1200)
    for height: CGFloat in [34, 86, 140] {
      let frames = DockGeometry.frames(
        screen: screen, visible: screen, dock: 700...1220, gap: 8, height: height)
      XCTAssertEqual(frames[.left]?.height, height)
      XCTAssertEqual(frames[.left]?.minY, DockGeometry.inset)
    }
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
    XCTAssertTrue(DockTone.lightGlass(brightness: 0.9, wasLight: false))
    XCTAssertFalse(DockTone.lightGlass(brightness: 0.2, wasLight: true))
    XCTAssertTrue(DockTone.lightGlass(brightness: 0.6, wasLight: true))
    XCTAssertFalse(DockTone.lightGlass(brightness: 0.6, wasLight: false))
    XCTAssertEqual(DockTone.shade(brightness: 0.1), 0.2)
    XCTAssertEqual(DockTone.shade(brightness: 1), 0.5)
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

  func testShelvesFollowTheSlidingDock() {
    let dock = { (top: CGFloat) in CGRect(x: 300, y: top, width: 600, height: 60) }
    XCTAssertEqual(DockGeometry.shown(dock: dock(936), screenBottom: 1000), 1)
    XCTAssertEqual(DockGeometry.shown(dock: dock(970), screenBottom: 1000), 0.5)
    XCTAssertEqual(DockGeometry.shown(dock: dock(1000), screenBottom: 1000), 0)
  }
}
