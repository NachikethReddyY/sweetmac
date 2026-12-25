import SwiftUI
import XCTest

@testable import Sweetmac

/// Watched folders, selected text, holding windows, hiding from the Dock and the meeting countdown.
final class BorrowedTests: XCTestCase {
  // MARK: Watched folders

  func testOnlyNewPicturesInAnotherFormatAreConverted() {
    let old: WatchedFolder.Listing = ["/a/one.heic": 1, "/a/two.png": 2]
    // One renamed, one saved again in place, one new.
    let new: WatchedFolder.Listing = ["/a/uno.heic": 1, "/a/two.png": 9, "/a/three.heic": 3]
    XCTAssertEqual(WatchedFolder.added(from: old, to: new).map(\.path), ["/a/three.heic"])
    func converts(_ name: String, _ format: ImageFormat) -> Bool {
      WatchedFolder.converts(URL(fileURLWithPath: "/a/" + name), to: format)
    }
    XCTAssertTrue(converts("a.HEIC", .jpg))
    XCTAssertFalse(converts("a.jpeg", .jpg))
    XCTAssertFalse(converts("a.jpg", .jpg))
    XCTAssertFalse(converts("a.pdf", .jpg))
    XCTAssertFalse(converts("a.mov", .jpg))
  }

  @MainActor func testAPictureDroppedInAWatchedFolderIsConvertedOnce() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "watched-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: folder.appending(path: "before.png"))

