import AppKit
import EventKit

enum CalendarAccess: Equatable { case notAsked, allowed, denied }

/// A calendar to choose from.
struct CalendarInfo: Identifiable, Equatable, @unchecked Sendable {
  let id: String
  var title: String
  var account: String
  var color: NSColor
  var canAdd = true
}

/// Where events come from. Tests use made-up ones, so they never reach the real calendar.
protocol CalendarSource: AnyObject, Sendable {
  var access: CalendarAccess { get }
  func request() async -> Bool
  func read(_ days: DateInterval) async -> (calendars: [CalendarInfo], events: [CalendarEvent])
  /// The calendar new events go in unless another is picked.
  func usual() async -> String?
  func save(_ draft: EventDraft) async throws
  /// Calls back when anything in the calendar changes. Nil stops.
  func watch(_ changed: (@Sendable () -> Void)?)
}

/// The one EventKit store behind every place that shows events. Nothing is opened until the first
/// read or request, and reading happens off the main thread.
final class EventKitSource: CalendarSource, @unchecked Sendable {
  private let queue = DispatchQueue(label: "sweetmac.calendar", qos: .userInitiated)
  /// Used on the queue only.
  private lazy var store = EKEventStore()
  private var observer: NSObjectProtocol?

  var access: CalendarAccess {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .fullAccess: .allowed
    case .notDetermined: .notAsked
    default: .denied
    }
  }

  private func work<Value>(_ body: @escaping (EKEventStore) throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { done in
      queue.async { done.resume(with: Result { try body(self.store) }) }
    }
  }

  func request() async -> Bool {
    guard let store = try? await work({ $0 }) else { return false }
    let allowed = (try? await store.requestFullAccessToEvents()) ?? false
    // A store opened before access was given has nothing in it.
    if allowed { try? await work { $0.reset() } }
    return allowed
  }

  func read(_ days: DateInterval) async -> (calendars: [CalendarInfo], events: [CalendarEvent]) {
    guard access == .allowed else { return ([], []) }
    let found = try? await work { store in
      let calendars = store.calendars(for: .event).map {
        CalendarInfo(
          id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "", color: $0.color ?? .systemBlue,
          canAdd: $0.allowsContentModifications)
      }
      let range = store.predicateForEvents(withStart: days.start, end: days.end, calendars: nil)
      return (calendars, store.events(matching: range).compactMap(Self.event))
    }
    return found ?? ([], [])
  }

  private static func event(_ event: EKEvent) -> CalendarEvent? {
    guard let start = event.startDate, let end = event.endDate else { return nil }
    let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let declined = event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true
    return CalendarEvent(
      // Every occurrence of a repeating event shares its identifier.
      id: "\(event.calendarItemIdentifier) \(start.timeIntervalSince1970)", title: title.isEmpty ? "Untitled" : title,
      start: start, end: end, isAllDay: event.isAllDay, color: event.calendar?.color ?? .systemBlue,
      calendarID: event.calendar?.calendarIdentifier ?? "", itemID: event.calendarItemIdentifier,
      recurs: event.hasRecurrenceRules, location: event.location,
      link: MeetingLink.first(in: [event.url?.absoluteString, event.location, event.notes]),
      standing: event.status == .canceled ? .cancelled : declined ? .declined : .on)
  }

  func usual() async -> String? { try? await work { $0.defaultCalendarForNewEvents?.calendarIdentifier } }

  func save(_ draft: EventDraft) async throws {
    try await work { store in
      let event = EKEvent(eventStore: store)
      let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
      event.title = title.isEmpty ? "New Event" : title
      event.isAllDay = draft.isAllDay
      event.startDate = draft.start
      event.endDate = draft.end
      event.calendar = store.calendar(withIdentifier: draft.calendarID) ?? store.defaultCalendarForNewEvents
      try store.save(event, span: .thisEvent, commit: true)
    }
  }

  func watch(_ changed: (@Sendable () -> Void)?) {
    queue.async { [self] in
      observer.map(NotificationCenter.default.removeObserver)
      observer = changed.map { changed in
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: nil) { _ in changed() }
      }
    }
  }
}
