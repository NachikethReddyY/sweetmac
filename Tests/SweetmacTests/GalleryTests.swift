import AVFoundation
import SwiftUI
import XCTest

@testable import Dictation
@testable import Sweetmac

/// Draws the surfaces no other render test draws, with made-up data only, for design review.
/// The full-screen reminder and Focus covers are left out: they can't be drawn off screen.
/// Draw the main window's test in a run of its own; after the others it may not return.
/// It installs utilities and writes sample files into the home folder, so run it only with a
/// throwaway one: `GALLERY=folder CFFIXED_USER_HOME=folder swift test --filter GalleryTests`
final class GalleryTests: XCTestCase {
  private var folder = ""

  override func setUpWithError() throws {
    let environment = ProcessInfo.processInfo.environment
    guard let path = environment["GALLERY"], environment["CFFIXED_USER_HOME"] != nil else {
      throw XCTSkip("Set GALLERY and a throwaway CFFIXED_USER_HOME to draw the gallery.")
    }
    folder = path
  }

  @MainActor private func draw(
    _ view: some View, _ size: CGSize?, _ name: String, dark: Bool = false, wait: Double = 0.8,
    backdrop: Color = Color(nsColor: .windowBackgroundColor), front: Bool = true, solid: Bool = false
  ) throws {
    // Glass has nothing to sample off screen, so ask for its solid version where that is all there is.
    // The main window is left alone: its split view does not settle in a window that looks key.
    let content = view.background(backdrop).environment(\.colorScheme, dark ? .dark : .light)
    let host = NSHostingView(
      rootView: solid ? AnyView(content.environment(\._accessibilityReduceTransparency, true)) : AnyView(content))
    host.safeAreaRegions = []
    let size = size ?? host.fittingSize
    host.sizingOptions = []
    host.frame = CGRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: size), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    // A split view in a window on screen can loop while building its key view order.
    if front { window.orderFrontRegardless() } else { window.displayIfNeeded() }
    RunLoop.current.run(until: Date().addingTimeInterval(wait))
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    window.orderOut(nil)
  }

  private var scenery: LinearGradient {
    LinearGradient(
      colors: [Color(red: 0.3, green: 0.45, blue: 0.62), Color(red: 0.72, green: 0.6, blue: 0.68)],
      startPoint: .topLeading, endPoint: .bottomTrailing)
  }

  private static func picture(_ title: String, _ hue: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: 640, height: 400), flipped: true) { rect in
      NSColor(hue: hue, saturation: 0.25, brightness: 0.97, alpha: 1).setFill()
      rect.fill()
      NSColor.white.setFill()
      NSBezierPath(roundedRect: rect.insetBy(dx: 40, dy: 40), xRadius: 14, yRadius: 14).fill()
      (title as NSString).draw(
        at: NSPoint(x: 70, y: 70),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 36), .foregroundColor: NSColor.black])
      for row in 0..<5 {
        NSColor(hue: hue, saturation: 0.3, brightness: 0.85, alpha: 1).setFill()
        NSRect(x: 70, y: 150 + row * 38, width: 420 - row * 40, height: 16).fill()
      }
      return true
    }
  }

  private static func png(_ image: NSImage) throws -> Data {
    let source = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    return try XCTUnwrap(NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]))
  }

  @MainActor private func installEverything() {
    for page in SuitePage.tools {
      UtilityStore.shared.install(page)
      UtilityStore.shared.setEnabled(true, for: page)
    }
  }

  @MainActor private func history() -> History {
    let history = History()
    let texts = [
      ("Weekend plans\nMeet at the ferry terminal at 9:30. Bring a warm jacket.", "Notes"),
      ("https://example.com/recipes/green-tea", "Safari"),
      ("func total(_ items: [Item]) -> Int {\n  items.reduce(0) { $0 + $1.price }\n}", "Xcode"),
      ("The ferry leaves from Gate B at 10:15.", "Messages"),
    ]
    for (text, app) in texts { history.clips.append(Clip(payload: .text(text), source: app, icon: nil)) }
    if let data = try? Self.png(Self.picture("Lake", 0.58)) {
      history.clips.insert(Clip(payload: .image(data), source: "Preview", icon: nil), at: 1)
    }
    history.selected = history.clips.first?.id
    return history
  }

  @MainActor func testMenuPanelAndSwitches() throws {
    _ = NSApplication.shared
    installEverything()
    RemindersController.shared.store.add("Tea", minutes: 5)
    RemindersController.shared.store.add("Call Alex", minutes: 54)
    let app = AppDelegate()
    // Made-up readings: nothing asks the players or changes this Mac's sound.
    let live = MenuLive(
      sample: Track(player: .music, title: "Slow Tide", artist: "The Made-Up Band", playing: true), volume: 0.62,
      brightness: 0.8)
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "gallery-menu"))
    defer { defaults.removePersistentDomain(forName: "gallery-menu") }
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      for (name, timers, editing, height) in [
        ("menupanel", false, false, 720), ("menupanel-timers", true, false, 940), ("menupanel-edit", false, true, 1180), ("menupanel-edit-short", false, true, 700),
      ] {
        try draw(
          MenuTools(
            app: app, close: {}, live: live, maxHeight: name.hasSuffix("short") ? 600 : 2000, timers: timers,
            editing: editing, defaults: defaults
          ).padding(20),
          CGSize(width: 360, height: height), "\(name)-\(suffix)", dark: dark, wait: 1.5, backdrop: scenery(dark))
      }
      try draw(SwitchesView().frame(width: 760, height: 800), CGSize(width: 760, height: 800), "switches-page-\(suffix)", dark: dark)
      try draw(ReminderMenu(controller: .shared).padding(12).frame(width: 300), nil, "reminder-menu-\(suffix)", dark: dark)
    }
    // Every size a tile can take, on one panel.
    let sizes = MenuLayout(items: [
      .init(id: "focus", size: .wide), .init(id: "playing", size: .full), .init(id: "timers", size: .small),
      .init(id: "battery", size: .small), .init(id: "capture", size: .wide), .init(id: "float", size: .wide),
      .init(id: "volume", size: .wide), .init(id: "calendar", size: .wide), .init(id: "focus2", size: .small),
      .init(id: "switch.awake", size: .wide), .init(id: "action.clipboard", size: .small),
    ])
    sizes.save(defaults)
    try draw(
      MenuTools(app: app, close: {}, live: live, defaults: defaults).padding(20), CGSize(width: 360, height: 520),
      "menupanel-sizes-light", wait: 1.5, backdrop: scenery(false))
  }

  /// Drags and clicks in edit mode with real mouse events, in a window off the screen.
  @MainActor func testMenuEditing() throws {
    _ = NSApplication.shared
    installEverything()
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "gallery-menu-edit"))
    defer { defaults.removePersistentDomain(forName: "gallery-menu-edit") }
    let start = ["action.clipboard", "action.quick note", "action.ask"]
    MenuLayout(items: start.map { .init(id: $0, size: .small) }).save(defaults)
    let size = CGSize(width: 320, height: 900)
    let host = FirstClickHostingView(
      rootView: MenuTools(
        app: AppDelegate(), close: {}, live: MenuLive(sample: nil, volume: 0.5, brightness: nil), maxHeight: 700,
        editing: true,
        defaults: defaults))
    // Looks key without the app being activated, which would take the keyboard from whoever is at the Mac.
    let window = KeyPanel(
      contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: size), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    host.sizingOptions = []
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    func wait() { RunLoop.current.run(until: Date().addingTimeInterval(0.6)) }
    // Points are from the top left, as the panel is laid out. The grid starts 12 in and 48 down.
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
      // Through the app's queue, which SwiftUI's gestures listen to.
      NSApp.postEvent(
        try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: CGPoint(x: x, y: size.height - y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)), atStart: false)
      while let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
      }
    }
    func order() -> [String]? { MenuLayout.load(defaults)?.items.map(\.id) }
    wait()
    func picture(_ name: String) throws {
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }
    // The first tile onto the third.
    try mouse(.leftMouseDown, 46, 78)
    for x in stride(from: 56 as CGFloat, through: 198, by: 14) { try mouse(.leftMouseDragged, x, 78) }
    try mouse(.leftMouseUp, 198, 78)
    wait()
    XCTAssertEqual(order(), [start[1], start[2], start[0]])
    // The minus badge on what is now first.
    try mouse(.leftMouseDown, 15, 51)
    try mouse(.leftMouseUp, 15, 51)
    wait()
    XCTAssertEqual(order(), [start[2], start[0]])
    // The corner arc of what is now first makes it wide.
    try mouse(.leftMouseDown, 75, 103)
    try mouse(.leftMouseUp, 75, 103)
    wait()
    XCTAssertEqual(MenuLayout.load(defaults)?.items.first?.size, .wide)
    try picture("menuedit-after")
  }

  private func scenery(_ dark: Bool) -> Color { Color(white: dark ? 0.2 : 0.7) }

  @MainActor func testSuitePagesWithData() throws {
    _ = NSApplication.shared
    installEverything()
    RemindersController.shared.store.add("Stretch", minutes: 20)
    let history = history()
    // Calendar asks EventKit on appearing; CalendarTests draws it with made-up events instead.
    for page in SuitePage.allCases where page != .calendar {
      for dark in [false, true] {
        let navigation = SuiteNavigation()
        navigation.page = page
        try draw(
          SuiteView(navigation: navigation, history: history, care: CareModel(), converter: ConverterModel()),
          CGSize(width: 1000, height: 720), "main-\(page)-\(dark ? "dark" : "light")", dark: dark, wait: 1, front: false)
      }
    }
  }

  @MainActor func testCaptureSurfaces() throws {
    _ = NSApplication.shared
    let shots = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".sweet/screenshots")
    try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
    for (index, title) in ["Tea menu", "Ferry times", "Checkout page", "Trail map"].enumerated() {
      try Self.png(Self.picture(title, CGFloat(index) * 0.23 + 0.08))
        .write(to: shots.appending(path: "Screenshot 2026-12-2\(index + 1)T10-00-00.png"))
    }
    let image = Self.picture("Ferry times", 0.58)
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      for hover in [false, true] {
        try draw(
          ShotPreview(image: image, controller: .shared, hover: hover).padding(24), nil,
          "card\(hover ? "-hover" : "")-\(suffix)", dark: dark, backdrop: Color(white: dark ? 0.15 : 0.75))
      }
      try draw(ShotCardEditor().frame(width: 420).padding(12), nil, "card-editor-\(suffix)", dark: dark)
      try draw(ShotOptimizeView().padding(16).frame(width: 420), nil, "optimizer-\(suffix)", dark: dark)
      let shelf = CaptureShelf(archive: .shared)
      try draw(
        CaptureShelfView(shelf: shelf, archive: .shared).frame(width: 1100, height: 280), CGSize(width: 1100, height: 280),
        "capture-shelf-\(suffix)", dark: dark, wait: 2)
      try draw(
        CaptureHistoryView().frame(width: 760, height: 560), CGSize(width: 760, height: 560), "capture-history-\(suffix)",
        dark: dark, wait: 2)
      try draw(PinnedShot(image: image).frame(width: 320, height: 200), CGSize(width: 320, height: 200), "pinned-\(suffix)", dark: dark)
      try draw(
        FloatSelection(cancel: {}, done: { _ in }).frame(width: 700, height: 420), CGSize(width: 700, height: 420),
        "float-selection-\(suffix)", dark: dark, backdrop: Color(white: 0.55))
    }
  }

  @MainActor func testAlertsAndOverlays() throws {
    _ = NSApplication.shared
    installEverything()
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "gallery-overlays"))
    defer { defaults.removePersistentDomain(forName: "gallery-overlays") }
    let file = FileManager.default.temporaryDirectory.appending(path: "gallery-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = ReminderStore(file: file)
    let tea = [store.add("Tea", minutes: 5)]
    let three = [store.add("Call Alex about the ferry tickets for Saturday", minutes: 54), store.add("Stretch", minutes: 20)] + tea
    let pinned = OrbitStore(folder: FileManager.default.temporaryDirectory.appending(path: "orbit-\(UUID().uuidString)"))
    pinned.add(OrbitItem(kind: .app, path: "/System/Applications/Notes.app", name: "Notes"))
    pinned.add(OrbitItem(kind: .folder, path: "/Users/sam/Downloads", name: "Downloads"))
    pinned.add(.airDrop)
    pinned.add(.trash)
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      try draw(ReminderBanner(reminders: tea, done: {}, snooze: {}).padding(20), nil, "reminder-banner-\(suffix)", dark: dark)
      try draw(ReminderBanner(reminders: three, done: {}, snooze: {}).padding(20), nil, "reminder-banner-three-\(suffix)", dark: dark)
      do {
        try draw(
          FocusAlert(
            title: "Focus finished", detail: "25 minutes on the trail guide. Take 5.", symbol: "checkmark.circle.fill",
            large: false, startTitle: "Start break", start: {}, close: {}
          ).padding(20), nil, "focus-alert-\(suffix)", dark: dark)
      }
      try draw(
        FocusTimerView(controller: .shared, compact: true).padding(14).frame(width: 300), nil, "focus-compact-\(suffix)", dark: dark)
      try draw(
        CleaningCover(controller: CleaningController(defaults: defaults)).frame(width: 1000, height: 640),
        CGSize(width: 1000, height: 640), "cleaning-cover-\(suffix)", dark: dark)
      try draw(WindowPreview().frame(width: 420, height: 300).padding(20), nil, "window-preview-\(suffix)", dark: dark, backdrop: Color(white: 0.5))
      try draw(
        WindowDial(controller: WindowController(defaults: defaults)).padding(40), nil, "window-dial-\(suffix)", dark: dark,
        backdrop: Color(white: 0.5))
      try draw(
        OrbitDial(controller: OrbitController(), store: pinned, scale: 1).padding(30), CGSize(width: 520, height: 520),
        "orbit-dial-\(suffix)", dark: dark, wait: 1.5, backdrop: Color(white: dark ? 0.18 : 0.7))
      try draw(OrbitNotice(text: "Moved to Downloads", undo: {}).padding(20), nil, "orbit-notice-\(suffix)", dark: dark)
      try draw(
        DesktopLabel(name: "Writing", apps: ["com.apple.Notes", "com.apple.Safari"], keys: "⌃2").padding(20), nil,
        "desktop-label-\(suffix)", dark: dark)
    }
  }

  @MainActor func testDockWidgets() throws {
    _ = NSApplication.shared
    installEverything()
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "gallery-dock"))
    defer { defaults.removePersistentDomain(forName: "gallery-dock") }
    let store = DockShelfStore(defaults: defaults)
    store.config.birthday = Date(timeIntervalSinceNow: -30 * 365.25 * 86_400)
    for kind in DockWidgetKind.offered {
      store.config.left = [DockWidget(kind: kind)]
      try draw(
        DockShelfView(side: .left, store: store) {}.frame(width: 360, height: 70), CGSize(width: 360, height: 70),
        "dock-widget-\(kind.rawValue)", dark: true, wait: 1.5, backdrop: Color(red: 0.35, green: 0.45, blue: 0.56))
    }
  }

  @MainActor func testIslandNotices() throws {
    _ = NSApplication.shared
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "gallery-island"))
    defer { defaults.removePersistentDomain(forName: "gallery-island") }
    var session = AgentSession(id: "1", kind: .claude, title: "Add a gift option to checkout", folder: "shop", state: .done)
    session.message = "The gift option is in, with a note field and tests."
    var asking = session
    asking.state = .working
    asking.steps = [.init(id: "", text: "AskUserQuestion", asks: "Should the gift note be printed on the packing slip or only in the order email?")]
    let tea = LiveItem.reminder(LiveTimer(title: "Tea", detail: "5 minute timer", time: "3:07", left: 0.62))
    let song = LiveItem.music(LiveTrack(title: "Slow Tide", artist: "The Made-Up Band", playing: true))
    let cases: [(String, [LiveItem], NotchFlash?)] = [
      ("idle", [], nil), ("music", [song], nil), ("timer", [tea], nil),
      ("volume", [], .level(.volume(0.62, muted: false))), ("muted", [], .level(.volume(0.5, muted: true))),
      ("brightness", [], .level(.brightness(0.44))),
      ("charging", [], .power(.init(percent: 62, pluggedIn: true))), ("low-battery", [], .power(.init(percent: 12, pluggedIn: false))),
      ("agent-done", [], .agent(session)), ("agent-asks", [], .asks(asking)), ("joined-timer", [song, tea], .joined(.reminder)),
    ]
    for (name, items, flash) in cases {
      let controller = NotchController(defaults: defaults)
      controller.sample = { items }
      let size = CGSize(width: 640, height: 130)
      let view = ZStack(alignment: .top) {
        Color.clear
        NotchView(controller: controller, media: controller.media, agents: controller.agents, shelf: controller.shelf)
        UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9).fill(.black).frame(width: 185, height: 32)
      }.frame(width: size.width, height: size.height)
      let host = NSHostingView(rootView: view.background(scenery))
      host.safeAreaRegions = []
      host.frame = CGRect(origin: .zero, size: size)
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      RunLoop.current.run(until: Date().addingTimeInterval(0.6))
      if let flash { controller.present(flash) }
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "notice-\(name).png"))
    }
  }

  @MainActor func testAgentsPage() throws {
    _ = NSApplication.shared
    // The throwaway home, so no real session log is read.
    let home = FileManager.default.homeDirectoryForCurrentUser
    let project = home.appending(path: ".claude/projects/shop")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: project) }
    func line(_ object: [String: Any]) throws -> String {
      String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
    }
    func call(_ id: String, _ description: String, _ command: String) throws -> String {
      try line([
        "type": "assistant", "cwd": "/Users/sam/shop",
        "message": [
          "stop_reason": "tool_use",
          "content": [["type": "tool_use", "id": id, "name": "Bash", "input": ["command": command, "description": description]]],
        ],
      ])
    }
    func result(_ id: String) throws -> String {
      try line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id]]]])
    }
    let text = try line(["type": "last-prompt", "lastPrompt": "Add a gift option to checkout"])
      + call("a", "Read the checkout form", "cat checkout.ts") + result("a")
      + call("b", "Add the note field", "npm run codegen") + result("b")
      + call("c", "Run the checkout tests", "npm test -- checkout")
    try Data(text.utf8).write(to: project.appending(path: "s.jsonl"))
    let monitor = AgentMonitor()
    monitor.start()
    defer { monitor.stop() }
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    try draw(
      AgentsView(monitor: monitor, picked: .constant(nil)).padding(20).frame(width: 600, height: 260).foregroundStyle(.white),
      CGSize(width: 600, height: 260), "agents-page", dark: true, wait: 1.5, backdrop: .black)
  }

  @MainActor func testDictationHUD() async throws {
    _ = NSApplication.shared
    let recorder = SilentRecorder()
    let inserter = NoInserter()
    let directory = FileManager.default.temporaryDirectory.appending(path: "dictation-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "gallery-dictation"))
    defer { defaults.removePersistentDomain(forName: "gallery-dictation") }
    var services = DictationServices(
      recorder: recorder, inserter: inserter, keyTap: NoTap(), makeEngine: { _ in FixedEngine() },
      makeRefiner: { _ in nil }, isDownloaded: { _ in true }, microphoneStatus: { .authorized },
      requestMicrophone: { true }, playSound: { _ in })
    services.failed = FailedRecordings(directory: directory.appending(path: "Failed"))
    let controller = DictationController(
      settings: DictationSettingsStore(defaults: defaults), services: services,
      history: { try DictationHistory(directory: directory) }, showsHUD: false)
    controller.start()
    func shot(_ name: String) throws {
      try draw(
        DictationHUDView(controller: controller).frame(width: 440, height: 130), CGSize(width: 440, height: 130),
        "dictation-\(name)", dark: true, wait: 0.3, backdrop: Color(white: 0.55), solid: true)
    }
    controller.toggle()
    try await Task.sleep(for: .milliseconds(200))
    try shot("recording")
    controller.finish()
    await controller.waitForWork()
    try shot("done")
    inserter.outcome = .refused("No text field is focused.")
    controller.dismiss()
    controller.toggle()
    try await Task.sleep(for: .milliseconds(200))
    controller.finish()
    await controller.waitForWork()
    try shot("not-inserted")
  }
}

