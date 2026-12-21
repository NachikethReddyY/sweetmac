import SwiftUI
import XCTest

@testable import Sweetmac

final class DemoTests: XCTestCase {
  @MainActor func testExportShelf() throws {
    guard let path = ProcessInfo.processInfo.environment["SWEETMAC_ARTWORK"] else {
      throw XCTSkip("Set SWEETMAC_ARTWORK to the motion public directory to export demo frames.")
    }
    _ = NSApplication.shared
    let root = URL(fileURLWithPath: path)
    let history = History()
    func add(_ payload: Payload, _ app: String) {
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple." + app)
      let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
      history.clips.append(
        Clip(payload: payload, source: app == "MobileSMS" ? "Messages" : app, icon: icon))
    }
    add(.image(try Data(contentsOf: root.appendingPathComponent("lake.jpg"))), "Photos")
    add(
      .text(
        "Weekend plans\n\nSaturday · 9:30 AM\nMeet at the ferry terminal. Bring a camera and a warm jacket."
      ), "Notes")
    add(.text("https://www.nps.gov/goga/"), "Safari")
    add(.image(try Data(contentsOf: root.appendingPathComponent("home.jpg"))), "Photos")
    add(.text("The ferry leaves from Gate B at 10:15."), "MobileSMS")
    add(.image(try Data(contentsOf: root.appendingPathComponent("plant.jpg"))), "Photos")
    add(.text("Sunset at Baker Beach"), "Notes")
    func export(_ file: URL, width: CGFloat = 812) throws {
      let rect = NSRect(x: 0, y: 0, width: width, height: 328)
      let view = NSHostingView(rootView: Shelf(history: history) { _ in })
      view.frame = rect
      let window = NSWindow(
        contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .aqua)
      window.backgroundColor = .clear
      window.isOpaque = false
      window.contentView = view
      window.displayIfNeeded()
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
      view.cacheDisplay(in: rect, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: file)
    }
    for index in [0, 4] {
      history.selected = history.clips[index].id
      try export(root.appendingPathComponent("shelf-\(index).png"), width: 1610)
    }
    let assets = root.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("site/assets")
    add(.text("https://www.sfmoma.org/visit/"), "Safari")
    add(.text("https://www.ferrybuildingmarketplace.com/"), "Safari")
    history.query = "links from Safari"
    history.selected = history.visible.first?.id
    try export(assets.appendingPathComponent("search.png"))
    history.query = ""
    history.collections = ["Weekend", "Reading", "Work"]
    history.group = "Weekend"
    for i in [0, 1, 4] { history.clips[i].collection = "Weekend" }
    history.selected = history.visible.first?.id
    try export(assets.appendingPathComponent("tabs.png"))
    let screenshot = NSImage(size: NSSize(width: 640, height: 500), flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      ("Ferry ticket" as NSString).draw(
        at: NSPoint(x: 40, y: 340),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 58), .foregroundColor: NSColor.black])
      ("Gate B    10:15 AM" as NSString).draw(
        at: NSPoint(x: 40, y: 220),
        withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
      return true
    }
    let data = try XCTUnwrap(screenshot.tiffRepresentation)
    add(.image(data), "Preview")
    let index = ImageIndex.analyze(data)
    XCTAssertTrue(index.text.localizedCaseInsensitiveContains("Ferry"), index.text)
    history.clips[history.clips.count - 1].index = index
    history.group = nil
    history.clips.insert(history.clips.removeLast(), at: 0)
    history.query = "ferry"
    history.selected = history.visible.first?.id
    try export(assets.appendingPathComponent("image.png"))
  }
}
