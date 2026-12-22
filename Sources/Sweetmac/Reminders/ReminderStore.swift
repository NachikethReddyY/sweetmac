import Foundation

struct Reminder: Codable, Identifiable, Equatable {
  enum Outcome: String, Codable { case finished, deleted }
  enum Kind: String, Codable {
    case task = "Task", reminder = "Reminder"
    var symbol: String { self == .task ? "checkmark.circle" : "clock" }
  }
  var id = UUID()
  /// Missing in timers saved before there was a choice.
  var kind: Kind?
  var title: String
  var minutes: Int
  var created: Date
  var due: Date
  var ended: Date?
  var outcome: Outcome?
  /// The matching item in Apple Reminders, when sync is on.
  var externalID: String?

  func remaining(at now: Date = Date()) -> TimeInterval { max(0, due.timeIntervalSince(now)) }
  func progress(at now: Date = Date()) -> Double { min(1, remaining(at: now) / Double(minutes * 60)) }
  /// Time left as 5:00, with minutes running past sixty.
  func clock(at now: Date = Date()) -> String {
    let seconds = Int(remaining(at: now).rounded(.up))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
  /// Fits a ring: whole minutes rounded up, then seconds for the last one.
  func countdown(at now: Date = Date()) -> String {
    let seconds = Int(remaining(at: now).rounded(.up))
    return seconds > 60 ? String((seconds + 59) / 60) : "\(seconds)s"
  }
}

/// Timers and their history, saved as one small file on this Mac.
final class ReminderStore: ObservableObject {
  static let limit = 999
  static let historyLimit = 500
  static let defaultFile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".sweet/reminders/reminders.json")

  @Published private(set) var reminders: [Reminder] = []
  @Published private(set) var saveFailed = false
  private let file: URL

  init(file: URL = ReminderStore.defaultFile) {
    self.file = file
    guard let data = try? Data(contentsOf: file) else { return }
    if let saved = try? JSONDecoder().decode([Reminder].self, from: data) {
      reminders = saved
    } else {
      // Keep an unreadable file for recovery instead of overwriting it.
      try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))"))
      saveFailed = true
    }
  }

  var active: [Reminder] { reminders.filter { $0.outcome == nil }.sorted { $0.due < $1.due } }
  var history: [Reminder] {
    reminders.filter { $0.outcome != nil }.sorted { ($0.ended ?? $0.due) > ($1.ended ?? $1.due) }
  }

  static func clamp(_ minutes: Int) -> Int { min(limit, max(1, minutes)) }

  @discardableResult
  func add(_ title: String, minutes: Int, kind: Reminder.Kind = .reminder, now: Date = Date()) -> Reminder {
    let minutes = Self.clamp(minutes)
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let reminder = Reminder(
      kind: kind, title: name.isEmpty ? kind.rawValue : name, minutes: minutes, created: now,
      due: now.addingTimeInterval(Double(minutes * 60)))
    reminders.append(reminder)
    save()
    return reminder
  }

  @discardableResult
  func delete(_ id: Reminder.ID, now: Date = Date()) -> Reminder? {
    end(id, .deleted, at: now)
  }

  /// Moves every due timer to history and returns them, earliest first.
  func finishDue(now: Date = Date()) -> [Reminder] {
    active.filter { $0.due <= now }.compactMap { end($0.id, .finished, at: now) }
  }

  func link(_ id: Reminder.ID, to externalID: String) {
    guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
    reminders[index].externalID = externalID
    save()
  }

  func clearHistory() {
    reminders.removeAll { $0.outcome != nil }
    save()
  }

  private func end(_ id: Reminder.ID, _ outcome: Reminder.Outcome, at now: Date) -> Reminder? {
    guard let index = reminders.firstIndex(where: { $0.id == id && $0.outcome == nil })
    else { return nil }
    reminders[index].outcome = outcome
    reminders[index].ended = now
    let result = reminders[index]
    let old = history.dropFirst(Self.historyLimit).map(\.id)
    if !old.isEmpty { reminders.removeAll { old.contains($0.id) } }
    save()
    return result
  }

  private func save() {
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(reminders).write(to: file, options: .atomic)
      saveFailed = false
    } catch {
      saveFailed = true
    }
  }
}
