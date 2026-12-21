import SwiftUI
import XCTest

@testable import Sweetmac

final class HistoryTests: XCTestCase {
  func testClipboard() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for payload in [
      Payload.text("café"), .text("https://example.org"),
      .files([URL(fileURLWithPath: "/tmp/example.txt")]), .image(Data([1, 2, 3])),
    ] {
      XCTAssertTrue(payload.write(to: board))
      XCTAssertEqual(Payload.read(board), payload)
    }
    board.clearContents()
    board.setString("private", forType: .string)
    board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    XCTAssertNil(Payload.read(board))
  }

  func testHistory() {
    let history = History()
    for i in 0...100 { history.insert(.text("Item \(i)")) }
    XCTAssertEqual(history.clips.count, 100)
    history.clips[3].collection = "Notes"
    history.insert(.text("Item 97"))
    XCTAssertEqual(history.clips.count, 100)
    history.group = "Notes"
    history.query = "ITEM"
    XCTAssertEqual(history.visible.map(\.payload), [.text("Item 97")])
    history.paused = true
    history.insert(.text("private"))
    XCTAssertEqual(history.clips.first?.payload, .text("Item 97"))
  }

  @MainActor func testShelf() throws {
    _ = NSApplication.shared
    let history = History()
    history.insert(.text("Design review\n\nCheck the new toolbar and keyboard shortcuts."))
    history.insert(.files([URL(fileURLWithPath: "/Applications/Safari.app")]))
    history.insert(.text("https://developer.apple.com/documentation/appkit"))
    history.insert(.text("Meet at the entrance at 10 am. Bring your notebook."))
    let view = NSHostingView(rootView: Shelf(history: history) { _ in })
    view.frame = NSRect(x: 0, y: 0, width: 1100, height: 328)
    let window = NSWindow(
      contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    window.displayIfNeeded()
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.bounds.height, 328)
    if let path = ProcessInfo.processInfo.environment["SWEETMAC_SNAPSHOT"] {
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
  }
}
