import Foundation

/// What to show for a set of events at a moment. All of it is worked out here, without EventKit.
struct CalendarAgenda: Equatable {
  struct Day: Equatable, Identifiable {
    let date: Date
    var events: [CalendarEvent]
    var id: Date { date }
  }

  /// Countdowns run for the last hour before an event.
  static let horizon: TimeInterval = 3600
  /// This close, the next event goes ahead of one that is on.
  static let close: TimeInterval = 600

  /// Today, and tomorrow once today is finished. Days without events are left out.
  var days: [Day] = []
  /// What is on or next.
  var headline: CalendarEvent?
  /// Nothing timed is left today.
  var isDone = true

  init() {}

  init(_ events: [CalendarEvent], now: Date, clock: CalendarClock) {
    let today = clock.span(now)
    let all = Self.events(events, on: today, clock: clock)
    isDone = !all.contains { !$0.isAllDay && $0.standing == .on && !$0.isOver(now) }
    // Finished events stay, dimmed, until the last one is over.
    let shown = isDone ? all.filter { $0.isAllDay } : all
    if !shown.isEmpty { days.append(Day(date: today.start, events: shown)) }
    if isDone {
      let next = clock.span(today.end)
      // One that goes on from today has been listed already.
      let tomorrow = Self.events(events, on: next, clock: clock).filter { event in !shown.contains { $0.id == event.id } }
      if !tomorrow.isEmpty { days.append(Day(date: next.start, events: tomorrow)) }
    }
    let end = clock.span(today.end).end
    headline = Self.headline(events.filter { $0.start < end }, now: now)
  }

  /// All-day events first, then by start, with the longer of two that start together on top.
  static func sorted(_ events: [CalendarEvent]) -> [CalendarEvent] {
    events.sorted {
      if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
      if $0.start != $1.start { return $0.start < $1.start }
      if $0.end != $1.end { return $0.end > $1.end }
      return ($0.title, $0.id) < ($1.title, $1.id)
    }
  }

  private static func events(_ events: [CalendarEvent], on day: DateInterval, clock: CalendarClock) -> [CalendarEvent] {
    sorted(events.filter { clock.isOn($0, day: day) })
  }

  static func headline(_ events: [CalendarEvent], now: Date) -> CalendarEvent? {
    let live = events.filter { !$0.isAllDay && $0.standing == .on }
    let next = live.filter { $0.start > now }.min { ($0.start, $0.id) < ($1.start, $1.id) }
    // Of several at once, the one that began last is where you most likely are.
    let current = live.filter { $0.isOn(now) && !$0.isLong }.max { ($0.start, $0.id) < ($1.start, $1.id) }
    if let next, next.start.timeIntervalSince(now) <= close { return next }
    return current ?? next
  }

  /// The coming week by day, each event once, on the first of its days still to come.
  static func week(_ events: [CalendarEvent], now: Date, clock: CalendarClock) -> [Day] {
    let today = clock.calendar.startOfDay(for: now)
    let end = clock.calendar.date(byAdding: .day, value: 7, to: today) ?? now
    let coming = events.filter { !$0.isOver(now) && $0.start < end }
    let days = Dictionary(grouping: coming) { max(today, clock.calendar.startOfDay(for: $0.start)) }
    return days.keys.sorted().map { Day(date: $0, events: sorted(days[$0] ?? [])) }
  }

  /// Every day of this month with something on it.
  static func busy(_ events: [CalendarEvent], now: Date, clock: CalendarClock) -> Set<Date> {
    guard let month = clock.calendar.dateInterval(of: .month, for: now) else { return [] }
    var busy: Set<Date> = []
    for event in events where event.standing == .on {
      var day = clock.span(max(event.start, month.start))
      while day.start < month.end, clock.isOn(event, day: day) {
        busy.insert(day.start)
        day = clock.span(day.end)
      }
    }
    return busy
  }

  /// When anything shown will next read differently, so one timer can wait for exactly that.
  static func change(after now: Date, events: [CalendarEvent], clock: CalendarClock) -> Date {
    var next = clock.day(after: now)
    func consider(_ date: Date) { if date > now && date < next { next = date } }
    for event in events where !event.isAllDay && event.standing == .on {
      let wait = event.start.timeIntervalSince(now)
      if wait > 0 && wait <= horizon {
        consider(event.start.addingTimeInterval(-60 * ((wait / 60).rounded(.up) - 1)))
      } else {
        consider(event.start.addingTimeInterval(-horizon))
      }
      consider(event.start)
      // The menu bar says “now” for a little while.
      consider(event.start.addingTimeInterval(DockActivities.linger))
      consider(event.end)
    }
    return next
  }
}

/// The words beside the menu bar icon.
enum CalendarCountdown {
  /// The first event about to start, or one that started a moment ago. One about to start goes
  /// ahead of one that has.
  static func next(_ events: [CalendarEvent], lead: TimeInterval, now: Date) -> CalendarEvent? {
    guard lead > 0 else { return nil }
    let close = events.filter {
      let wait = $0.start.timeIntervalSince(now)
      return !$0.isAllDay && $0.standing == .on && wait <= lead && wait > -DockActivities.linger
        && (wait > 0 || !$0.isOver(now))
    }.sorted { $0.start < $1.start }
    guard let first = close.first else { return nil }
    guard first.start <= now else { return first }
    return close.first { $0.start > now && $0.start.timeIntervalSince(now) <= DockActivities.linger } ?? first
  }

  static func title(_ event: CalendarEvent, now: Date) -> String {
    let name = event.title.count > 20 ? event.title.prefix(19).trimmingCharacters(in: .whitespaces) + "…" : event.title
    let wait = DockActivities.countdown(to: event.start, now: now)
    return wait == "Now" ? "\(name) now" : "\(name) in \(wait)"
  }
}

/// An event being written. Nothing is saved until its Add button is clicked.
struct EventDraft: Equatable, Sendable {
  var title = ""
  var start: Date {
    // The length stays as it was when the start moves.
    didSet { end = end.addingTimeInterval(start.timeIntervalSince(oldValue)) }
  }
  var end: Date
  var isAllDay = false
  var calendarID: String

  /// The next full hour, for an hour.
  init(now: Date, calendarID: String, calendar: Calendar = .current) {
    let hour = calendar.dateInterval(of: .hour, for: now)?.end ?? now
    start = hour
    end = hour.addingTimeInterval(3600)
    self.calendarID = calendarID
  }

  var problem: String? {
    let late = isAllDay ? Calendar.current.startOfDay(for: end) < Calendar.current.startOfDay(for: start) : end < start
    return late ? "It ends before it starts." : nil
  }
}
