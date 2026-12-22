import XCTest

@testable import Sweetmac

final class ReminderTests: XCTestCase {
  private let file = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).appendingPathComponent("reminders.json")

  override func tearDown() {
    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
  }

  func testTimersFinishDeleteAndPersist() {
    let store = ReminderStore(file: file)
    let start = Date(timeIntervalSince1970: 1000)
    let call = store.add("  Call Alex  ", minutes: 54, now: start)
    let tea = store.add("", minutes: 5000, now: start)
    XCTAssertEqual(call.title, "Call Alex")
    XCTAssertEqual(tea.title, "Reminder")
    XCTAssertEqual(tea.minutes, 999)
    XCTAssertEqual(store.add("", minutes: 0, now: start).minutes, 1)

    XCTAssertEqual(store.finishDue(now: start.addingTimeInterval(59)), [])
    XCTAssertEqual(store.finishDue(now: start.addingTimeInterval(60)).map(\.minutes), [1])
    XCTAssertNotNil(store.delete(tea.id))
    XCTAssertNil(store.delete(tea.id))
    store.link(call.id, to: "external")

    let again = ReminderStore(file: file)
    XCTAssertEqual(again.active.map(\.externalID), ["external"])
    XCTAssertEqual(again.history.count, 2)
    again.clearHistory()
    XCTAssertEqual(ReminderStore(file: file).reminders.map(\.id), [call.id])
  }

  func testPullCoversEveryMinute() {
    XCTAssertEqual(Pull.minutes(-40), 1)
    XCTAssertEqual(Pull.minutes(Pull.longest + 100), 999)
    for minutes in [1, 25, 54, 61] { XCTAssertEqual(Pull.minutes(Pull.distance(minutes)), minutes) }
    XCTAssertEqual(Double(Pull.minutes(Pull.distance(500))), 500, accuracy: 1)
  }

  func testCountdown() {
    let start = Date(timeIntervalSince1970: 0)
    let reminder = ReminderStore(file: file).add("", minutes: 54, now: start)
    XCTAssertEqual(reminder.countdown(at: start), "54")
    XCTAssertEqual(reminder.clock(at: start), "54:00")
    XCTAssertEqual(reminder.clock(at: reminder.due.addingTimeInterval(-9)), "0:09")
    XCTAssertEqual(reminder.countdown(at: start.addingTimeInterval(1)), "54")
    XCTAssertEqual(reminder.countdown(at: reminder.due.addingTimeInterval(-60)), "60s")
    XCTAssertEqual(reminder.countdown(at: reminder.due.addingTimeInterval(9)), "0s")
    XCTAssertEqual(reminder.progress(at: start.addingTimeInterval(27 * 60)), 0.5)
  }

  func testUnreadableFileIsKept() throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("nope".utf8).write(to: file)
    let store = ReminderStore(file: file)
    XCTAssertTrue(store.saveFailed)
    store.add("new", minutes: 1)
    let folder = file.deletingLastPathComponent()
    let kept = try XCTUnwrap(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.contains(".damaged-") })
    XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(kept), encoding: .utf8), "nope")
  }
}
