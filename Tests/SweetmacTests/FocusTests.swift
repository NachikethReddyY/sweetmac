import XCTest

@testable import Sweetmac

final class FocusTests: XCTestCase {
  private var file: URL!
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() {
    file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: file) }

  func testPauseExtendAndFinish() throws {
    let store = FocusStore(file: file)
    store.start(now: start)
    store.pause(now: start + 600)
    XCTAssertEqual(store.remaining(at: start + 5000), 900)
    store.extend(minutes: 5, now: start + 5000)
    store.start(now: start + 5000)
    XCTAssertEqual(store.remaining(at: start + 5000), 1200)
    XCTAssertNil(store.finishIfDue(now: start + 6199))
    let finished = try XCTUnwrap(store.finishIfDue(now: start + 9000))
    XCTAssertEqual(finished.phase, .focus)
    XCTAssertEqual(finished.ended, start + 6200)
    XCTAssertEqual(store.records, [FocusRecord(ended: start + 6200, seconds: 1800, completed: true)])
    XCTAssertEqual(store.clock, FocusClock(phase: .shortBreak, round: 1))
    XCTAssertEqual(FocusStore(file: file).clock, store.clock)
    XCTAssertEqual(FocusStore(file: file).records, store.records)
  }

  func testLongBreakFollowsTheLastRound() {
    let store = FocusStore(file: file, plan: FocusPlan(focus: 1, shortBreak: 1, longBreak: 1, rounds: 2))
    var phases: [FocusPhase] = []
    for index in 0..<5 {
      store.start(now: start + Double(index * 100))
      _ = store.finishIfDue(now: start + Double(index * 100 + 60))
      phases.append(store.clock.phase)
    }
    XCTAssertEqual(phases, [.shortBreak, .focus, .longBreak, .focus, .shortBreak])
  }

  func testAbandonedTimeCountsButNotAsASession() {
    let store = FocusStore(file: file)
    store.start(now: start)
    store.reset(now: start + 30)
    XCTAssertTrue(store.records.isEmpty)
    store.start(now: start)
    store.skip(now: start + 300)
    XCTAssertEqual(store.records, [FocusRecord(ended: start + 300, seconds: 300, completed: false)])
    XCTAssertEqual(store.clock, FocusClock(phase: .shortBreak))
    XCTAssertEqual(store.streak(now: start + 300), 0)
    XCTAssertEqual(store.days(7, now: start + 300).last?.seconds, 300)
    XCTAssertEqual(store.days(7, now: start + 300).last?.sessions, 0)
  }

  func testStreakLastsUntilADayIsMissed() {
    let store = FocusStore(file: file)
    for day in 0..<3 {
      let now = start + Double(day * 86_400)
      store.skip(now: now)
      if store.clock.phase != .focus { store.skip(now: now) }
      store.start(now: now)
      _ = store.finishIfDue(now: now + 1500)
    }
    let last = start + 2 * 86_400 + 1500
    XCTAssertEqual(store.streak(now: last), 3)
    XCTAssertEqual(store.streak(now: last + 86_400), 3)
    XCTAssertEqual(store.streak(now: last + 2 * 86_400), 0)
  }

  func testWebsiteBlocking() {
    XCTAssertEqual(FocusGuard.domain(" https://www.YouTube.com/feed "), "youtube.com")
    XCTAssertEqual(FocusGuard.domain("news.ycombinator.com"), "news.ycombinator.com")
    XCTAssertNil(FocusGuard.domain("youtube"))
    XCTAssertNil(FocusGuard.domain("not a site"))
    let blocked = ["youtube.com", "x.com"]
    XCTAssertEqual(FocusGuard.blockedDomain(for: "https://m.youtube.com/watch?v=1", in: blocked), "youtube.com")
    XCTAssertNil(FocusGuard.blockedDomain(for: "https://netflix.com/", in: blocked))
    XCTAssertNil(FocusGuard.blockedDomain(for: "https://example.com/?u=youtube.com", in: blocked))
    XCTAssertNil(FocusGuard.blockedDomain(for: "chrome://newtab/", in: blocked))
  }
}
