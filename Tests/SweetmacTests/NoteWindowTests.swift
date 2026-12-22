import AppKit
import XCTest
@testable import Sweetmac

@MainActor final class NoteWindowTests: XCTestCase {
  func testFitAtScreenEdges() {
    let screen = CGRect(x: -1200, y: 30, width: 1200, height: 900)
    let initial = CGRect(x: -850, y: 450, width: 400, height: 250)
    let small = NotesController.fitted(initial, height: 10, screen: screen)
    XCTAssertEqual(small.height, 150)
    XCTAssertEqual(small.maxY, initial.maxY)
    let large = NotesController.fitted(initial, height: 4000, screen: screen)
    XCTAssertEqual(large.height, 792)
    XCTAssertTrue(screen.contains(large))
  }

  func testWrappedContent() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let book = Notebook(directory: dir)
    let controller = NotesController()
    let window = controller.makeWindow(book: book)
    let show = ProcessInfo.processInfo.environment["SWEETMAC_LIVE_NOTE"] != nil
    if show { window.makeKeyAndOrderFront(nil) }
    defer { window.delegate = nil; window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    let editor = try XCTUnwrap(controller.editor)
    let manager = try XCTUnwrap(editor.layoutManager)
    let container = try XCTUnwrap(editor.textContainer)
    let before = window.frame
    let sample = """
    # Weekend in Kyoto
    **Saturday** · Morning walk
    - [x] Book the train
    - [ ] Pack the camera
    ---
    ## Trip budget
    budget = 10k
    tickets = 3.5k
    left = budget - tickets
    """
    book.edit(book.current.id) { $0.text = sample }
    try await Task.sleep(for: .milliseconds(350))
    manager.ensureLayout(for: container)
    XCTAssertGreaterThan(manager.usedRect(for: container).height, 150)
    if show {
      try "\(window.windowNumber)".write(toFile: "/tmp/sm-note-window", atomically: true, encoding: .utf8)
      try await Task.sleep(for: .seconds(2))
      XCTAssertGreaterThan(window.frame.height, before.height)
    }
    book.edit(book.current.id) { $0.text = String(repeating: "Long content ", count: 500) }
    try await Task.sleep(for: .milliseconds(250))
    if show { XCTAssertLessThan(window.frame.height, try XCTUnwrap(window.screen).visibleFrame.height) }
    book.add(text: "Short note")
    try await Task.sleep(for: .milliseconds(250))
    if show { XCTAssertEqual(window.frame.height, 150, accuracy: 1) }
  }
}

extension NoteWindowTests {
  func testSwipeThresholdAndDirection() async throws {
    _ = NSApplication.shared
    let host = NoteEditorHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    let scroll = try XCTUnwrap(host.subviews.first as? NSScrollView)
    var steps: [Int] = []
    host.onSwipe = { steps.append($0) }
    for distance in [15, 95, -95] {
      for phase: Int64 in [1, 2, 4] {
        let delta = phase == 2 ? distance : 0
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
          wheel1: 0, wheel2: Int32(delta), wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(delta))
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
      }
    }
    XCTAssertEqual(steps.count, 2)
    XCTAssertEqual(steps.first, steps.last.map { -$0 })
  }
}
