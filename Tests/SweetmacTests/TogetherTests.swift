import SwiftUI
import XCTest

@testable import Sweetmac

/// What the utilities do for one another: Send To, Quick Find and quiet time.
final class TogetherTests: XCTestCase {
  func testEachKindIsOfferedOnlyWhereItFits() {
    func targets(_ kind: SendKind) -> Set<SendTarget> { Set(SendTarget.offered(for: kind) { _ in true }) }
    XCTAssertEqual(targets(.text), [.note, .currentNote, .timer, .todo, .prompter])
    XCTAssertEqual(targets(.link), targets(.text).union([.video]))
    XCTAssertEqual(targets(.picture), [.edit, .pin, .textNote, .dockShelf, .tray, .orbit])
    XCTAssertEqual(targets(.pictureFile), targets(.picture).union([.optimize, .convert]))
    XCTAssertEqual(targets(.movie), [.dockShelf, .tray, .orbit, .optimize, .convert])
    XCTAssertEqual(targets(.files), [.dockShelf, .tray, .orbit])
    XCTAssertEqual(targets(.audio), targets(.files).union([.convert]))
    XCTAssertEqual(SendTarget.offered(for: .text) { $0 == .notes }, [.note, .currentNote])
  }

  func testKindsAreToldApartByWhatTheyAre() {
    XCTAssertEqual(SendKind(.text("https://example.org/a")), .link)
    XCTAssertEqual(SendKind(.text("see https://example.org")), .text)
    XCTAssertEqual(SendKind(.image(Data())), .picture)
    XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/b.HEIC")])), .pictureFile)
    XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/b.mov")])), .movie)
    XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/b.png"), URL(fileURLWithPath: "/a/c.png")])), .files)
    XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/folder")])), .files)
    XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/notes.pdf")])), .files)
    for name in ["a.mp3", "a.M4A", "a.wav", "a.aiff", "a.flac", "a.caf"] {
      XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/" + name)])), .audio, name)
    }
    XCTAssertEqual(SendKind(.files([URL(fileURLWithPath: "/a/b.mp3"), URL(fileURLWithPath: "/a/c.mp3")])), .files)
    // A clip is judged without reading it back from disk, and must agree.
    for payload in [Payload.text("hi"), .text("https://a.co"), .image(Data([1])), .files([URL(fileURLWithPath: "/a/b.mp4")]),
      .files([URL(fileURLWithPath: "/a/b.mp3")])] {
      XCTAssertEqual(SendKind(Clip(payload: payload, source: "Test", icon: nil)), SendKind(payload))
    }
  }

  func testTextBecomesTodosAndTitles() {
    XCTAssertEqual(SendTo.todos(in: "# Plan\n- [ ] Ship it\n- [x] Done\n  * [ ] Rest"), ["Ship it", "Rest"])
    XCTAssertEqual(SendTo.todos(in: "\n  Call Sam \nabout the lease"), ["Call Sam"])
    XCTAssertEqual(SendTo.todos(in: " \n"), [])
    XCTAssertEqual(SendTo.joined("", "new"), "new")
    XCTAssertEqual(SendTo.joined("old\n", "new"), "old\n\nnew")
  }

  func testTimersAreReadFromPlainWords() {
    func check(_ text: String, _ minutes: Int, _ title: String, line: UInt = #line) {
      let timer = FindQuery.timer(in: text)
      XCTAssertEqual(timer?.minutes, minutes, text, line: line)
      XCTAssertEqual(timer?.title, title, text, line: line)
    }
    check("tea 5 min", 5, "tea")
    check("5m tea", 5, "tea")
    check("timer 1h", 60, "")
    check("remind call Sam in 20 minutes", 20, "call Sam")
    for text in ["tea", "5", "mp4 5mb", "0 min", "20 miles", "1.5 h", "999h", "v5m"] {
      XCTAssertNil(FindQuery.timer(in: text), text)
    }
  }

  func testSearchNeedsEveryWordAndShowsWhereItWas() {
    XCTAssertTrue(FindQuery.matches("rent may", "May", "the RENT is due"))
    XCTAssertFalse(FindQuery.matches("rent june", "May", "the rent is due"))
    XCTAssertFalse(FindQuery.matches(" ", "May"))
    let long = String(repeating: "filler ", count: 30) + "the needle is here"
    XCTAssertTrue(FindQuery.excerpt(long, around: "needle").contains("needle"))
    XCTAssertEqual(FindQuery.excerpt("a\n b", around: "b"), "a b")
  }

  func testFocusAndRecordingKeepTheMacAwake() {
    let rules = AwakeRules()
    let now = Date()
    XCTAssertEqual(rules.reason(until: nil, holds: [.focus], in: .init(), now: now), .focus)
    XCTAssertEqual(rules.reason(until: nil, holds: [.focus, .recording], in: .init(), now: now), .recording)
    XCTAssertEqual(rules.reason(until: .distantFuture, holds: [.focus], in: .init(), now: now), .session)
    XCTAssertNil(rules.reason(until: nil, holds: [.focus], in: .init(pluggedIn: false, battery: 10), now: now))
  }

  @MainActor func testAHoldWorksWithSwitchesOffAndLetsGo() {
    let awake = KeepAwake.shared
    let was = awake.rules
    defer { awake.rules = was }
    awake.setEnabled(false)
    awake.rules.stopOnLowBattery = false
    // Its own triggers stay off with it.
    awake.rules.whilePluggedIn = true
    XCTAssertFalse(awake.on)
    awake.hold(.recording, true)
    XCTAssertEqual(awake.reason, .recording)
    awake.hold(.recording, false)
    XCTAssertFalse(awake.on)
  }

