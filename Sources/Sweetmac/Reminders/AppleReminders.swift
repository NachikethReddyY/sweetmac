import EventKit

/// Mirrors timers into Apple Reminders, so iCloud can alert an iPhone or Apple Watch.
@MainActor final class AppleReminders {
  static let shared = AppleReminders()
  private lazy var events = EKEventStore()

  static var allowed: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

  func requestAccess() async -> Bool {
    (try? await events.requestFullAccessToReminders()) ?? false
  }

  /// Returns the new item's identifier, or nil when it couldn't be saved.
  func add(_ reminder: Reminder) -> String? {
    guard Self.allowed, let list = events.defaultCalendarForNewReminders() else { return nil }
    let item = EKReminder(eventStore: events)
    item.calendar = list
    item.title = reminder.title
    item.dueDateComponents = Calendar.current.dateComponents(
      [.year, .month, .day, .hour, .minute, .second, .timeZone], from: reminder.due)
    item.addAlarm(EKAlarm(absoluteDate: reminder.due))
    guard (try? events.save(item, commit: true)) != nil else { return nil }
    return item.calendarItemIdentifier
  }

  func complete(_ id: String) {
    guard Self.allowed, let item = events.calendarItem(withIdentifier: id) as? EKReminder else { return }
    item.isCompleted = true
    try? events.save(item, commit: true)
  }

  func remove(_ id: String) {
    guard Self.allowed, let item = events.calendarItem(withIdentifier: id) as? EKReminder else { return }
    try? events.remove(item, commit: true)
  }
}
