import Carbon.HIToolbox
import SwiftUI
import XCTest

@testable import Sweetmac

@MainActor final class SwitcherViewTests: XCTestCase {
  let room = CGSize(width: 1270, height: 640)

  // MARK: Layout

  func testEveryCountFitsWithoutOverlapping() {
    for style in SwitcherStyle.allCases {
      for size in SwitcherSize.allCases {
        for count in [1, 2, 4, 7, 12, 30, 60] {
          let aspects = (0..<count).map { [1.6, 0.6, 1.2, 3.5, 1.6][$0 % 5] as CGFloat }
          let layout = SwitcherLayout.fit(aspects, style: style, size: size, room: room)
          XCTAssertEqual(layout.frames.count, count)
          XCTAssertEqual(layout.rows.flatMap { $0 }, Array(0..<count))
          XCTAssertLessThanOrEqual(layout.visible.height, room.height)
          XCTAssertLessThanOrEqual(layout.visible.width, room.width)
          let all = CGRect(origin: .zero, size: layout.size).insetBy(dx: -0.01, dy: -0.01)
          for (at, frame) in layout.frames.enumerated() {
            XCTAssertTrue(all.contains(frame), "\(style) \(size) \(count)")
            XCTAssertFalse(layout.frames[(at + 1)...].contains { $0.insetBy(dx: 0.01, dy: 0.01).intersects(frame) })
          }
          if style == .thumbnails && count <= 30 { XCTAssertFalse(layout.scrolls, "\(size) \(count)") }
        }
      }
    }
  }

  func testMoreWindowsAreSmallerAndRowsAreEven() {
    func fit(_ count: Int) -> SwitcherLayout {
      SwitcherLayout.fit([CGFloat](repeating: 1.6, count: count), style: .thumbnails, size: .medium, room: room)
    }
    XCTAssertEqual(fit(1).tile, SwitcherSize.medium.preview)
    XCTAssertLessThan(fit(30).tile, fit(4).tile)
    XCTAssertEqual(SwitcherRules.balanced([CGFloat](repeating: 100, count: 12), into: 540, spacing: 4).map(\.count), [4, 4, 4])
    XCTAssertEqual(SwitcherRules.balanced([], into: 540, spacing: 4), [])
  }

  func testSearchingLeavesThePanelAsItWas() {
    let whole = SwitcherLayout.fit([CGFloat](repeating: 1.6, count: 12), style: .thumbnails, size: .medium, room: room)
    for count in [0, 1, 5] {
      let found = whole.filtered([CGFloat](repeating: 1.6, count: count), style: .thumbnails)
      XCTAssertEqual(found.visible, whole.visible)
      XCTAssertEqual(found.tile, whole.tile)
    }
  }

  func testPicturesKeepTheirShape() {
    let room = CGSize(width: 200, height: 100)
    for aspect in [0.4, 1.6, 2, 3.5] as [CGFloat] {
      let size = WindowCard.fitted(aspect, in: room)
      XCTAssertEqual(size.width / size.height, aspect, accuracy: 0.001)
      XCTAssertTrue(size.width <= 200.001 && size.height <= 100.001)
    }
  }

  // MARK: Rules

  func testKeysAddedForTheSwitcher() {
    func action(_ code: Int, _ character: String = "", flags: CGEventFlags = .maskAlternate, searching: Bool = false) -> SwitcherRules.Action? {
      SwitcherRules.action(
        code: code, flags: flags, open: .maskAlternate, commandTab: false, searching: searching, character: character)
    }
    XCTAssertEqual(action(kVK_ANSI_F, "f"), .fullScreen)
    XCTAssertEqual(action(kVK_ANSI_S, "s"), .type("s"))
    XCTAssertEqual(action(kVK_ANSI_F, "f", searching: true), .type("f"))
    XCTAssertEqual(action(kVK_Escape, searching: true), .clear)
    XCTAssertEqual(action(kVK_Escape), .cancel)
    XCTAssertNil(action(kVK_Space, " "))
    // Someone else's shortcut.
    XCTAssertNil(action(kVK_ANSI_S, "s", flags: [.maskAlternate, .maskCommand]))
  }

  func testWhichWindowsAreListed() {
    func lists(
      minimized: Bool = false, hidden: Bool = false, elsewhere: Bool = false, onScreen: Bool = true,
      _ scope: SwitcherScope = .all, showsMinimized: Bool = true, showsHidden: Bool = true
    ) -> Bool {
      SwitcherRules.lists(
        minimized: minimized, hidden: hidden, elsewhere: elsewhere, onScreen: onScreen, scope: scope,
        showsMinimized: showsMinimized, showsHidden: showsHidden)
    }
    XCTAssertTrue(lists(minimized: true, hidden: true, elsewhere: true, onScreen: false))
    XCTAssertFalse(lists(minimized: true, showsMinimized: false))
    XCTAssertFalse(lists(hidden: true, showsHidden: false))
    // Hidden only because it is on another desktop.
    XCTAssertTrue(lists(hidden: true, elsewhere: true, showsHidden: false))
    XCTAssertFalse(lists(elsewhere: true, .desktop))
    XCTAssertTrue(lists(onScreen: false, .desktop))
    XCTAssertFalse(lists(onScreen: false, .screen))
  }

  func testWhereTheHighlightStarts() {
    XCTAssertEqual(SwitcherRules.start(back: false, inFirst: true, count: 3), 1)
    XCTAssertEqual(SwitcherRules.start(back: false, inFirst: true, count: 1), 0)
    XCTAssertEqual(SwitcherRules.start(back: false, inFirst: false, count: 3), 0)
    XCTAssertEqual(SwitcherRules.start(back: true, inFirst: true, count: 3), 2)
  }