private final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var isKeyWindow: Bool { true }
}

private final class SilentRecorder: AudioRecording {
  var isRecording = false
  var level: Float { 0.5 }
  var seconds: Double { 4 }
  func recent(seconds: Double) -> [Float] { [Float](repeating: 0.2, count: Int(seconds * 16_000)) }
  func start(microphoneID: String) throws { isRecording = true }
  func stop() -> [Float] {
    isRecording = false
    return [Float](repeating: 0.2, count: 16_000)
  }
}

@MainActor private final class NoInserter: TextInserting {
  var outcome = InsertionOutcome.inserted
  func focus() -> FocusSnapshot? { FocusSnapshot(pid: 42, bundleID: "com.apple.TextEdit", appName: "TextEdit") }
  func insert(
    _ text: String, expecting target: FocusSnapshot?, replacing: String?, method: InsertionMethod, smartSpacing: Bool,
    restoreClipboard: Bool
  ) async -> InsertionOutcome { outcome }
  func copy(_ text: String) {}
  func selection() async -> String? { nil }
  func text(in field: AXHandle) -> String? { nil }
}

@MainActor private final class NoTap: DictationKeyTapping {
  func start(handler: @escaping @MainActor (DictationKeyEvent, TimeInterval) -> Bool) -> Bool { true }
  func stop() {}
}

private actor FixedEngine: DictationEngine {
  func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
  func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String { "Meet at the ferry terminal at nine." }
  func unload() async {}
}
