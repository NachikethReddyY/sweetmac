import SwiftUI
import XCTest

@testable import Sweetmac

/// Made-up events only. Nothing here opens the real calendar or asks for access to it.
private final class MadeUpCalendar: CalendarSource, @unchecked Sendable {
  var access: CalendarAccess
  var answer = CalendarAccess.allowed
  var events: [CalendarEvent]
  var infos = [
    CalendarInfo(id: "home", title: "Home", account: "iCloud", color: .systemOrange),
    CalendarInfo(id: "work", title: "Work", account: "Northwind", color: .systemBlue),
    CalendarInfo(id: "holidays", title: "Holidays", account: "Northwind", color: .systemGreen, canAdd: false),
  ]
  private(set) var asked = 0
  private(set) var reads: [DateInterval] = []
  private(set) var saved: [EventDraft] = []
  private(set) var changed: (@Sendable () -> Void)?

  init(_ events: [CalendarEvent] = [], access: CalendarAccess = .allowed) {
    self.events = events
    self.access = access
  }
  func request() async -> Bool {
    asked += 1
    access = answer
    return access == .allowed
  }
  func read(_ days: DateInterval) async -> (calendars: [CalendarInfo], events: [CalendarEvent]) {
    reads.append(days)
    return (infos, events)
  }
  func usual() async -> String? { "work" }
  func save(_ draft: EventDraft) async throws { saved.append(draft) }
  func watch(_ changed: (@Sendable () -> Void)?) { self.changed = changed }
}

private final class Hands { var now: Date; init(_ now: Date) { self.now = now } }