  // MARK: Drawing

  private static let apps = ["Safari", "Notes", "Calendar", "Mail", "Music", "Maps", "Photos", "Preview", "Reminders", "TextEdit"]
  private static let titles = [
    "Weekend in Lisbon", "Shopping list", "December", "Inbox", "Late Night Jazz", "Coast walk, 12 km", "Library",
    "Floor plan.pdf", "Today", "Untitled 4",
  ]
  private static let icons: [NSImage] = apps.map { name in
    let at = name == "Safari" ? "/Applications/Safari.app" : "/System/Applications/\(name).app"
    return NSWorkspace.shared.icon(forFile: at)
  }

  /// A made-up window: a title bar, a sidebar and some lines.
  private func picture(_ at: Int, _ size: CGSize) -> CGImage? {
    let scale = 420 / size.width
    let (w, h) = (420.0, size.height * scale)
    let context = CGContext(
      data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let context else { return nil }
    let dark = at % 3 == 1
    func fill(_ colour: NSColor, _ x: Double, _ y: Double, _ wide: Double, _ tall: Double) {
      context.setFillColor(colour.cgColor)
      context.fill(CGRect(x: x, y: h - y - tall, width: wide, height: tall))
    }
    fill(dark ? NSColor(white: 0.13, alpha: 1) : .white, 0, 0, w, h)
    fill(NSColor(white: dark ? 0.2 : 0.93, alpha: 1), 0, 0, w, 20)
    fill(NSColor(white: dark ? 0.17 : 0.96, alpha: 1), 0, 20, w * 0.24, h)
    fill(NSColor(hue: Double(at * 37 % 100) / 100, saturation: 0.55, brightness: 0.85, alpha: 1), w * 0.29, 34, w * 0.65, h * 0.32)
    for line in 0..<max(0, Int((h * 0.5) / 14)) {
      fill(NSColor(white: dark ? 0.45 : 0.75, alpha: 1), w * 0.29, h * 0.32 + 50 + Double(line) * 14, w * (line % 3 == 2 ? 0.4 : 0.62), 5)
    }
    return context.makeImage()
  }

  func windows(_ count: Int, varied: Bool = true) -> [Switcher.Entry] {
    let here = DesktopController.shared.store.current
    return (0..<count).map { at in
      let size = [CGSize(width: 1280, height: 800), CGSize(width: 700, height: 820), CGSize(width: 1100, height: 760), CGSize(width: 1440, height: 860), CGSize(width: 900, height: 600)][at % 5]
      let app = at % 10
      return Switcher.Entry(
        app: .current, icon: Self.icons[app], number: 0, window: AXUIElementCreateApplication(getpid()),
        name: Self.apps[app], title: Self.titles[app], frame: CGRect(origin: .zero, size: size), desktop: here,
        minimized: varied && at % 9 == 3, hidden: varied && at % 9 == 7,
        image: varied && at % 9 == 2 ? nil : picture(at, size))
    }
  }

  func offscreen(_ view: some View, _ size: CGSize, dark: Bool) -> (NSWindow, NSView) {
    let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
    host.sizingOptions = []
    let window = NSWindow(
      contentRect: CGRect(origin: CGPoint(x: -6000, y: -6000), size: size), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = host
    return (window, host)
  }

  /// A desktop with plenty going on, to test how readable the glass is.
  private var busy: some View {
    ZStack {
      LinearGradient(colors: [.blue, .purple, .orange, .yellow], startPoint: .topLeading, endPoint: .bottomTrailing)
      VStack(alignment: .leading, spacing: 5) {
        ForEach(0..<52) { Text(String(repeating: "Busy words behind the glass \($0) ", count: 9)).lineLimit(1) }
      }.font(.system(size: 14)).foregroundStyle(.white)
      HStack(spacing: 260) { Color.white.frame(width: 300); Color.black.frame(width: 260) }.frame(height: 420)
    }
  }

  private func save(_ view: some View, _ size: CGSize, _ name: String, _ folder: String) throws {
    for dark in [false, true] {
      let (window, host) = offscreen(view, size, dark: dark)
      var png: Data?
      window.effectiveAppearance.performAsCurrentDrawingAppearance {
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        png = bitmap.representation(using: .png, properties: [:])
      }
      try XCTUnwrap(png)
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(dark ? "dark" : "light").png"))
    }
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawSwitcher`
  func testDrawSwitcher() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    let suite = "switcher-render-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let switcher = Switcher(defaults: defaults)
    let screen = CGSize(width: 1470, height: 860)
    (switcher.style, switcher.size, switcher.titles) = (.thumbnails, .medium, true)
    func shot(_ name: String) throws {
      try save(SwitcherView(switcher: switcher).background { busy }.clipped(), screen, name, folder)
    }
    for count in [1, 4, 12, 30] {
      switcher.stage(windows(count), index: min(1, count - 1), hinting: count == 4, room: room)
      try shot("switcher-\(count)")
    }
    switcher.stage(windows(12), index: 0, query: "li", room: room)
    try shot("switcher-search")
    switcher.stage(windows(12), index: 0, query: "zebra", room: room)
    try shot("switcher-nothing")
    switcher.style = .icons
    switcher.stage(windows(12), index: 4, room: room)
    try shot("switcher-icons")
    switcher.style = .list
    switcher.stage(windows(12), index: 3, room: room)
    try shot("switcher-list")
    try save(
      Form { SwitcherSettings(switcher: switcher) }.formStyle(.grouped).background(Color(nsColor: .windowBackgroundColor)),
      CGSize(width: 620, height: 620), "settings", folder)
  }
}
