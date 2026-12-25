import Combine
import EventKit
import SwiftUI

/// Counts down to the next event in the menu bar. Off until turned on, which is when it asks for
/// access to the calendar.
@MainActor final class MeetingCountdown: ObservableObject {
  static let shared = MeetingCountdown()
  /// This close, it goes ahead of a focus session or a timer.
  nonisolated static let urgent: TimeInterval = 600

  private let defaults: UserDefaults
  @Published private(set) var on: Bool
  @Published private(set) var problem: String?
  /// How many minutes before the start it appears.
  @Published var lead: Int {
    didSet {
      defaults.set(lead, forKey: "meetingLead")
      refresh()
    }
  }
  @Published private(set) var next: NotchEvent?
  @Published private(set) var title: String?
  @Published private(set) var isUrgent = false

  private let calendar = NotchCalendar()
  private var events: [NotchEvent] = []
  private var looked = Date.distantPast
  private var clock: Timer?
  private var changes: NSObjectProtocol?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    on = defaults.bool(forKey: "meetingCountdown")
    lead = defaults.object(forKey: "meetingLead") as? Int ?? 30
  }

  func observe() { if on { start() } }

  func set(_ on: Bool) {
    problem = nil
    guard on else { return turn(false) }
    guard !calendar.allowed else { return turn(true) }
    Task {
      let allowed = await calendar.requestAccess()
      turn(allowed)
      if !allowed { problem = "Allow Sweetmac in System Settings → Privacy & Security → Calendars." }
    }
  }

  private func turn(_ on: Bool) {
    self.on = on
    defaults.set(on, forKey: "meetingCountdown")
    if on { start() } else { stop() }
  }

  private func start() {
    stop()
    let clock = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    RunLoop.main.add(clock, forMode: .common)
    self.clock = clock
    changes = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { self?.looked = .distantPast }
    }
    refresh()
  }

  private func stop() {
    clock?.invalidate()
    clock = nil
    changes.map(NotificationCenter.default.removeObserver)
    changes = nil
    events = []
    looked = .distantPast
    show(nil, now: Date())
  }

  private func refresh(now: Date = Date()) {
    guard clock != nil else { return }
    // Read once a minute, and soon after a change.
    if now.timeIntervalSince(looked) >= 60 {
      looked = now
      events = calendar.upcoming(now: now)
    }
    show(Self.next(events, lead: TimeInterval(lead * 60), now: now), now: now)
  }

  private func show(_ event: NotchEvent?, now: Date) {
    if next != event { next = event }
    let text = event.map { Self.title($0, now: now) }
    if title != text { title = text }
    let close = event.map { $0.start.timeIntervalSince(now) <= Self.urgent } ?? false
    if isUrgent != close { isUrgent = close }
  }

  /// The first event about to start, or one that started a moment ago. One about to start goes
  /// ahead of one that has.
  nonisolated static func next(_ events: [NotchEvent], lead: TimeInterval, now: Date) -> NotchEvent? {
    let close = events.filter {
      let wait = $0.start.timeIntervalSince(now)
      return wait <= lead && wait > -DockActivities.linger
    }.sorted { $0.start < $1.start }
    guard let first = close.first else { return nil }
    guard first.start <= now else { return first }
    return close.first { $0.start > now && $0.start.timeIntervalSince(now) <= DockActivities.linger } ?? first
  }

  nonisolated static func title(_ event: NotchEvent, now: Date) -> String {
    let name = event.title.count > 20 ? event.title.prefix(19).trimmingCharacters(in: .whitespaces) + "…" : event.title
    let wait = DockActivities.countdown(to: event.start, now: now)
    return wait == "Now" ? "\(name) now" : "\(name) in \(wait)"
  }

  /// What the menu bar shows: one thing at a time.
  nonisolated static func menu(focus: String?, reminder: String?, meeting: String?, urgent: Bool)
    -> (text: String?, label: String, focusing: Bool)
  {
    if let meeting, urgent || (focus == nil && reminder == nil) { return (meeting, "Sweetmac, \(meeting)", false) }
    if let focus { return (focus, "Sweetmac, focusing, \(focus) left", true) }
    if let reminder { return (reminder, "Sweetmac, next timer in \(reminder)", false) }
    return (nil, "Sweetmac", false)
  }
}

/// The next event in the quick actions panel.
struct MeetingRow: View {
  let event: NotchEvent
  let title: String
  let close: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Circle().fill(Color(nsColor: event.color)).frame(width: 8, height: 8).padding(.horizontal, 7)
      VStack(alignment: .leading, spacing: 1) {
        Text(event.title).fontWeight(.medium).lineLimit(1)
        Text(event.start.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      if let link = event.link {
        Button("Join") {
          close()
          NSWorkspace.shared.open(link)
        }.controlSize(.small)
      }
    }.padding(.horizontal, 4).help(title)
  }
}

/// In the Menu Bar part of Settings.
struct MeetingSettings: View {
  @ObservedObject private var meeting = MeetingCountdown.shared

  var body: some View {
    Toggle(isOn: Binding(get: { meeting.on }, set: meeting.set)) {
      Text("Count down to the next event")
      Text("With a Join button in quick actions. Asks for Calendar access.")
    }
    if let problem = meeting.problem { Text(problem).font(.caption).foregroundStyle(.red) }
    if meeting.on {
      Picker("Show it", selection: $meeting.lead) {
        ForEach([10, 30, 60], id: \.self) { Text("\($0) minutes before").tag($0) }
      }
    }
  }
}
