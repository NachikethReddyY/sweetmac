import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest

@testable import Sweetmac

final class ClipCycleTests: XCTestCase {
  private let shortcut = NoteShortcut(
    key: UInt32(kVK_ANSI_V), flags: UInt32(controlKey | cmdKey), label: "⌃⌘V")

  func testStepsWrapAndReleasePastes() {
    var cycle = ClipCycle(count: 3)
    XCTAssertEqual(cycle.handle(.next), .move(1))
    XCTAssertEqual(cycle.handle(.next), .move(2))
    XCTAssertEqual(cycle.handle(.next), .move(0))
    XCTAssertEqual(cycle.handle(.previous), .move(2))
    XCTAssertEqual(cycle.handle(.release), .paste(2))
    XCTAssertEqual(cycle.handle(.release), .none)
    XCTAssertEqual(cycle.handle(.next), .none)
  }

  func testQuickPressPastesTheLatestAndEscapeNothing() {
    var quick = ClipCycle(count: 3)
    XCTAssertEqual(quick.handle(.release), .paste(0))
    var cancelled = ClipCycle(count: 3)
    XCTAssertEqual(cancelled.handle(.cancel), .end)
    XCTAssertEqual(cancelled.handle(.release), .none)
    var empty = ClipCycle(count: 0)
    XCTAssertEqual(empty.handle(.release), .none)
  }

  func testEvents() {
    let held: CGEventFlags = [.maskControl, .maskCommand]
    func read(_ type: CGEventType, _ key: Int, _ flags: CGEventFlags) -> (ClipCycle.Input?, Bool) {
      let result = ClipCycle.input(type, key: key, flags: flags, shortcut: shortcut)
      return (result.input, result.swallow)
    }
    XCTAssertTrue(read(.keyDown, kVK_ANSI_V, held) == (.next, true))
    XCTAssertTrue(read(.keyDown, kVK_ANSI_V, held.union(.maskShift)) == (.previous, true))
    XCTAssertTrue(read(.keyDown, kVK_Escape, held) == (.cancel, true))
    XCTAssertTrue(read(.keyDown, kVK_ANSI_A, held) == (.cancel, false))
    XCTAssertTrue(read(.flagsChanged, 0, held.union(.maskShift)) == (nil, false))
    XCTAssertTrue(read(.flagsChanged, 0, .maskCommand) == (.release, false))
    XCTAssertTrue(read(.leftMouseDown, 0, held) == (.cancel, false))
  }

  func testPlainPasteIsNeverTaken() {
    XCTAssertTrue(ClipCycle.allows(shortcut))
    for flags in [cmdKey, shiftKey, 0] {
      XCTAssertFalse(
        ClipCycle.allows(.init(key: UInt32(kVK_ANSI_V), flags: UInt32(flags), label: "")))
    }
  }

  @MainActor func testOffByDefault() throws {
    let name = "clip-cycle-tests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    XCTAssertFalse(ClipCycleController(defaults: defaults).enabled)
  }

  func testStaysOnScreen() {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
    let size = CGSize(width: 300, height: 260)
    for point in [CGPoint(x: 990, y: 5), CGPoint(x: 0, y: 699), CGPoint(x: 500, y: 350)] {
      let frame = ClipCycleController.frame(size, at: CGRect(origin: point, size: .zero), in: screen)
      XCTAssertTrue(screen.contains(frame))
    }
  }

  private func clip(_ payload: Payload) -> Clip { Clip(payload: payload, source: "Test", icon: nil) }

  func testPrivateCopiesStayHidden() {
    let row = ClipCycleRow(clip(.text("password: hunter2")))
    XCTAssertEqual(row.title, "Private preview")
    XCTAssertNil(row.image)
    XCTAssertEqual(ClipCycleRow(clip(.text("two\n  lines"))).title, "two lines")
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawClipCycle`
  @MainActor func testDrawClipCycle() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw this.")
    }
    _ = NSApplication.shared
    let rows = [
      Payload.text("Meeting moved to Thursday at 3, same room as last week"),
      .text("https://developer.apple.com/design/human-interface-guidelines"),
      .text("password: hunter2"),
      .files([URL(fileURLWithPath: "/tmp/Quarterly report.pdf")]),
      .text("func pasteIfStillFocused(changeCount: Int)"),
    ].map { ClipCycleRow(clip($0)) }
    for dark in [false, true] {
      let host = NSHostingView(
        rootView: ClipCycleView(rows: rows, selected: 1).padding(20)
          .background(dark ? Color(white: 0.08) : Color(white: 0.8)))
      let size = host.fittingSize
      host.frame = CGRect(origin: .zero, size: size)
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "cycle-\(dark ? "dark" : "light").png"))
    }
  }
}
