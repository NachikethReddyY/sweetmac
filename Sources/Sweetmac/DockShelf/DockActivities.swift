import Combine
import EventKit
import SwiftUI

/// Something under way right now.
struct DockActivity: Identifiable, Equatable {
  enum Kind: String { case focus, reminder, video, event }
  let kind: Kind
  /// The figure to read at a glance: a countdown or a share.
  var value: String
  var label: String
  var id: Kind { kind }

  var symbol: String {
    switch kind {
    case .focus: "rhombus.fill"
    case .reminder: "timer"
    case .video: "arrow.down"
    case .event: "calendar"
    }
  }
}

/// What is running across the suite, for the shelf. The section is only there while something is.
@MainActor final class DockActivities: ObservableObject {
  static let shared = DockActivities()
  /// An event is shown from this long before it starts until a little after.
  nonisolated static let lead: TimeInterval = 3600
  nonisolated static let linger: TimeInterval = 300

  @Published private(set) var items: [DockActivity] = []
  private let calendar = NotchCalendar()
  private var event: (title: String, start: Date)?
  private var looked = Date.distantPast
  var eventStart: Date? { items.contains { $0.kind == .event } ? event?.start : nil }

  /// Read once a second. The calendar, which changes rarely, once a minute, and only if access
  /// was already given: the shelf never asks.
  func refresh(now: Date = Date()) {
    var found: [DockActivity] = []
    if let time = FocusController.shared.menuTitle {
      found.append(.init(kind: .focus, value: time, label: FocusController.shared.store.clock.phase.title))
    }
    if let time = RemindersController.shared.menuTitle {
      found.append(.init(kind: .reminder, value: time, label: "Timer"))
    }
    let downloads = VideoController.shared.downloads.filter(\.active)
    if let first = downloads.first {
      var value = "…"
      if case .downloading(let share, _) = first.state { value = "\(Int((share * 100).rounded()))%" }
      found.append(.init(kind: .video, value: value, label: downloads.count > 1 ? "\(downloads.count) videos" : first.title))
    }
    if now.timeIntervalSince(looked) >= 60 {
      looked = now
      event = calendar.upcoming(now: now).first { Self.soon($0.start, now: now) }.map { ($0.title, $0.start) }
    }
    if let event, Self.soon(event.start, now: now) {
      found.append(.init(kind: .event, value: Self.countdown(to: event.start, now: now), label: event.title))
    }
    if found != items { items = found }
  }

  nonisolated static func soon(_ start: Date, now: Date) -> Bool {
    let wait = start.timeIntervalSince(now)
    return wait <= lead && wait >= -linger
  }

  nonisolated static func countdown(to start: Date, now: Date) -> String {
    let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
    return minutes > 0 ? "\(minutes) min" : "Now"
  }

  /// A click does the obvious thing with it.
  func open(_ activity: DockActivity) {
    switch activity.kind {
    case .focus: FocusController.shared.toggle()
    case .reminder: RemindersController.shared.toggleWidget()
    case .video:
      NotificationCenter.default.post(name: .openPage, object: SuitePage.video)
    case .event: NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
    }
  }
}

struct ActivitiesWidget: View {
  static let item: CGFloat = 100
  @ObservedObject private var activities = DockActivities.shared
  @Environment(\.dockZoom) private var zoom

  private func pt(_ size: CGFloat) -> CGFloat { size / zoom }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(activities.items) { activity in
        Button { activities.open(activity) } label: {
          HStack(spacing: pt(6)) {
            Image(systemName: activity.symbol).font(.system(size: pt(11), weight: .semibold))
              .frame(width: pt(24), height: pt(24)).background(.primary.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 0) {
              Text(activity.value).font(.system(size: pt(13), weight: .semibold)).monospacedDigit()
              Text(activity.label).font(.system(size: pt(11))).opacity(0.85)
            }
            .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
          }
          .frame(width: pt(Self.item - 6))
          .padding(.horizontal, pt(3))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(activity.label): \(activity.value)")
        .accessibilityLabel("\(activity.label) \(activity.value)")
      }
    }
  }
}