    let name = "watched-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let watched = WatchedFolders(defaults: defaults)
    watched.setEnabled(true)
    watched.add(folder)
    XCTAssertEqual(WatchedFolders(defaults: defaults).folders, watched.folders)
    try png.write(to: folder.appending(path: "after.png"))
    try await Task.sleep(for: .seconds(5))
    watched.setEnabled(false)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
    XCTAssertEqual(names, ["after.jpg", "after.png", "before.png"])
  }

  @MainActor func testAMissingFolderSaysSo() throws {
    let name = "watched-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let watched = WatchedFolders(defaults: defaults)
    watched.setEnabled(true)
    watched.add(URL(fileURLWithPath: "/nowhere/\(name)"))
    XCTAssertEqual(watched.problems.count, 1)
    watched.remove(watched.folders[0].id)
    XCTAssertTrue(watched.problems.isEmpty)
  }

  // MARK: Selected text

  func testDatesAndFilesAreReadFromSelectedText() throws {
    let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-25T09:00:00Z"))
    let event = try XCTUnwrap(SelectedText.event(in: "Lunch with Sam on 14 March 2031 at 1:30 PM", now: now))
    let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: event.start)
    XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute], [2031, 3, 14, 13, 30])
    XCTAssertEqual(event.end.timeIntervalSince(event.start), 3600)
    XCTAssertNil(SelectedText.event(in: "It opened on 14 March 2011 at 1:30 PM", now: now))
    XCTAssertNil(SelectedText.event(in: "Nothing here", now: now))
    XCTAssertEqual(SelectedText.file(in: "/usr/bin")?.path, "/usr/bin")
    for text in ["/", "/no/such/file", "usr/bin", "/usr/bin\nls"] { XCTAssertNil(SelectedText.file(in: text), text) }
  }

  func testTheCalendarFileKeepsPunctuationInItsPlace() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let file = SelectedText.calendarFile(
      title: "Lunch, then; walk", notes: "One\nEND:VEVENT", start: start, end: start.addingTimeInterval(3600), now: start)
    XCTAssertTrue(file.contains("\r\nDTSTART:20270115T080000Z\r\nDTEND:20270115T090000Z\r\n"))
    XCTAssertTrue(file.contains("SUMMARY:Lunch\\, then\\; walk\r\n"))
    // Text can't add lines of its own.
    XCTAssertTrue(file.contains("DESCRIPTION:One\\nEND:VEVENT\r\n"))
  }

  // MARK: Windows and the Dock

  func testGrabKeysMustMatchExactly() {
    XCTAssertNil(WindowGrab.off.resizes([]))
    XCTAssertEqual(WindowGrab.controlCommand.resizes([.maskControl, .maskCommand]), false)
    XCTAssertEqual(WindowGrab.controlCommand.resizes([.maskControl, .maskCommand, .maskShift, .maskAlphaShift]), true)
    XCTAssertNil(WindowGrab.controlCommand.resizes([.maskCommand]))
    XCTAssertNil(WindowGrab.controlCommand.resizes([.maskControl, .maskCommand, .maskAlternate]))
  }

  func testResizingKeepsTheOppositeCornerStill() {
    let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
    let change = CGSize(width: 50, height: 20)
    XCTAssertEqual(
      WindowController.resized(frame, by: change, left: false, bottom: false), CGRect(x: 100, y: 100, width: 450, height: 320))
    XCTAssertEqual(
      WindowController.resized(frame, by: change, left: true, bottom: true), CGRect(x: 150, y: 120, width: 350, height: 280))
    // Past the smallest size, the far corner still doesn't move.
    let small = WindowController.resized(frame, by: CGSize(width: 900, height: 900), left: true, bottom: true)
    XCTAssertEqual(CGPoint(x: small.maxX, y: small.maxY), CGPoint(x: 500, y: 400))
  }

  func testHoldingOrDraggingADockIconIsNotAClick() {
    XCTAssertTrue(DockPeek.isClick(from: .zero, to: CGPoint(x: 2, y: 2), held: 0.1))
    XCTAssertFalse(DockPeek.isClick(from: .zero, to: .zero, held: 0.6))
    XCTAssertFalse(DockPeek.isClick(from: .zero, to: CGPoint(x: 20, y: 0), held: 0.1))
  }

  // MARK: Apps, files and the web

  func testAppsAreRankedByHowTheNameStarts() {
    let apps = ["Visual Studio Code", "Code Runner", "Encoder", "Notes", "System Settings"].map {
      AppIndex.Entry(name: $0, url: URL(fileURLWithPath: "/Applications/\($0).app"))
    }
    func find(_ text: String) -> [String] { AppIndex.search(text, in: apps).map(\.name) }
    XCTAssertEqual(find("code"), ["Code Runner", "Visual Studio Code", "Encoder"])
    XCTAssertEqual(find("vsc"), ["Visual Studio Code"])
    XCTAssertEqual(find("system set"), ["System Settings"])
    XCTAssertEqual(find("zzz"), [])
    XCTAssertTrue(AppIndex.installed().contains { $0.url.lastPathComponent == "Finder.app" })
    XCTAssertTrue(AppIndex.installed().contains { $0.url.lastPathComponent == "System Settings.app" })
  }

  func testFileAndWebSearchesAreSpelledSafely() {
    XCTAssertNil(FileSearch.query(" "))
    XCTAssertEqual(FileSearch.query("tax 20*"), #"kMDItemFSName == "*tax*"cd && kMDItemFSName == "*20\**"cd"#)
    XCTAssertEqual(FileSearch.query(#"a""#), #"kMDItemFSName == "*a\"*"cd"#)
    // Odd characters must not make the search itself fail.
    for text in [#"a""#, "a*", #"a\"#, "(a) && b"] {
      XCTAssertNotNil(MDQueryCreate(nil, FileSearch.query(text)! as CFString, nil, nil), text)
    }
    XCTAssertEqual(WebSearch.google.link("c++ & tea")?.absoluteString, "https://www.google.com/search?q=c%2B%2B%20%26%20tea")
    XCTAssertNil(WebSearch.off.link("tea"))
  }

  @MainActor func testAppShortcutsAreKept() throws {
    let name = "apps-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let shortcuts = AppShortcuts(defaults: defaults)
    let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    shortcuts.add(finder)
    shortcuts.add(finder)
    XCTAssertEqual(shortcuts.apps.map(\.name), ["Finder"])
    shortcuts.register(.standard, for: shortcuts.apps[0].id)
    XCTAssertEqual(AppShortcuts(defaults: defaults).apps, shortcuts.apps)
    XCTAssertEqual(shortcuts.apps[0].key, .standard)
    shortcuts.remove(shortcuts.apps[0].id)
    XCTAssertTrue(AppShortcuts(defaults: defaults).apps.isEmpty)
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawBorrowed`
  @MainActor func testDrawBorrowed() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String) throws {
      let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(0.6))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
      window.orderOut(nil)
    }
    let name = "watched-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let watched = WatchedFolders(defaults: defaults)
    watched.add(URL(fileURLWithPath: "/Users/sam/Downloads"))
    watched.add(URL(fileURLWithPath: "/Volumes/Camera/Photos"), format: .webp)
    watched.setEnabled(true)
    try draw(WatchedFoldersView(watched: watched).padding(28), CGSize(width: 640, height: 200), "watched")
    try draw(WindowSettings(), CGSize(width: 640, height: 1000), "windows")
    let apps = AppShortcuts(defaults: defaults)
    apps.add(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
    apps.add(URL(fileURLWithPath: "/System/Applications/Notes.app"))
    apps.register(NoteShortcut(key: 3, flags: 0, label: "⌥⌘F"), for: apps.apps[0].id)
    try draw(
      Form { FindSettings(); AppShortcutSettings(shortcuts: apps) }.formStyle(.grouped), CGSize(width: 640, height: 520),
      "app-settings")
  }
}
