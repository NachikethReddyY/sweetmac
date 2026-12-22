import XCTest

@testable import Sweetmac

final class ShotCopyKeyTests: XCTestCase {
  func testOnlyCommandCIsTaken() {
    var taken = false
    var key: Int64 = -1
    func send(_ type: CGEventType, _ code: Int64, _ flags: CGEventFlags = [], onCard: Bool = false)
      -> ShotCopyKey.Outcome
    {
      ShotCopyKey.outcome(
        type, key: code, isC: code == 8, flags: flags, onCard: onCard, taken: &taken,
        takenKey: &key)
    }
    XCTAssertEqual(send(.keyDown, 8), .pass, "Typing c")
    XCTAssertEqual(send(.keyDown, 9, .maskCommand), .pass)
    XCTAssertEqual(send(.keyDown, 8, [.maskCommand, .maskShift]), .pass)
    XCTAssertEqual(send(.leftMouseDown, 0, onCard: true), .pass)
    XCTAssertEqual(send(.leftMouseDown, 0), .stop)
    XCTAssertEqual(send(.keyUp, 8), .pass)
    XCTAssertEqual(send(.keyDown, 8, .maskCommand), .copy)
    XCTAssertEqual(send(.keyDown, 8, .maskCommand), .swallow, "Key repeat")
    XCTAssertEqual(send(.keyDown, 0), .pass, "Other keys still work")
    XCTAssertEqual(send(.keyUp, 8), .finish)
  }

  /// Posts a real ⌘C while the listener is on.
  @MainActor func testLiveCopyKey() throws {
    guard ProcessInfo.processInfo.environment["SWEET_HYPER_LIVE"] != nil else {
      throw XCTSkip("Set SWEET_HYPER_LIVE to post test keys. Needs Accessibility access.")
    }
    var copies = 0
    ShotCopyKey.shared.start(card: { nil }, copy: { copies += 1 })
    defer { ShotCopyKey.shared.stop() }
    XCTAssertTrue(ShotCopyKey.shared.isActive)
    let board = NSPasteboard.general.changeCount
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: down)
      event?.flags = down ? .maskCommand : []
      event?.post(tap: .cghidEventTap)
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    XCTAssertEqual(copies, 1)
    XCTAssertFalse(ShotCopyKey.shared.isActive)
    XCTAssertEqual(NSPasteboard.general.changeCount, board, "The app in front never got the key")
    ShotCopyKey.shared.start(seconds: 0.2, card: { nil }, copy: {})
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    XCTAssertFalse(ShotCopyKey.shared.isActive, "Stops after the time limit")
  }
}