final class CalendarTests: XCTestCase {
  private func clock(_ zone: String = "Europe/Berlin", _ locale: String = "en_GB") -> CalendarClock {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.locale = Locale(identifier: locale)
    return CalendarClock(calendar: calendar, locale: Locale(identifier: locale))
  }
  private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 8, _ clock: CalendarClock? = nil) -> Date {
    (clock ?? self.clock()).calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
  }
  private func event(
    _ title: String, _ start: Date, minutes: Double = 60, allDay: Bool = false, _ standing: CalendarEvent.Standing = .on
  ) -> CalendarEvent {
    CalendarEvent(
      id: title, title: title, start: start, end: start.addingTimeInterval(minutes * 60 - (allDay ? 1 : 0)), isAllDay: allDay,
      standing: standing)
  }
  private func titles(_ agenda: CalendarAgenda) -> [[String]] { agenda.days.map { $0.events.map(\.title) } }

  // MARK: The day

  func testTodayIsListedWithAllDayEventsFirst() {
    let agenda = CalendarAgenda(
      [event("Cinema", at(14, 19)), event("Lunch", at(14, 14)), event("Holiday", at(14, 0), minutes: 1440, allDay: true),
        event("Yesterday", at(13, 10)), event("Tomorrow", at(15, 9))], now: at(14, 9, 53), clock: clock())
    XCTAssertEqual(titles(agenda), [["Holiday", "Lunch", "Cinema"]])
    XCTAssertEqual(agenda.headline?.title, "Lunch")
    XCTAssertFalse(agenda.isDone)
  }

  func testTomorrowTakesOverOnceTodayIsFinished() {
    let events = [
      event("Lunch", at(14, 14)), event("Trip", at(14, 0), minutes: 2 * 1440, allDay: true), event("Dentist", at(15, 9)),
      event("Later", at(16, 9)),
    ]
    XCTAssertEqual(titles(CalendarAgenda(events, now: at(14, 14, 59), clock: clock())), [["Trip", "Lunch"]])
    let done = CalendarAgenda(events, now: at(14, 15), clock: clock())
    // The trip goes on, but is said once.
    XCTAssertEqual(titles(done), [["Trip"], ["Dentist"]])
    XCTAssertEqual(done.headline?.title, "Dentist")
    XCTAssertTrue(done.isDone)
    XCTAssertEqual(titles(CalendarAgenda([event("Later", at(16, 9))], now: at(14, 9), clock: clock())), [])
    XCTAssertNil(CalendarAgenda([event("Later", at(16, 9))], now: at(14, 9), clock: clock()).headline)
  }

  func testMidnightStartsANewDay() {
    let events = [event("Late show", at(14, 23), minutes: 120), event("Dentist", at(15, 9))]
    XCTAssertEqual(titles(CalendarAgenda(events, now: at(14, 23, 30), clock: clock())), [["Late show"]])
    let next = CalendarAgenda(events, now: at(15, 0), clock: clock())
    XCTAssertEqual(titles(next), [["Late show", "Dentist"]])
    XCTAssertEqual(next.headline?.title, "Late show")
    XCTAssertEqual(clock().label(events[0], on: at(14, 12)), "23:00")
    XCTAssertEqual(clock().label(events[0], on: at(15, 12)), "– 01:00")
    // One that ends at midnight doesn’t spill into the next day.
    XCTAssertEqual(titles(CalendarAgenda([event("Ends", at(14, 23))], now: at(15, 0), clock: clock())), [])
  }

  func testEventsOverSeveralDaysReadRightOnEach() {
    let trip = event("Conference", at(13, 15), minutes: 2 * 1440)
    XCTAssertEqual((13...15).map { clock().label(trip, on: at($0, 12)) }, ["15:00", "all-day", "– 15:00"])
    // It isn’t “on now” all the way through, but its start is worth knowing about.
    let agenda = CalendarAgenda([trip, event("Call", at(14, 16))], now: at(14, 12), clock: clock())
    XCTAssertEqual(agenda.headline?.title, "Call")
    XCTAssertEqual(CalendarAgenda([trip], now: at(13, 14), clock: clock()).headline?.title, "Conference")
  }

  func testOfSeveralAtOnceTheLatestIsOnAndTheNextGoesAheadWhenClose() {
    let events = [event("Workshop", at(14, 9), minutes: 240), event("Call", at(14, 10)), event("Review", at(14, 11))]
    func headline(_ hour: Int, _ minute: Int) -> String? {
      CalendarAgenda(events, now: at(14, hour, minute), clock: clock()).headline?.title
    }
    XCTAssertEqual(headline(9, 30), "Workshop")
    XCTAssertEqual(headline(9, 50), "Call")
    XCTAssertEqual(headline(10, 20), "Call")
    XCTAssertEqual(headline(10, 50), "Review")
    XCTAssertEqual(headline(12, 30), "Workshop")
    XCTAssertNil(headline(13, 0))
  }

  func testDeclinedAndCancelledNeverCountDownOrJoin() {
    let link = URL(string: "https://meet.google.com/abc")
    for standing in [CalendarEvent.Standing.declined, .cancelled] {
      var off = event("Off", at(14, 10), standing)
      off.link = link
      let agenda = CalendarAgenda([off], now: at(14, 9, 55), clock: clock())
      XCTAssertNil(agenda.headline)
      XCTAssertNil(CalendarCountdown.next([off], lead: 3600, now: at(14, 9, 55)))
      XCTAssertNil(clock().status(off, now: at(14, 9, 55)))
      XCTAssertFalse(clock().canJoin(off, now: at(14, 10, 5)))
      XCTAssertTrue(CalendarAgenda.busy([off], now: at(14, 9), clock: clock()).isEmpty)
    }
  }

  // MARK: Words

  func testTimesFollowTheRegionAndTimeZone() {
    let lunch = event("Lunch", at(14, 14))
    XCTAssertEqual(clock().label(lunch, on: lunch.start), "14:00")
    let us = clock("America/New_York", "en_US")
    XCTAssertEqual(us.label(lunch, on: lunch.start).replacingOccurrences(of: "\u{202f}", with: " "), "8:00 AM")
    // Late in Berlin is still the same evening in New York, and already tomorrow in Tokyo.
    let late = event("Late", at(14, 23))
    XCTAssertEqual(clock().day(late.start, now: at(14, 9)), "Today")
    XCTAssertEqual(us.day(late.start, now: at(14, 9)), "Today")
    XCTAssertEqual(clock("Asia/Tokyo").day(late.start, now: at(14, 9)), "Tomorrow")
  }

  func testStatusSaysNowOrHowLong() {
    let call = event("Call", at(14, 10), minutes: 30)
    XCTAssertNil(clock().status(call, now: at(14, 8, 59)))
    XCTAssertEqual(clock().status(call, now: at(14, 9)), "in 60 min")
    XCTAssertEqual(clock().status(call, now: at(14, 9, 48)), "in 12 min")
    XCTAssertEqual(clock().status(call, now: at(14, 10)), "Now, until 10:30")
    XCTAssertNil(clock().status(call, now: at(14, 10, 30)))
    XCTAssertEqual(clock().when(call, now: at(14, 9)), "10:00 – 10:30")
    XCTAssertEqual(clock().when(call, now: at(13, 9)), "Tomorrow, 10:00 – 10:30")
  }

  func testDaysOfOddLengthsStayWhole() {
    // Clocks go back on 25 October and forward on 29 March, both in 2026.
    XCTAssertEqual(clock().span(at(25, 12, month: 10)).duration, 25 * 3600)
    XCTAssertEqual(clock().span(at(29, 12, month: 3)).duration, 23 * 3600)
    let late = event("Late", at(25, 23, 30, month: 10), minutes: 15)
    XCTAssertEqual(titles(CalendarAgenda([late], now: at(25, 9, month: 10), clock: clock())), [["Late"]])
  }

  func testTheMenuBarCountdown() {
    let now = at(14, 9)
    func minutes(_ title: String, _ wait: Double) -> CalendarEvent { event(title, now.addingTimeInterval(wait * 60)) }
    func next(_ events: CalendarEvent...) -> String? { CalendarCountdown.next(events, lead: 1800, now: now)?.title }
    XCTAssertNil(next(minutes("Later", 45)))
    XCTAssertNil(next(minutes("Over", -20)))
    XCTAssertEqual(next(minutes("Second", 25), minutes("First", 12)), "First")
    XCTAssertEqual(next(minutes("Started", -2), minutes("Later", 20)), "Started")
    XCTAssertEqual(next(minutes("Started", -2), minutes("Next", 3)), "Next")
    XCTAssertNil(next(event("Holiday", at(14, 9, 10), allDay: true)))
    XCTAssertNil(CalendarCountdown.next([minutes("Call", 5)], lead: 0, now: now))
    XCTAssertEqual(CalendarCountdown.title(minutes("Standup", 11.5), now: now), "Standup in 12 min")
    XCTAssertEqual(CalendarCountdown.title(minutes("Standup", -1), now: now), "Standup now")
    XCTAssertEqual(CalendarCountdown.title(minutes("Quarterly planning review", 5), now: now), "Quarterly planning… in 5 min")
  }

  func testFocusGoesBeforeTimersInSweetmacsOwnItem() {
    XCTAssertNil(Brand.menu(focus: nil, reminder: nil).text)
    XCTAssertEqual(Brand.menu(focus: "F", reminder: "R").text, "F")
    XCTAssertEqual(Brand.menu(focus: nil, reminder: "R").text, "R")
  }

  // MARK: Waking only when needed

  func testItSleepsUntilSomethingReadsDifferently() {
    func next(_ events: [CalendarEvent], _ now: Date) -> Date { CalendarAgenda.change(after: now, events: events, clock: clock()) }
    XCTAssertEqual(next([], at(14, 9)), at(15, 0))
    let call = event("Call", at(14, 14))
    XCTAssertEqual(next([call], at(14, 9)), at(14, 13))
    XCTAssertEqual(next([call], at(14, 13)), at(14, 13, 1))
    XCTAssertEqual(next([call], at(14, 13, 47).addingTimeInterval(20)), at(14, 13, 48))
    XCTAssertEqual(next([call], at(14, 13, 59)), at(14, 14))
    XCTAssertEqual(next([call], at(14, 14)), at(14, 14, 5))
    XCTAssertEqual(next([call], at(14, 14, 5)), at(14, 15))
    XCTAssertEqual(next([call], at(14, 15)), at(15, 0))
    XCTAssertEqual(next([event("Holiday", at(14, 0), minutes: 1440, allDay: true)], at(14, 9)), at(15, 0))
  }

  func testTheWeekAndMonth() {
    let events = [
      event("Over", at(14, 8)), event("Trip", at(12, 0), minutes: 4 * 1440, allDay: true), event("Call", at(14, 14)),
      event("Dentist", at(17, 9)), event("Far", at(21, 9)),
    ]
    let week = CalendarAgenda.week(events, now: at(14, 9, 30), clock: clock())
    XCTAssertEqual(week.map { $0.events.map(\.title) }, [["Trip", "Call"], ["Dentist"]])
    let busy = CalendarAgenda.busy(events, now: at(14, 9), clock: clock())
    XCTAssertEqual(busy, Set([12, 13, 14, 15, 17, 21].map { at($0, 0) }))
  }

  // MARK: Links

  func testOnlyRealMeetingLinksCanBeJoined() {
    for good in ["https://us02web.zoom.us/j/123?pwd=a", "https://meet.google.com/abc-defg-hij", "https://acme.webex.com/meet/sam",
      "https://teams.microsoft.com/l/meetup-join/19%3ameeting", "https://facetime.apple.com/join#v=1&p=x"] {
      XCTAssertEqual(MeetingLink.first(in: ["Join (\(good))."])?.absoluteString, good)
    }
    for bad in ["http://zoom.us/j/1", "https://zoom.us.evil.example/j/1", "https://evil.example/zoom.us/j/1", "https://notzoom.us/j/1",
      "https://zoom.us@evil.example/j/1", "https://user:pass@zoom.us/j/1", "https://zoom.us:8443/j/1", "https://zoom.us/download",
      "https://support.zoom.us/hc/en-us", "https://meet.google.com/", "zoommtg://zoom.us/join?confno=1", "file:///zoom.us/j/1"] {
      XCTAssertNil(MeetingLink.first(in: [bad]), bad)
    }
    // Goes past links that aren’t meetings.
    XCTAssertEqual(
      MeetingLink.first(in: [nil, "Agenda: https://example.com/a then https://meet.google.com/xyz?a=1&amp;b=2"])?.absoluteString,
      "https://meet.google.com/xyz?a=1&b=2")
  }

  func testAnEventOpensInCalendarOnItsOwnDay() {
    var call = event("Call", at(14, 14))
    XCTAssertNil(call.showURL)
    call.itemID = "AB/12:3"
    XCTAssertEqual(call.showURL?.absoluteString, "ical://ekevent/AB%2F12%3A3?method=show&options=more")
    call.recurs = true
    XCTAssertEqual(call.showURL?.absoluteString, "ical://ekevent/20260814T120000Z/AB%2F12%3A3?method=show&options=more")
  }

  // MARK: Writing one

  func testADraftKeepsItsLengthAndSaysWhatIsWrong() {
    var draft = EventDraft(now: at(14, 9, 53), calendarID: "work", calendar: clock().calendar)
    XCTAssertEqual(draft.start, at(14, 10))
    XCTAssertEqual(draft.end, at(14, 11))
    draft.start = at(14, 15)
    XCTAssertEqual(draft.end, at(14, 16))
    XCTAssertNil(draft.problem)
    draft.end = at(13, 14)
    XCTAssertNotNil(draft.problem)
    draft.isAllDay = true
    XCTAssertNotNil(draft.problem)
  }

  // MARK: The controller

  @MainActor private func controller(
    _ source: MadeUpCalendar, _ hands: Hands, places: [CalendarController.Place] = [], utilities on: [SuitePage] = [.notch, .dockshelf],
    clock: CalendarClock? = nil
  ) throws -> (CalendarController, UtilityStore, DockShelfStore) {
    let name = "calendar-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    places.forEach { defaults.set(true, forKey: $0.rawValue) }
    let utilities = UtilityStore(defaults: defaults)
    on.forEach(utilities.install)
    let dock = DockShelfStore(defaults: defaults)
    let calendar = CalendarController(
      defaults: defaults, source: source, utilities: utilities, dock: dock, clock: clock ?? self.clock(), showsItem: false,
      now: { hands.now })
    return (calendar, utilities, dock)
  }

  @MainActor private func settle(_ what: String = "", until done: () -> Bool) async throws {
    for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(done(), what)
  }

  @MainActor func testNothingIsAskedOrReadUntilItIsTurnedOn() async throws {
    let source = MadeUpCalendar([event("Lunch", at(14, 14))], access: .notAsked)
    let (calendar, utilities, dock) = try controller(source, Hands(at(14, 9)))
    calendar.observe()
    utilities.install(.calendar)
    calendar.checkAccess()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(source.asked, 0)
    XCTAssertTrue(source.reads.isEmpty)
    XCTAssertFalse(calendar.running)

    await calendar.turn(.dock, true)
    XCTAssertEqual(source.asked, 1)
    XCTAssertTrue(dock.config.hasCalendar)
    XCTAssertFalse(calendar.shows(.menuBar))
    XCTAssertFalse(calendar.shows(.notch))
    try await settle { calendar.agenda.headline?.title == "Lunch" }
    await calendar.turn(.notch, true)
    XCTAssertEqual(source.asked, 1)

    // The last place turned off stops everything.
    await calendar.turn(.dock, false)
    XCTAssertFalse(dock.config.hasCalendar)
    XCTAssertTrue(calendar.running)
    await calendar.turn(.notch, false)
    XCTAssertFalse(calendar.running)
    XCTAssertFalse(calendar.isWaiting)
    XCTAssertNil(source.changed)
    XCTAssertTrue(calendar.events.isEmpty)
  }

  @MainActor func testARefusalTurnsNothingOn() async throws {
    let source = MadeUpCalendar(access: .notAsked)
    source.answer = .denied
    let (calendar, _, _) = try controller(source, Hands(at(14, 9)))
    calendar.observe()
    await calendar.turn(.menuBar, true)
    XCTAssertTrue(calendar.refused)
    XCTAssertTrue(calendar.places.isEmpty)
    await calendar.turn(.menuBar, true)
    XCTAssertEqual(source.asked, 1, "macOS answers only once")
  }

  @MainActor func testAccessTakenAwayStopsAndGivenBackResumes() async throws {
    let source = MadeUpCalendar([event("Lunch", at(14, 14))])
    let (calendar, utilities, _) = try controller(source, Hands(at(14, 9)), places: [.menuBar])
    calendar.observe()
    // It was on before Calendar had its own page.
    XCTAssertTrue(utilities.isEnabled(.calendar))
    try await settle { calendar.loaded }
    source.access = .denied
    calendar.checkAccess()
    XCTAssertFalse(calendar.running)
    XCTAssertTrue(calendar.shows(.menuBar))
    source.access = .allowed
    calendar.checkAccess()
    try await settle { calendar.agenda.headline?.title == "Lunch" }
    XCTAssertEqual(source.asked, 0)
    utilities.setEnabled(false, for: .calendar)
    XCTAssertFalse(calendar.running)
    utilities.setEnabled(true, for: .calendar)
    XCTAssertTrue(calendar.running)
    utilities.uninstall(.calendar)
    XCTAssertTrue(calendar.places.isEmpty)
  }

  @MainActor func testItReadsWhenTheCalendarChangesAndNotOtherwise() async throws {
    let source = MadeUpCalendar([event("Lunch", at(14, 14))])
    let hands = Hands(at(14, 9))
    let (calendar, _, _) = try controller(source, hands, places: [.notch])
    calendar.observe()
    try await settle { calendar.loaded }
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(source.reads.count, 1)
    XCTAssertTrue(calendar.isWaiting)
    // August as a whole, and the coming week.
    XCTAssertEqual(source.reads[0], DateInterval(start: at(1, 0), end: at(1, 0, month: 9)))

    source.events = [event("Moved", at(14, 15))]
    for _ in 0..<20 { source.changed?() }
    try await settle { calendar.agenda.headline?.title == "Moved" }
    XCTAssertEqual(source.reads.count, 2, "A burst of changes is read once")

    hands.now = at(31, 9)
    calendar.reload()
    try await settle { source.reads.count == 3 }
    XCTAssertEqual(source.reads[2].end, at(8, 0, month: 9))
  }

  @MainActor func testCalendarsAndKindsSwitchedOffAreRememberedAndHidden() async throws {
    var work = event("Work", at(14, 10))
    work.calendarID = "work"
    let source = MadeUpCalendar([
      work, event("Holiday", at(14, 0), minutes: 1440, allDay: true), event("No", at(14, 11), .declined),
    ])
    let (calendar, _, _) = try controller(source, Hands(at(14, 9)), places: [.menuBar])
    calendar.observe()
    try await settle { calendar.loaded }
    XCTAssertEqual(calendar.events.map(\.title), ["Work", "Holiday"])
    calendar.showsDeclined = true
    XCTAssertEqual(calendar.events.count, 3)
    calendar.showsAllDay = false
    calendar.hidden = ["work"]
    XCTAssertEqual(calendar.events.map(\.title), ["No"])
    XCTAssertEqual(source.reads.count, 1)
    let menu = calendar.options()
    XCTAssertEqual(menu.items.first { $0.title == "Work" }?.state, .off)
    XCTAssertEqual(menu.items.first { $0.title == "Home" }?.state, .on)
    XCTAssertEqual(menu.items.filter(\.isSectionHeader).map(\.title), ["Northwind", "iCloud"])
  }

  @MainActor func testAnEventIsSavedOnlyByAdd() async throws {
    let source = MadeUpCalendar()
    let (calendar, _, _) = try controller(source, Hands(at(14, 9, 53)), places: [.menuBar])
    calendar.observe()
    try await settle { calendar.loaded }
    var draft = await calendar.draft()
    XCTAssertEqual(draft.calendarID, "work")
    XCTAssertTrue(source.saved.isEmpty)
    draft.title = "Dentist"
    draft.end = draft.start.addingTimeInterval(-60)
    let refused = await calendar.add(draft)
    XCTAssertNotNil(refused)
    XCTAssertTrue(source.saved.isEmpty)
    draft.end = draft.start.addingTimeInterval(900)
    let problem = await calendar.add(draft)
    XCTAssertNil(problem)
    XCTAssertEqual(source.saved, [draft])
  }

  @MainActor func testArrowKeysGoRoundTheMenu() {
    let agenda = CalendarAgenda([event("Lunch", at(14, 14))], now: at(14, 9), clock: clock())
    let rows = CalendarPanelModel.rows(agenda, running: true)
    XCTAssertEqual(rows, [.event("Lunch", at(14, 0)), .new, .open, .options])
    let model = CalendarPanelModel()
    model.step(1, in: rows)
    XCTAssertEqual(model.selected, rows[0])
    model.step(-1, in: rows)
    XCTAssertEqual(model.selected, .options)
    XCTAssertEqual(CalendarPanelModel.rows(agenda, running: false), [.open, .options])
  }

  // MARK: Pictures

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawCalendar`
  @MainActor func testDrawCalendar() async throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String, backdrop: Color = Color(nsColor: .windowBackgroundColor)) async throws {
      for dark in [false, true] {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(backdrop)
          .environment(\.colorScheme, dark ? .dark : .light))
        // Never put on the screen.
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        window.contentView = nil
      }
    }
    func made(
      _ events: [CalendarEvent], _ now: Date, access: CalendarAccess = .allowed, clock: CalendarClock? = nil, declined: Bool = false
    ) async throws -> CalendarController {
      let (calendar, _, _) = try controller(
        MadeUpCalendar(events, access: access), Hands(now), places: access == .notAsked ? [] : CalendarController.Place.allCases, clock: clock)
      calendar.observe()
      calendar.showsDeclined = declined
      if access == .allowed { try await settle { calendar.loaded } }
      return calendar
    }
    func colored(_ event: CalendarEvent, _ color: NSColor, _ link: String? = nil) -> CalendarEvent {
      var event = event
      event.color = color
      event.link = link.flatMap(URL.init)
      return event
    }
    let reference = [
      colored(event("Shoot YT video", at(14, 10)), .systemRed), colored(event("Lunch with Tom", at(14, 14)), .systemOrange),
      colored(event("Cinema: Spider-Man Brand New Day", at(14, 19), minutes: 150), .systemPurple),
    ]
    let zoom = "https://us02web.zoom.us/j/123", meet = "https://meet.google.com/abc"
    let busyDay = [
      colored(event("Offsite in Lisbon", at(13, 0), minutes: 3 * 1440, allDay: true), .systemGreen),
      colored(event("Lena’s birthday", at(14, 0), minutes: 1440, allDay: true), .systemPink),
      colored(event("Standup", at(14, 9), minutes: 15), .systemBlue, zoom),
      colored(event("Hiring sync", at(14, 9, 30), minutes: 30), .systemBlue),
      colored(event("Workshop with a very long name that has to be cut short somewhere", at(14, 10), minutes: 180), .systemOrange),
      colored(event("Design review", at(14, 11), minutes: 45), .systemBlue, meet),
      colored(event("Budget", at(14, 11), .declined), .systemBlue, meet),
      colored(event("Customer call", at(14, 11, 50), minutes: 30), .systemTeal, zoom),
      colored(event("Lunch", at(14, 13)), .systemOrange), colored(event("One to one", at(14, 14), minutes: 30), .systemBlue, meet),
      colored(event("Roadmap", at(14, 14, 30)), .systemBlue), colored(event("Old review", at(14, 15), .cancelled), .systemBlue),
      colored(event("Gym", at(14, 18)), .systemGreen),
      colored(event("Flight home", at(15, 8), minutes: 190), .systemOrange), colored(event("Planning", at(17, 9)), .systemBlue, zoom),
    ]
    let shows: [(String, CalendarController, CalendarPanelModel.Row?)] = [
      ("reference", try await made(reference, at(14, 8, 53)), .event("Lunch with Tom", at(14, 0))),
      ("soon", try await made([colored(reference[0], .systemRed, meet), reference[1], reference[2]], at(14, 9, 53)), .event("Shoot YT video", at(14, 0))),
      ("busy", try await made(busyDay, at(14, 11, 20), declined: true), nil),
      ("tomorrow", try await made(busyDay.filter { $0.title != "Offsite in Lisbon" && $0.title != "Lena’s birthday" }, at(14, 20)), nil),
      ("empty", try await made([], at(14, 9)), nil),
      ("not-asked", try await made([], at(14, 9), access: .notAsked), nil),
      ("no-access", try await made([], at(14, 9), access: .denied), .open),
      ("twelve-hour", try await made(busyDay.filter { $0.start > self.at(14, 11, 30) }, at(14, 11, 20), clock: clock("Europe/Berlin", "en_US")), .new),
    ]
    for (name, calendar, selected) in shows {
      let model = CalendarPanelModel()
      model.selected = selected
      // The offscreen window has no WindowServer backdrop for Liquid Glass.
      let view = CalendarPanelView(controller: calendar, model: model, usesGlass: false).padding(16)
      try await draw(view, CGSize(width: 344, height: name == "busy" ? 500 : 330), "menu-\(name)")
      let notch = NotchCalendarPage(notch: NotchController(defaults: try XCTUnwrap(UserDefaults(suiteName: "calendar-notch"))), calendar: calendar)
      try await draw(
        notch.frame(width: 600, height: 250).padding(24).foregroundStyle(.white).environment(\.colorScheme, .dark),
        CGSize(width: 648, height: 298), "notch-\(name)", backdrop: .black)
      try await draw(
        NookCalendar(calendar: calendar).frame(width: 176, height: 118).padding(16).foregroundStyle(.white).environment(\.colorScheme, .dark),
        CGSize(width: 208, height: 150), "nook-\(name)", backdrop: .black)
      let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
      try await draw(
        CalendarWidget(calendar: calendar).padding(.horizontal, 6).frame(width: CalendarWidget.width, height: 62)
          .shadow(color: .black.opacity(0.4), radius: 1).background(.black.opacity(0.35), in: shape).padding(16)
          .environment(\.colorScheme, .dark),
        CGSize(width: 246, height: 94), "dock-\(name)", backdrop: Color(red: 0.42, green: 0.56, blue: 0.66))
    }
    let calendar = shows[0].1
    let model = CalendarPanelModel()
    model.draft = await calendar.draft()
    model.draft?.title = "Dentist"
    try await draw(CalendarPanelView(controller: calendar, model: model, usesGlass: false).padding(16),
      CGSize(width: 344, height: 300), "form")
    try await draw(CalendarPage(calendar: calendar, store: UtilityStore(defaults: try XCTUnwrap(UserDefaults(suiteName: "calendar-page")))),
      CGSize(width: 700, height: 660), "page")
    try await draw(Image(nsImage: try XCTUnwrap(CalendarController.icon(day: 14))).padding(8), CGSize(width: 60, height: 40), "icon")
  }
}