  @MainActor func testConversionsAreNotLeftInTheHiddenFolder() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    XCTAssertEqual(ConverterModel.home(for: home.appending(path: ".sweet/screenshots/a.png")).lastPathComponent, "Downloads")
    XCTAssertEqual(ConverterModel.home(for: home.appending(path: "Desktop/a.png")).lastPathComponent, "Desktop")
  }

  func testCombinedUtilitiesHaveOneSettingsEntryEach() {
    XCTAssertEqual(SuitePage.reminders.settingsPage, .focus)
    XCTAssertEqual(SuitePage.appring.settingsPage, .appkeys)
    XCTAssertEqual(SuitePage.focus.settingsMembers, [.focus, .reminders])
    XCTAssertEqual(SuitePage.appkeys.settingsMembers, [.appkeys, .appring])
    XCTAssertFalse(SuitePage.settingsTools.contains(.reminders))
    XCTAssertFalse(SuitePage.settingsTools.contains(.appring))
  }

  func testRaycastLinksRequireAnExtensionCommand() {
    XCTAssertNotNil(HighlightRaycastCommand.url("raycast://extensions/raycast/calendar/my-schedule"))
    XCTAssertNil(HighlightRaycastCommand.url("raycast://extensions/raycast/calendar"))
    XCTAssertNil(HighlightRaycastCommand.url("https://extensions/raycast/calendar/my-schedule"))
    XCTAssertNil(HighlightRaycastCommand.url("raycast://script-commands/calendar/my-schedule"))
  }

  @MainActor func testHighlightStaysCompactWhileTyping() {
    let model = FindModel(app: nil)
    XCTAssertFalse(model.expanded)
    model.query = "Finder"
    XCTAssertFalse(model.expanded)
    model.close()
  }

  func testWidgetOrderRestoresMissingWidgetsAndIgnoresDuplicates() {
    XCTAssertEqual(HighlightWidget.ordered("focus,unknown,focus,media"), [.focus, .media, .calendar])
  }

  @MainActor func testHighlightKeepsTheSearchAtTheSameTopEdgeWhenItExpands() {
    let screen = CGRect(x: 1500, y: 240, width: 1440, height: 900)
    let visible = screen.insetBy(dx: 0, dy: 30)
    let attached = HighlightPlacement(frame: screen, visible: visible, metrics: NotchMetrics())
    let compact = attached.frame(expanded: false)
    XCTAssertEqual(compact.maxY, screen.maxY)
    XCTAssertEqual(compact.midX, screen.midX)
    XCTAssertEqual(attached.frame(expanded: true).maxY, compact.maxY)
    XCTAssertEqual(compact.height, 32 + 10 + QuickFind.compactHeight)

    let floating = HighlightPlacement(frame: screen, visible: visible, metrics: NotchMetrics(physical: false))
    XCTAssertNil(floating.camera)
    XCTAssertLessThan(floating.frame(expanded: false).maxY, visible.maxY)
    XCTAssertEqual(floating.frame(expanded: false).height, QuickFind.compactHeight)
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawQuickFind`
  @MainActor func testDrawQuickFind() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw Quick Find.")
    }
    _ = NSApplication.shared
    let results: [FindResult] = [
      .init(id: "0", section: .answer, title: "42 min", detail: "tea", symbol: "equal", tool: .notes, kind: .text) {},
      .init(id: "app", section: .apps, title: "Finder", symbol: "app", tool: .general,
        icon: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")) {},
      .init(id: "1", section: .clipboard, title: "Green tea, oolong and a very long list of other leaves to buy at the shop on the corner", detail: "Safari", symbol: "text.alignleft", tool: .clipboard, kind: .text) {},
      .init(id: "2", section: .notes, title: "Tea shop", detail: "…ask about the tea order before Friday and pay", symbol: "note.text", tool: .notes) {},
      .init(id: "3", section: .captures, title: "Screenshot, 24 Dec 2026 at 10:00", detail: "Tea menu", symbol: "photo", tool: .screenshot) {},
      .init(id: "file", section: .files, title: "Tea prices.numbers", detail: "~/Documents/Shop", symbol: "doc", tool: .general,
        file: URL(fileURLWithPath: "/tmp/Tea prices.numbers"), kind: .files) {},
      .init(id: "4", section: .create, title: "Start a timer for 5 minutes", detail: "tea", symbol: "timer", tool: .reminders) {},
    ]
    func draw(_ view: some View, _ size: CGSize, _ name: String, _ look: NSAppearance.Name) throws {
      let host = NSHostingView(rootView: view)
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: look)
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(0.6))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
      window.orderOut(nil)
    }
    let model = FindModel(app: nil, results: results)
    for look in [NSAppearance.Name.aqua, .darkAqua] {
      try draw(
        FindView(model: model, choose: { _ in }, close: {}).background(Color(nsColor: .windowBackgroundColor)),
        QuickFind.size, "find-\(look == .aqua ? "light" : "dark")", look)
    }
    try draw(
      FindView(model: FindModel(app: nil), choose: { _ in }, close: {}),
      CGSize(width: QuickFind.size.width, height: QuickFind.compactHeight), "find-compact", .darkAqua)
    try draw(FindView(model: model, choose: { _ in }, close: {}, camera: CGSize(width: 185, height: 32))
      .background(Color(nsColor: .windowBackgroundColor)),
      CGSize(width: QuickFind.size.width, height: QuickFind.size.height + 42), "find-attached", .darkAqua)
    try draw(Form { FindSettings() }.formStyle(.grouped), CGSize(width: 640, height: 190), "find-settings", .aqua)
  }
}
