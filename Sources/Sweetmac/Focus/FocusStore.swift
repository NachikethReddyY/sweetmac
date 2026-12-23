import Foundation

enum FocusPhase: String, Codable {
  case focus, shortBreak, longBreak

  var title: String {
    switch self {
    case .focus: "Focus"
    case .shortBreak: "Short Break"
    case .longBreak: "Long Break"
    }
  }
}

/// How long each phase lasts and how they follow one another.
struct FocusPlan: Codable, Equatable {
  var focus = 25
  var shortBreak = 5
  var longBreak = 15
  /// Focus sessions before a long break.
  var rounds = 4

  func seconds(_ phase: FocusPhase) -> TimeInterval {
    let minutes =
      switch phase {
      case .focus: focus
      case .shortBreak: shortBreak
      case .longBreak: longBreak
      }
    return TimeInterval(max(1, minutes) * 60)
  }
}

/// Where the timer is. It holds an end date while running, so it survives sleep and relaunch.
struct FocusClock: Codable, Equatable {
  var phase = FocusPhase.focus
  /// Focus sessions finished since the last long break.
  var round = 0
  var endsAt: Date?
  /// Time left while paused. Nil before the phase has started.
  var held: TimeInterval?
  /// The planned length of a started phase, including any extension.
  var length: TimeInterval?

  var running: Bool { endsAt != nil }
  var started: Bool { length != nil }
}

/// Time spent in one focus session.
struct FocusRecord: Codable, Equatable {
  var ended: Date
  var seconds: Int
  /// False when the session was skipped or reset.
  var completed: Bool
}

struct FocusDay: Identifiable, Equatable {
  let date: Date
  var seconds = 0
  var sessions = 0
  var id: Date { date }
}

/// The timer and its history, saved as one small file on this Mac.
final class FocusStore: ObservableObject {
  static let historyDays = 400
  static let defaultFile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".sweet/focus/focus.json")

  private struct Saved: Codable {
    var clock: FocusClock
    var records: [FocusRecord]
  }

  @Published private(set) var clock = FocusClock()
  @Published private(set) var records: [FocusRecord] = []
  @Published private(set) var saveFailed = false
  @Published var plan: FocusPlan
  private let file: URL

  init(file: URL = FocusStore.defaultFile, plan: FocusPlan = FocusPlan()) {
    self.file = file
    self.plan = plan
    guard let data = try? Data(contentsOf: file) else { return }
    if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
      clock = saved.clock
      records = saved.records
    } else {
      // Keep an unreadable file for recovery instead of overwriting it.
      try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))"))
      saveFailed = true
    }
  }

  var length: TimeInterval { clock.length ?? plan.seconds(clock.phase) }

  func remaining(at now: Date = Date()) -> TimeInterval {
    if let endsAt = clock.endsAt { return max(0, endsAt.timeIntervalSince(now)) }
    return clock.held ?? length
  }

  /// The share of the phase still to go.
  func progress(at now: Date = Date()) -> Double { min(1, remaining(at: now) / length) }

  /// Time left as 24:59.
  func time(at now: Date = Date()) -> String {
    let seconds = Int(remaining(at: now).rounded(.up))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  // MARK: Controls

  func start(now: Date = Date()) {
    guard !clock.running else { return }
    let left = remaining(at: now)
    clock.length = length
    clock.endsAt = now.addingTimeInterval(left)
    clock.held = nil
    save()
  }

  func pause(now: Date = Date()) {
    guard clock.running else { return }
    clock.held = remaining(at: now)
    clock.endsAt = nil
    save()
  }

  func extend(minutes: Int, now: Date = Date()) {
    guard clock.started else { return }
    let extra = TimeInterval(minutes * 60)
    clock.length = length + extra
    if let endsAt = clock.endsAt {
      clock.endsAt = endsAt.addingTimeInterval(extra)
    } else {
      clock.held = remaining(at: now) + extra
    }
    save()
  }

  /// Starts the current phase over, keeping the time already focused.
  func reset(now: Date = Date()) {
    keepElapsed(now: now)
    clock = FocusClock(phase: clock.phase, round: clock.round)
    save()
  }

  /// Moves on without counting a finished session.
  func skip(now: Date = Date()) {
    keepElapsed(now: now)
    advance(completed: false)
  }

  /// Ends a phase whose time is up and returns it. The next phase waits to be started.
  func finishIfDue(now: Date = Date()) -> (phase: FocusPhase, ended: Date)? {
    guard let endsAt = clock.endsAt, endsAt <= now else { return nil }
    let phase = clock.phase
    if phase == .focus {
      records.append(FocusRecord(ended: endsAt, seconds: Int(length), completed: true))
    }
    advance(completed: true, now: now)
    return (phase, endsAt)
  }

  func clearHistory() {
    records = []
    save()
  }

  /// A minute or more of an abandoned focus session still counts as time focused.
  private func keepElapsed(now: Date) {
    guard clock.phase == .focus, clock.started else { return }
    let elapsed = Int(length - remaining(at: now))
    if elapsed >= 60 {
      records.append(FocusRecord(ended: now, seconds: elapsed, completed: false))
    }
  }

  private func advance(completed: Bool, now: Date = Date()) {
    var next = FocusClock(round: clock.round)
    switch clock.phase {
    case .focus:
      if completed { next.round += 1 }
      next.phase = next.round >= plan.rounds ? .longBreak : .shortBreak
    case .shortBreak: next.phase = .focus
    case .longBreak:
      next.phase = .focus
      next.round = 0
    }
    clock = next
    let oldest = now.addingTimeInterval(-TimeInterval(Self.historyDays * 86_400))
    records.removeAll { $0.ended < oldest }
    save()
  }

  // MARK: Progress

  /// Totals for each of the last `count` days, oldest first, ending today.
  func days(_ count: Int, now: Date = Date(), calendar: Calendar = .current) -> [FocusDay] {
    let today = calendar.startOfDay(for: now)
    var days = (0..<count).reversed().compactMap { back in
      calendar.date(byAdding: .day, value: -back, to: today).map { FocusDay(date: $0) }
    }
    let index = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($1.date, $0) })
    for record in records {
      guard let i = index[calendar.startOfDay(for: record.ended)] else { continue }
      days[i].seconds += record.seconds
      if record.completed { days[i].sessions += 1 }
    }
    return days
  }

  /// Days in a row with a finished session. Today doesn't break the run until it is over.
  func streak(now: Date = Date(), calendar: Calendar = .current) -> Int {
    let done = Set(records.filter(\.completed).map { calendar.startOfDay(for: $0.ended) })
    var day = calendar.startOfDay(for: now)
    if !done.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
    var count = 0
    while done.contains(day), let before = calendar.date(byAdding: .day, value: -1, to: day) {
      count += 1
      day = before
    }
    return count
  }

  private func save() {
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(Saved(clock: clock, records: records)).write(to: file, options: .atomic)
      saveFailed = false
    } catch {
      saveFailed = true
    }
  }
}
