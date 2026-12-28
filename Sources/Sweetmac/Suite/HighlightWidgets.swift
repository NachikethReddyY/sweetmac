import SwiftUI

/// Live information on Highlight's home view. Search gives its space back to the results.
struct HighlightWidgets: View {
  let close: () -> Void
  @ObservedObject private var utilities = UtilityStore.shared
  @ObservedObject private var media = DockMedia.shared
  @ObservedObject private var calendar = CalendarController.shared
  @ObservedObject private var focus = FocusController.shared
  @ObservedObject private var reminders = RemindersController.shared
  @AppStorage("highlightWidgetMedia") private var showsMedia = true
  @AppStorage("highlightWidgetCalendar") private var showsCalendar = true
  @AppStorage("highlightWidgetFocus") private var showsFocus = true

  private var mediaVisible: Bool {
    showsMedia && (utilities.isEnabled(.notch) || utilities.isEnabled(.dockshelf))
  }
  private var calendarVisible: Bool { showsCalendar && utilities.isEnabled(.calendar) }
  private var focusVisible: Bool {
    showsFocus && (utilities.isEnabled(.focus) || utilities.isEnabled(.reminders))
  }

  var body: some View {
    if mediaVisible || calendarVisible || focusVisible {
      HStack(spacing: 8) {
        if mediaVisible {
          widget("Now Playing", symbol: media.current?.playing == true ? "pause.fill" : "play.fill",
            value: media.current?.title ?? "Nothing playing", detail: media.current?.detail ?? "Open media controls",
            tint: .pink) {
            if media.current != nil { media.toggle() } else { open(utilities.isEnabled(.dockshelf) ? .dockshelf : .notch) }
          }
        }
        if calendarVisible {
          let event = calendar.agenda.headline ?? calendar.agenda.days.first?.events.first
          widget("Calendar", symbol: "calendar", value: event?.title ?? Date.now.formatted(.dateTime.weekday(.wide).day()),
            detail: event.map { $0.isAllDay ? "All day" : calendar.clock.time($0.start) }
              ?? (calendar.access == .allowed ? "No upcoming events" : "Open Calendar settings"),
            tint: .orange) {
            if let event { close(); calendar.show(event) } else { open(.calendar) }
          }
        }
        if focusVisible {
          widget("Focus & Reminders", symbol: focus.menuTitle == nil ? "bell" : "timer",
            value: focus.menuTitle ?? reminders.menuTitle ?? "Ready",
            detail: focus.menuTitle != nil ? "Focus session" : reminders.store.active.first?.title ?? "Open timers",
            tint: .mint) {
            open(focus.menuTitle != nil || !utilities.isEnabled(.reminders) ? .focus : .reminders)
          }
        }
      }
      .padding(.horizontal, 12).padding(.top, 9)
    }
  }

  private func widget(_ title: String, symbol: String, value: String, detail: String,
    tint: Color, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 3) {
        Label(title, systemImage: symbol).font(.caption.weight(.medium)).foregroundStyle(tint)
        Text(value).font(.callout.weight(.semibold))
        Text(detail).font(.caption).foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 11).padding(.vertical, 9)
      .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 11))
    }.buttonStyle(.plain)
  }

  private func open(_ page: SuitePage) {
    close()
    NotificationCenter.default.post(name: .openPage, object: page)
  }
}
