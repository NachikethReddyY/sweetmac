import AppKit
import SwiftUI
import XCTest
@testable import FolderPeek

final class FolderPeekTests: XCTestCase {
  private var home: URL!

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "FolderPeek-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    run("/bin/chmod", ["-R", "u+rwx", home.path])
    try FileManager.default.removeItem(at: home)
  }

  // MARK: Making things to look at

  @discardableResult private func run(_ tool: String, _ arguments: [String], in folder: URL? = nil) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
  }

  @discardableResult private func file(_ path: String, _ size: Int = 10) throws -> URL {
    let url = home.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 65, count: size).write(to: url)
    return url
  }

  private func folder(_ path: String) throws -> URL {
    let url = home.appending(path: path)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func picture(_ path: String, _ width: Int, _ height: Int, _ colors: [NSColor], symbol: String) throws {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let area = NSRect(x: 0, y: 0, width: width, height: height)
    NSGradient(colors: colors)?.draw(in: area, angle: 60)
    let config = NSImage.SymbolConfiguration(pointSize: CGFloat(min(width, height)) * 0.4, weight: .medium)
      .applying(.init(paletteColors: [.white]))
    if let mark = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
      mark.draw(at: NSPoint(x: area.midX - mark.size.width / 2, y: area.midY - mark.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
    }
    NSGraphicsContext.restoreGraphicsState()
    let url = home.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
  }

  private func read(_ url: URL, _ limits: ArchiveLimits = ArchiveLimits()) throws -> ([ArchiveEntry], ArchiveSummary) {
    var entries: [ArchiveEntry] = []
    let summary = try ArchiveReader.read(url, limits: limits) { entries += $0 }
    return (entries, summary)
  }

  private func names(_ entries: [ArchiveEntry]) -> [String] { entries.map { $0.path.joined(separator: "/") }.sorted() }

  private func problem(_ url: URL) -> PeekProblem? {
    do {
      _ = try read(url)
      return nil
    } catch { return error as? PeekProblem }
  }

  /// A zip written by hand, to say things real tools won't.
  private func zip(_ names: [(name: [UInt8], flags: UInt16, mode: UInt32)], claims: Int? = nil) -> Data {
    func two(_ value: Int) -> [UInt8] { [UInt8(value & 255), UInt8(value >> 8 & 255)] }
    func four(_ value: Int) -> [UInt8] { two(value & 0xFFFF) + two(value >> 16 & 0xFFFF) }
    var body: [UInt8] = [], index: [UInt8] = []
    for entry in names {
      let start = body.count
      let shared = two(20) + two(Int(entry.flags)) + two(0) + two(0) + two(0x5A21) + four(0) + four(0) + four(0) + two(entry.name.count) + two(0)
      body += four(0x0403_4B50) + shared + entry.name
      index += four(0x0201_4B50) + two(0x031E) + shared + two(0) + two(0) + two(0) + four(Int(entry.mode) << 16) + four(start) + entry.name
    }
    let count = two(claims ?? names.count)
    return Data(body + index + four(0x0605_4B50) + two(0) + two(0) + count + count + four(index.count) + four(body.count) + two(0))
  }

  private func text(_ name: String) -> (name: [UInt8], flags: UInt16, mode: UInt32) { (Array(name.utf8), 0x0800, 0x8000) }

  @MainActor private func options(_ change: (PeekOptions) -> Void = { _ in }) throws -> PeekOptions {
    let name = "FolderPeekTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    let options = PeekOptions(defaults: defaults)
    change(options)
    return options
  }

  @MainActor private func settle(_ model: PeekModel, _ seconds: Double = 10, until done: ((PeekModel) -> Bool)? = nil) {
    let end = Date() + seconds
    while Date() < end, !(done?(model) ?? (!model.isLoading && !model.isCounting && model.hasContent)) {
      RunLoop.current.run(until: Date() + 0.01)
    }
    RunLoop.current.run(until: Date() + 0.05)
  }

  @MainActor private func open(_ url: URL, _ options: PeekOptions? = nil) throws -> PeekModel {
    let model = PeekModel(url, options: try options ?? self.options())
    model.start()
    settle(model)
    return model
  }

  // MARK: Zip

  func testZipListsNamesSizesAndFolders() throws {
    try file("src/one.txt", 1_234)
    try file("src/deep/two.txt", 5)
    XCTAssertEqual(run("/usr/bin/zip", ["-r", "-q", "../a.zip", "."], in: home.appending(path: "src")), 0)
    let (entries, summary) = try read(home.appending(path: "a.zip"))
    XCTAssertEqual(names(entries), ["deep", "deep/two.txt", "one.txt"])
    XCTAssertEqual(entries.first { $0.path == ["one.txt"] }?.size, 1_234)
    XCTAssertEqual(entries.first { $0.path == ["deep"] }?.isFolder, true)
    let age = try XCTUnwrap(entries.first { $0.path == ["one.txt"] }?.modified).timeIntervalSinceNow
    XCTAssertLessThan(abs(age), 60)
    XCTAssertEqual(summary, ArchiveSummary())
  }

  func testLockedEmptyAndPrefixedZips() throws {
    try file("s.txt")
    XCTAssertEqual(run("/usr/bin/zip", ["-q", "-P", "secret", "locked.zip", "s.txt"], in: home), 0)
    let (entries, summary) = try read(home.appending(path: "locked.zip"))
    XCTAssertEqual(entries.first?.isLocked, true)
    XCTAssertTrue(summary.hasLocked)

    let empty = home.appending(path: "empty.zip")
    try zip([]).write(to: empty)
    XCTAssertEqual(try read(empty).0, [])

    let shifted = home.appending(path: "shifted.zip")
    try (Data("PK a program first".utf8) + zip([text("a.txt")])).write(to: shifted)
    XCTAssertEqual(names(try read(shifted).0), ["a.txt"])
  }

  func testStrangeZipNames() throws {
    let url = home.appending(path: "odd.zip")
    try zip([
      text("../../etc/passwd"), text("/abs.txt"), text("photo\u{202E}gnp.exe"), text("a\nrm -rf.txt"),
      ([0x82, 0x2E, 0x74], 0, 0x8000), (Array("link".utf8), 0, 0xA000), text("./x//y.txt"),
    ]).write(to: url)
    let (entries, summary) = try read(url)
    XCTAssertEqual(summary.unsafe, 2)
    XCTAssertEqual(entries[0].path, ["etc", "passwd"])
    XCTAssertEqual(entries[4].path, ["é.t"])
    XCTAssertTrue(entries[5].isLink)
    XCTAssertEqual(entries[6].path, ["x", "y.txt"])
    XCTAssertEqual(PeekName.clean("photo\u{202E}gnp.exe"), "photo\u{FFFD}gnp.exe")
    XCTAssertFalse(PeekName.clean("a\nrm").contains("\n"))
    XCTAssertEqual(PeekName.clean("a:b", onDisk: true), "a/b")
  }

  func testDamagedZips() throws {
    let good = zip((0..<50).map { text("file\($0).txt") })
    let url = home.appending(path: "bad.zip")
    try good.prefix(good.count / 2).write(to: url)
    XCTAssertEqual(problem(url), .damaged)
    try Data().write(to: url)
    XCTAssertEqual(problem(url), .damaged)
    try zip([text("a.txt")], claims: 900).write(to: url)
    let (entries, summary) = try read(url)
    XCTAssertEqual(entries.count, 1)
    XCTAssertTrue(summary.isDamaged)
    // Whatever bytes change, it must neither crash nor hang.
    var random = SystemRandomNumberGenerator()
    for _ in 0..<1_500 {
      var broken = good
      for _ in 0..<4 { broken[Int.random(in: 0..<broken.count, using: &random)] = .random(in: 0...255, using: &random) }
      try broken.write(to: url)
      _ = try? read(url)
    }
  }

  func testLimits() throws {
    let url = home.appending(path: "many.zip")
    try zip((0..<3_000).map { text("f\($0)") }).write(to: url)
    let (entries, summary) = try read(url, ArchiveLimits(entries: 1_000))
    XCTAssertEqual(entries.count, 1_000)
    XCTAssertTrue(summary.isCut)
    try zip([text(Array(repeating: "d", count: 500).joined(separator: "/")), text("ok")]).write(to: url)
    let deep = try read(url)
    XCTAssertEqual(names(deep.0), ["ok"])
    XCTAssertTrue(deep.1.isCut)
  }

  // MARK: Tar

  func testTarFamily() throws {
    let long = String(repeating: "long name ", count: 18) + "é.txt"
    try file("src/one.txt", 100_000)
    try file("src/deep/\(long)", 5)
    try FileManager.default.createSymbolicLink(at: home.appending(path: "src/link"), withDestinationURL: home)
    for (name, flags) in [("a.tar", "-cf"), ("a.tar.gz", "-czf"), ("a.tar.bz2", "-cjf"), ("a.tar.xz", "-cJf")] {
      for format in ["pax", "gnutar"] {
        XCTAssertEqual(run("/usr/bin/tar", ["--format", format, flags, "../\(name)", "."], in: home.appending(path: "src")), 0)
        let (entries, summary) = try read(home.appending(path: name))
        let shown = names(entries.filter { !$0.path.isEmpty && !$0.path.last!.hasPrefix("._") }).map(\.precomposedStringWithCanonicalMapping)
        XCTAssertEqual(shown, ["deep", "deep/\(long)", "link", "one.txt"].sorted(), "\(name) \(format)")
        XCTAssertEqual(entries.first { $0.path == ["one.txt"] }?.size, 100_000)
        XCTAssertEqual(entries.first { $0.path == ["link"] }?.isLink, true)
        XCTAssertEqual(summary, ArchiveSummary(), "\(name) \(format)")
      }
    }
  }

  func testTarsThatEndEarlyOrUnpackForever() throws {
    try file("src/a.txt", 300_000)
    try file("src/b.txt", 300_000)
    XCTAssertEqual(run("/usr/bin/tar", ["-cf", "../a.tar", "a.txt", "b.txt"], in: home.appending(path: "src")), 0)
    let whole = try Data(contentsOf: home.appending(path: "a.tar"))
    let cut = home.appending(path: "cut.tar")
    try whole.prefix(200_000).write(to: cut)
    let (entries, summary) = try read(cut)
    XCTAssertTrue(names(entries).contains("a.txt"))
    XCTAssertTrue(summary.isDamaged)

    XCTAssertEqual(run("/usr/bin/tar", ["-czf", "../a.tgz", "a.txt", "b.txt"], in: home.appending(path: "src")), 0)
    let bomb = try read(home.appending(path: "a.tgz"), ArchiveLimits(unpackedBytes: 1_000))
    XCTAssertTrue(bomb.1.isCut)

    let packed = try Data(contentsOf: home.appending(path: "a.tgz"))
    let url = home.appending(path: "fuzz.tgz"), plain = home.appending(path: "fuzz.tar")
    for _ in 0..<400 {
      var broken = packed, tar = whole.prefix(1_024)
      for _ in 0..<3 {
        broken[Int.random(in: 0..<broken.count)] = .random(in: 0...255)
        tar[Int.random(in: 0..<1_024)] = .random(in: 0...255)
      }
      try broken.write(to: url)
      try tar.write(to: plain)
      _ = try? read(url)
      _ = try? read(plain)
    }
  }

  func testTarNumbers() {
    XCTAssertEqual(TarReader.number(Array("00000001750\0".utf8)[...]), 1_000)
    XCTAssertEqual(TarReader.number([0x80, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0]), 8_589_934_592)
    XCTAssertNil(TarReader.number([0xFF, 0xFF, 0xFF, 0xFF]))
    XCTAssertNil(TarReader.number([0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
    XCTAssertEqual(TarReader.records(Array("13 path=abcd\n99 bad".utf8)), ["path": "abcd"])
  }

  func testOneCompressedFileAndOtherFiles() throws {
    let notes = try file("notes.txt", 2_000)
    XCTAssertEqual(run("/usr/bin/gzip", ["-k", notes.path]), 0)
    XCTAssertEqual(names(try read(home.appending(path: "notes.txt.gz")).0), ["notes.txt"])
    XCTAssertEqual(problem(notes), .notSupported)
    let pipe = home.appending(path: "pipe.zip")
    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
    XCTAssertEqual(problem(pipe), .notSupported)
  }

  // MARK: Folders

  func testTotalsDontFollowLinks() throws {
    try file("root/a.bin", 1_000)
    try file("root/in/b.bin", 500)
    try file("root/in/.hidden", 50)
    try file("root/Thing.app/Contents/x", 7)
    let root = home.appending(path: "root")
    try FileManager.default.createSymbolicLink(at: root.appending(path: "in/loop"), withDestinationURL: root)
    try FileManager.default.linkItem(at: root.appending(path: "a.bin"), to: root.appending(path: "same.bin"))
    let link = Int64(root.path.utf8.count)
    var places: [String: PeekTotal] = [:]
    let total = FolderReader.total(root, hidden: false, stop: PeekStop()) { fresh, _ in places.merge(fresh) { $1 } }
    // a, same, in, b, loop and the app as one item.
    XCTAssertEqual(total, PeekTotal(bytes: 1_557 + link, items: 6))
    XCTAssertEqual(places["in"], PeekTotal(bytes: 550 + link, items: 2))
    XCTAssertEqual(places["Thing.app"]?.bytes, 7)
    let left = FolderReader.total(root, hidden: false, stop: PeekStop(), skip: ["in"]) { _, _ in }
    XCTAssertTrue(left.isPartial)
    XCTAssertEqual(left.bytes, 1_007)
  }

  func testProtectedFoldersAreLeftAlone() {
    let above = FolderReader.guarded(below: URL(fileURLWithPath: "/Users/someone"), home: "/Users/someone")
    XCTAssertTrue(above.isSuperset(of: ["Desktop", "Documents", "Library"]))
    XCTAssertTrue(FolderReader.guarded(below: URL(fileURLWithPath: "/"), home: "/Users/someone").contains("Users/someone/Documents"))
    XCTAssertEqual(FolderReader.guarded(below: URL(fileURLWithPath: "/Users/someone/Documents"), home: "/Users/someone"), [])
    XCTAssertTrue(FolderReader.isGuardedLibrary("Photos Library.photoslibrary"))
  }

  @MainActor func testBrowsingAFolder() throws {
    try file("root/b10.txt", 30)
    try file("root/b2.txt", 20)
    try file("root/sub/inner.txt", 5)
    try file("root/.secret")
    let root = home.appending(path: "root")
    try FileManager.default.createSymbolicLink(at: root.appending(path: "loop"), withDestinationURL: root)
    let options = try options()
    let model = try open(root, options)
    XCTAssertEqual(model.folder.shown.map(\.name), ["sub", "b2.txt", "b10.txt", "loop"])
    XCTAssertFalse(try XCTUnwrap(model.folder.shown.last).opens)
    XCTAssertTrue(model.status.hasSuffix("5 items"), model.status)
    options.order(by: .size)
    RunLoop.current.run(until: Date() + 0.1)
    XCTAssertEqual(model.folder.shown.map(\.name), ["sub", "loop", "b10.txt", "b2.txt"].sorted {
      let sizes = Dictionary(uniqueKeysWithValues: model.folder.shown.map { ($0.name, $0.bytes ?? 0) })
      return $0 == "sub" ? true : $1 == "sub" ? false : sizes[$0]! > sizes[$1]!
    })
    options.showsHidden = true
    settle(model) { $0.folder.shown.contains { $0.name == ".secret" } }
    XCTAssertTrue(model.folder.shown.contains { $0.name == ".secret" })
    let sub = try XCTUnwrap(model.folder.shown.first { $0.name == "sub" })
    model.open(sub)
    settle(model)
    XCTAssertEqual(model.folder.shown.map(\.name), ["inner.txt"])
    XCTAssertEqual(model.status, "5 bytes, 1 item")
    XCTAssertEqual(model.path(of: model.folder.shown[0]), root.path + "/sub/inner.txt")
    model.goUp()
    XCTAssertTrue(model.folder === model.root)
    model.stop()
  }

  @MainActor func testProblems() throws {
    let locked = try folder("locked")
    chmod(locked.path, 0)
    XCTAssertEqual(try open(locked).problem, .denied)
    XCTAssertEqual(try open(home.appending(path: "nothing")).problem, .gone)
    let outer = try folder("outer")
    let inner = try folder("outer/inner")
    chmod(inner.path, 0)
    let model = try open(outer)
    XCTAssertTrue(model.status.contains("or more"), model.status)
    model.load(model.folder.shown[0])
    settle(model) { !$0.folder.shown[0].shown.isEmpty }
    XCTAssertEqual(model.folder.shown[0].shown.first?.isNotice, true)
    XCTAssertEqual(try open(try folder("empty")).folder.shown, [])
  }

  @MainActor func testBrowsingAnArchive() throws {
    let url = home.appending(path: "a.zip")
    try zip([text("docs/a.txt"), text("docs/b.txt"), text("top.txt"), text("__MACOSX/._top.txt"), text("top.txt"), text("top.txt/under")]).write(to: url)
    let model = try open(url)
    XCTAssertEqual(model.folder.shown.map(\.name), ["docs", "top.txt"])
    let docs = model.folder.shown[0]
    XCTAssertEqual(docs.total?.items, 2)
    model.open(docs)
    XCTAssertEqual(model.folder.shown.map(\.name), ["a.txt", "b.txt"])
    let board = NSPasteboard(name: .init("FolderPeekTests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let actions = PeekActions(model)
    actions.copyPath([model.folder.shown[0]], to: board)
    XCTAssertEqual(board.string(forType: .string), url.path + "/docs/a.txt")
    actions.copy(model.folder.shown, to: board)
    XCTAssertEqual(board.string(forType: .string), "a.txt\nb.txt")
    XCTAssertEqual(actions.menu(for: [model.folder.shown[0]])?.items.map(\.title), ["Copy Name", "Copy Path"])
  }

  @MainActor func testCopyingFiles() throws {
    let url = try file("root/a file.txt")
    let model = try open(home.appending(path: "root"))
    let board = NSPasteboard(name: .init("FolderPeekTests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let actions = PeekActions(model)
    actions.copy(model.folder.shown, to: board)
    let copied = board.readObjects(forClasses: [NSURL.self]) as? [URL]
    XCTAssertEqual(copied?.map(\.standardizedFileURL.path), [url.path])
    model.reveal = { _ in }
    XCTAssertEqual(actions.menu(for: model.folder.shown)?.items.map(\.title), ["Copy", "Copy Path", "", "Show in Finder"])
  }

  @MainActor func testAHugeFolderIsCutShortAndStops() throws {
    let root = try folder("huge")
    for index in 0..<(FolderReader.itemLimit + 50) { close(Darwin.open(root.path + "/\(index)", O_CREAT | O_WRONLY, 0o600)) }
    let start = Date()
    let model = PeekModel(root, options: try options())
    model.start()
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
    settle(model) { !$0.folder.shown.isEmpty }
    let first = Date().timeIntervalSince(start)
    settle(model, 30) { $0.folder.shown.count == FolderReader.itemLimit }
    print("First items after \(first) s, all after \(Date().timeIntervalSince(start)) s")
    XCTAssertEqual(model.folder.shown.count, FolderReader.itemLimit)
    XCTAssertEqual(model.folder.shown[2].name, "2")
    XCTAssertNotNil(model.warning)

    let closed = PeekModel(root, options: try options())
    closed.start()
    closed.stop()
    RunLoop.current.run(until: Date() + 0.5)
    XCTAssertEqual(closed.folder.children.count, 0)
  }

  @MainActor func testDetails() throws {
    try picture("root/wide.png", 640, 360, [.blue, .purple], symbol: "star")
    let path = home.appending(path: "root/wide.png").path
    let note = try PropertyListSerialization.data(fromPropertyList: "A note", format: .binary, options: 0)
    _ = note.withUnsafeBytes { setxattr(path, "com.apple.metadata:kMDItemFinderComment", $0.baseAddress, note.count, 0, 0) }
    var day: [Int64] = [1_700_000_000, 0]
    setxattr(path, "com.apple.lastuseddate#PS", &day, 16, 0, 0)
    let model = try open(home.appending(path: "root"))
    let item = model.folder.shown[0]
    XCTAssertEqual(item.info.comment, "A note")
    XCTAssertEqual(item.info.opened, Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertEqual(item.info.kind, "PNG image")
    model.askDetails(item)
    settle(model) { _ in item.dimensions != nil }
    XCTAssertEqual(PeekText.value(item, .dimensions), "640 × 360")
  }

  @MainActor func testOptionsAreRemembered() throws {
    let name = "FolderPeekTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let options = PeekOptions(defaults: defaults)
    XCTAssertEqual(options.columns, [.modified, .size, .kind])
    options.mode = .list
    options.toggle(.dimensions)
    options.toggle(.name)
    options.order(by: .size)
    options.iconSize = 120
    let again = PeekOptions(defaults: defaults)
    XCTAssertEqual(again.columns, [.modified, .size, .kind, .dimensions])
    XCTAssertEqual([again.mode == .list, again.sort == .size, again.ascending == false, again.iconSize == 120], [true, true, true, true])
  }

  @MainActor func testQuickLookControllerAnswers() throws {
    try file("root/a.txt")
    let controller = PeekPreviewController()
    _ = controller.view
    let answered = expectation(description: "Quick Look is told it can show the preview")
    controller.preparePreviewOfFile(at: home.appending(path: "root")) { error in
      XCTAssertNil(error)
      answered.fulfill()
    }
    wait(for: [answered], timeout: 5)
    XCTAssertEqual(controller.model?.folder.shown.map(\.name), ["a.txt"])
    controller.viewDidDisappear()
  }

  // MARK: Drawing

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawFolderPeek`
  @MainActor func testDrawFolderPeek() throws {
    guard let shots = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    let root = "Sample/Trip to the coast"
    for (index, look) in [("sun.max.fill", NSColor.systemOrange, NSColor.systemPink), ("moon.stars.fill", .systemIndigo, .black), ("leaf.fill", .systemGreen, .systemTeal), ("drop.fill", .systemBlue, .systemCyan)].enumerated() {
      try picture("\(root)/Icons/Badge \(index + 1).png", 1_024, 1_024, [look.1, look.2], symbol: look.0)
    }
    try picture("\(root)/Bay in the morning.png", 1_600, 900, [.systemYellow, .systemOrange, .systemBlue], symbol: "sailboat.fill")
    try picture("\(root)/Bay at night.png", 1_600, 900, [.black, .systemIndigo], symbol: "moon.fill")
    try picture("\(root)/A very long picture name that goes on for a while (final) copy.png", 600, 900, [.systemMint, .systemTeal], symbol: "tree.fill")
    try file("\(root)/Budget.csv", 4_200)
    try file("\(root)/Read me first.md", 5_100)
    try file("\(root)/Route.gpx", 145_000)
    try file("\(root)/Recordings/Waves.m4a", 700_000)
    try file("\(root)/Recordings/Wind.m4a", 420_000)
    try "The plan\n\nDay one: walk along the bay.\nDay two: the lighthouse.\n".write(to: home.appending(path: "\(root)/Plan.txt"), atomically: true, encoding: .utf8)
    XCTAssertEqual(run("/usr/bin/zip", ["-r", "-q", "Tickets.zip", "Icons", "Plan.txt", "Recordings"], in: home.appending(path: root)), 0)
    try FileManager.default.createSymbolicLink(at: home.appending(path: "\(root)/Home alias"), withDestinationURL: home)
    let trip = home.appending(path: root)
    let locked = try folder("Sample/Private")
    chmod(locked.path, 0)
    let odd = home.appending(path: "Sample/From a stranger.zip")
    try zip([text("../../outside.txt"), text("photo\u{202E}gnp.exe"), (Array("pass.txt".utf8), 0x0801, 0x8000), text("docs/readme.txt")]).write(to: odd)
    let bad = home.appending(path: "Sample/Broken.zip")
    try Data("PK nothing".utf8).write(to: bad)

    func draw(_ name: String, _ url: URL, size: CGSize = CGSize(width: 860, height: 560), expand: Bool = false, enter: String? = nil,
      select: Bool = false, _ change: (PeekOptions) -> Void) throws {
      for dark in [false, true] {
        let model = try open(url, try options(change))
        if let enter, let item = model.folder.shown.first(where: { $0.name == enter }) {
          model.open(item)
          settle(model)
        }
        let host = NSHostingView(rootView: PeekView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(origin: .zero, size: size)
        // Never put on screen: the user is working there.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date() + 0.3)
        func find<T: NSView>(_ kind: T.Type, in view: NSView) -> T? {
          view as? T ?? view.subviews.lazy.compactMap { find(kind, in: $0) }.first
        }
        if let list = find(NSOutlineView.self, in: host) {
          if expand { list.expandItem(list.item(atRow: 0)) }
          if select { list.selectRowIndexes([2], byExtendingSelection: false) }
        } else if select, let grid = find(NSCollectionView.self, in: host) { grid.selectionIndexPaths = [IndexPath(item: 3, section: 0)] }
        RunLoop.current.run(until: Date() + 2)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: shots).appending(path: "folderpeek-\(name)-\(dark ? "dark" : "light").png"))
        model.stop()
      }
    }
    try draw("grid", trip, select: true) { _ in }
    try draw("grid-large", trip) { $0.iconSize = 140 }
    try draw("list", trip, expand: true, select: true) { $0.mode = .list }
    try draw("list-columns", trip, size: CGSize(width: 1_180, height: 460), expand: true) {
      $0.mode = .list
      $0.columns = [.modified, .added, .size, .kind, .tags, .dimensions]
    }
    try draw("inside", trip, enter: "Icons") { _ in }
    try draw("archive", trip.appending(path: "Tickets.zip"), expand: true) { $0.mode = .list }
    try draw("archive-grid", trip.appending(path: "Tickets.zip")) { _ in }
    try draw("archive-odd", odd) { $0.mode = .list }
    try draw("archive-damaged", bad, size: CGSize(width: 620, height: 400)) { _ in }
    try draw("empty", try folder("Sample/Nothing yet"), size: CGSize(width: 620, height: 400)) { _ in }
    try draw("no-access", locked, size: CGSize(width: 620, height: 400)) { _ in }
    try draw("small", trip, size: CGSize(width: 340, height: 260)) { _ in }
  }
}
