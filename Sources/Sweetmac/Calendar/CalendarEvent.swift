import AppKit

/// One event, copied out of EventKit so nothing else has to touch the calendar database.
struct CalendarEvent: Identifiable, Equatable, @unchecked Sendable {
  enum Standing: Equatable { case on, declined, cancelled }

  let id: String
  var title: String
  var start: Date
  var end: Date
  var isAllDay = false
  var color = NSColor.systemBlue
  /// Which calendar it is in, and its own name there, for opening it.
  var calendarID = ""
  var itemID = ""
  var recurs = false
  var location: String?
  /// Where to join, for a meeting.
  var link: URL?
  var standing = Standing.on

  init(
    id: String, title: String, start: Date, end: Date? = nil, isAllDay: Bool = false, color: NSColor = .systemBlue,
    calendarID: String = "", itemID: String = "", recurs: Bool = false, location: String? = nil, link: URL? = nil,
    standing: Standing = .on
  ) {
    self.id = id
    self.title = title
    self.start = start
    // A broken event could end before it starts.
    self.end = max(start, end ?? start.addingTimeInterval(1800))
    self.isAllDay = isAllDay
    self.color = color
    self.calendarID = calendarID
    self.itemID = itemID
    self.recurs = recurs
    self.location = location
    self.link = link
    self.standing = standing
  }

  /// A day or longer. It has a start worth counting down to, but isn’t what is “on now”.
  var isLong: Bool { isAllDay || end.timeIntervalSince(start) >= 86_400 }
  func isOver(_ now: Date) -> Bool { end <= now }
  func isOn(_ now: Date) -> Bool { start <= now && now < end }

  /// Calendar’s own link to an event, which it uses itself but doesn’t document.
  var showURL: URL? {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    guard !itemID.isEmpty, let name = itemID.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
    var day = ""
    if recurs {
      let stamp = DateFormatter()
      stamp.locale = Locale(identifier: "en_US_POSIX")
      stamp.timeZone = isAllDay ? .current : TimeZone(identifier: "UTC")
      stamp.dateFormat = isAllDay ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'"
      day = stamp.string(from: start) + "/"
    }
    return URL(string: "ical://ekevent/\(day)\(name)?method=show&options=more")
  }
}

/// Links that lead to a meeting on a service we know. Nothing else gets a Join button.
enum MeetingLink {
  /// Domains whose subdomains also count, with how a meeting’s path begins.
  private static let services: [(domain: String, paths: [String])] = [
    ("zoom.us", ["/j/", "/my/", "/s/", "/w/", "/wc/"]), ("zoomgov.com", ["/j/", "/my/", "/s/", "/w/", "/wc/"]),
    ("meet.google.com", ["/"]), ("teams.microsoft.com", ["/l/meetup-join/", "/meet/"]),
    ("teams.live.com", ["/meet/"]), ("webex.com", ["/"]), ("whereby.com", ["/"]), ("facetime.apple.com", ["/join"]),
  ]

  static func isMeeting(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == "https",
      // A name before an @ is how a link pretends to go somewhere it doesn’t.
      parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
      let host = parts.host?.lowercased()
    else { return false }
    return services.contains { service in
      (host == service.domain || host.hasSuffix("." + service.domain))
        && service.paths.contains { parts.path.lowercased().hasPrefix($0) && parts.path.count > 1 }
    }
  }

  /// The first one in an event’s link, place and notes.
  static func first(in texts: [String?]) -> URL? {
    for text in texts.compactMap({ $0 }) {
      var rest = text[...]
      while let range = rest.range(of: #"https://[^\s<>"]+"#, options: [.regularExpression, .caseInsensitive]) {
        let found = rest[range].trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}'’”"))
          .replacingOccurrences(of: "&amp;", with: "&")
        if let url = URL(string: found), isMeeting(url) { return url }
        rest = rest[range.upperBound...]
      }
    }
    return nil
  }
}

/// Writes times and days the way this Mac is set, 12 or 24 hours included.
struct CalendarClock {
  var calendar = Calendar.autoupdatingCurrent
  var locale = Locale.autoupdatingCurrent

  func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }

  /// Today, Tomorrow, or the date.
  func day(_ date: Date, now: Date) -> String {
    if calendar.isDate(date, inSameDayAs: now) { return "Today" }
    if calendar.isDate(date, inSameDayAs: self.day(after: now)) { return "Tomorrow" }
    return date.formatted(style.weekday(.wide).day().month(.wide))
  }

  func date(_ date: Date) -> String { date.formatted(style.weekday(.abbreviated).day().month(.abbreviated)) }

  /// The start and end of the day a moment is in, whatever daylight saving does to it.
  func span(_ date: Date) -> DateInterval {
    calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: calendar.startOfDay(for: date), duration: 86_400)
  }
  func day(after date: Date) -> Date { span(date).end }

  func isOn(_ event: CalendarEvent, day: DateInterval) -> Bool {
    event.start < day.end && (event.end > day.start || event.start >= day.start)
  }

  /// What the time column says for an event on one of its days.
  func label(_ event: CalendarEvent, on date: Date) -> String {
    let day = span(date)
    if event.isAllDay { return "all-day" }
    if event.start >= day.start { return time(event.start) }
    return event.end >= day.end ? "all-day" : "– " + time(event.end)
  }

  /// How it is going: “Now, until 10:30” or “in 12 min”. Nil while it is further off.
  func status(_ event: CalendarEvent, now: Date) -> String? {
    guard !event.isAllDay, event.standing == .on else { return nil }
    if event.isOn(now) {
      let sameDay = calendar.isDate(event.end, inSameDayAs: now)
      return "Now, until " + (sameDay ? time(event.end) : date(event.end))
    }
    let wait = event.start.timeIntervalSince(now)
    return wait > 0 && wait <= CalendarAgenda.horizon ? "in " + DockActivities.countdown(to: event.start, now: now) : nil
  }

  /// When it is, in full: “10:00 – 10:30”, with the day in front unless it is today.
  func when(_ event: CalendarEvent, now: Date) -> String {
    let today = calendar.isDate(event.start, inSameDayAs: now) || event.isOn(now)
    let prefix = today ? "" : day(event.start, now: now) + ", "
    if event.isAllDay { return prefix.isEmpty ? "All day" : prefix + "all day" }
    let ends = calendar.isDate(event.end, inSameDayAs: event.start) ? time(event.end) : date(event.end)
    return prefix + (event.end == event.start ? time(event.start) : "\(time(event.start)) – \(ends)")
  }

  func canJoin(_ event: CalendarEvent, now: Date) -> Bool {
    event.link != nil && event.standing == .on && !event.isOver(now)
      && (event.isOn(now) || calendar.isDate(event.start, inSameDayAs: now))
  }

  private var style: Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }
}
