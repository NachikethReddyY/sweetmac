import SwiftUI
import XCTest
@testable import Sweetmac

final class ShelfTests: XCTestCase {
  func testBatchActions() {
    let h = History()
    for word in ["three", "two", "one"] { h.insert(.text(word)) }
    let ids = h.clips.map(\.id)
    h.select(ids[2], modifiers: .command)
    XCTAssertEqual(h.selection.ids, [ids[0], ids[2]])
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(h.batch(for: h.clips[2]).writeSelection(to: board))
    XCTAssertEqual(board.string(forType: .string), "one\nthree")
    h.select(ids[2], modifiers: .command)
    h.select(ids[2], modifiers: .shift)
    XCTAssertEqual(h.selection.ids, Set(ids))
    h.select(ids[1], modifiers: .shift)
    XCTAssertEqual(h.selection.ids, Set(ids.prefix(2)))
    h.assign(h.selection.ids, to: h.collections[0])
    h.group = h.collections[0]
    XCTAssertEqual(h.visible.count, 2)
    h.editTab(h.collections[0], to: nil)
    XCTAssertNil(h.group)
    XCTAssertEqual(h.visible.count, 3)
    h.selection.selectAll(ids)
    h.query = "three"
    XCTAssertEqual(h.batch(for: h.clips[2]).map(\.id), [ids[2]])
  }

  func testDateCards() throws {
    let calendar = Calendar.current
    let now = Date()
    let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
    let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -8, to: now))
    let clips = [now, yesterday, yesterday, earlier].map {
      Clip(payload: .text("sample"), date: $0, source: "Example", icon: nil)
    }
    let entries = ShelfEntry.entries(clips, now: now)
    XCTAssertEqual(entries.map(\.id), [.clip(clips[0].id), .day(calendar.startOfDay(for: yesterday)),
      .clip(clips[1].id), .clip(clips[2].id), .day(calendar.startOfDay(for: earlier)), .clip(clips[3].id)])
    XCTAssertEqual(ShelfEntry.entries([clips[3]], now: now).first?.id, .day(calendar.startOfDay(for: earlier)))
  }

  @MainActor func testCompactTabs() throws {
    _ = NSApplication.shared
    let history = History()
    history.editTab("Code Snippets", to: nil)
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    history.clips = (0..<60).map { i in
      Clip(payload: .text("Note \(i + 1)"), date: i < 2 ? Date() : yesterday, source: "Notes", icon: nil)
    }
    history.selected = history.clips.first?.id
    history.select(history.clips[1].id, modifiers: .command)
    let host = NSHostingView(rootView: Shelf(history: history) { _ in })
    let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 1100,height: 328),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    window.displayIfNeeded()
    host.layoutSubtreeIfNeeded()
    if let path = ProcessInfo.processInfo.environment["SWEETMAC_TABS"] {
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    XCTAssertEqual(host.bounds.width, 1100)
  }
}
