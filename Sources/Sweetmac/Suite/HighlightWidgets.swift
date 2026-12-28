import SwiftUI

enum HighlightWidget: String, CaseIterable, Identifiable {
  case media, calendar, focus

  var id: Self { self }

  var title: String {
    switch self {
    case .media: "Now Playing"
    case .calendar: "Calendar"
    case .focus: "Focus & Reminders"
    }
  }

  static func ordered(_ saved: String) -> [Self] {
    var seen = Set<Self>()
    return (saved.split(separator: ",").compactMap { Self(rawValue: String($0)) } + allCases)
      .filter { seen.insert($0).inserted }
  }
}

struct HighlightWidgetSettings: View {
  @AppStorage("highlightWidgetOrder") private var order = ""
  @AppStorage("highlightWidgetMedia") private var media = true
  @AppStorage("highlightWidgetCalendar") private var calendar = true
  @AppStorage("highlightWidgetFocus") private var focus = true

  var body: some View {
    let widgets = HighlightWidget.ordered(order)
    Section("Highlight Widgets") {
      ForEach(Array(widgets.enumerated()), id: \.element) { index, widget in
        HStack {
          Toggle(widget.title, isOn: visibility(widget))
          Button("Move \(widget.title) earlier", systemImage: "chevron.up") { move(index, by: -1) }
            .labelStyle(.iconOnly).disabled(index == 0)
          Button("Move \(widget.title) later", systemImage: "chevron.down") { move(index, by: 1) }
            .labelStyle(.iconOnly).disabled(index == widgets.count - 1)
        }
        .buttonStyle(.borderless)
      }
    }
  }

  private func visibility(_ widget: HighlightWidget) -> Binding<Bool> {
    switch widget {
    case .media: $media
    case .calendar: $calendar
    case .focus: $focus
    }
  }

  private func move(_ index: Int, by offset: Int) {
    var widgets = HighlightWidget.ordered(order)
    let destination = index + offset
    guard widgets.indices.contains(index), widgets.indices.contains(destination) else { return }
    widgets.swapAt(index, destination)
    order = widgets.map(\.rawValue).joined(separator: ",")
  }
}

/// Live information on Highlight's home view. Search gives its space back to the results.
struct HighlightWidgets: View {
  let close: () -> Void
  @ObservedObject private var utilities = UtilityStore.shared
  @ObservedObject private var media = DockMedia.shared
  @ObservedObject private var calendar = CalendarController.shared
  @ObservedObject private var focus = FocusController.shared
  @ObservedObject private var reminders = RemindersController.shared
  @AppStorage("highlightWidgetOrder") private var order = ""
  @AppStorage("highlightWidgetMedia") private var showsMedia = true
  @AppStorage("highlightWidgetCalendar") private var showsCalendar = true
  @AppStorage("highlightWidgetFocus") private var showsFocus = true

  var body: some View {
    let widgets = HighlightWidget.ordered(order).filter(isVisible)
    if !widgets.isEmpty {
      HStack(spacing: 8) {
        ForEach(widgets) { card($0) }
      }
      .padding(.horizontal, 12).padding(.top, 9)
    }
  }

  private func isVisible(_ widget: HighlightWidget) -> Bool {
    switch widget {
    case .media: showsMedia && (utilities.isEnabled(.notch) || utilities.isEnabled(.dockshelf))
    case .calendar: showsCalendar && utilities.isEnabled(.calendar)
    case .focus: showsFocus && (utilities.isEnabled(.focus) || utilities.isEnabled(.reminders))
    }
  }

  @ViewBuilder private func card(_ kind: HighlightWidget) -> some View {
    switch kind {
    case .media:
      widget(kind.title, symbol: media.current?.playing == true ? "pause.fill" : "play.fill",
        value: media.current?.title ?? "Nothing playing", detail: media.current?.detail ?? "Open media controls",
        tint: .pink) {
        if media.current != nil { media.toggle() } else { open(utilities.isEnabled(.dockshelf) ? .dockshelf : .notch) }
      }
    case .calendar:
      let event = calendar.agenda.headline ?? calendar.agenda.days.first?.events.first
      widget(kind.title, symbol: "calendar", value: event?.title ?? Date.now.formatted(.dateTime.weekday(.wide).day()),
        detail: event.map { $0.isAllDay ? "All day" : calendar.clock.time($0.start) }
          ?? (calendar.access == .allowed ? "No upcoming events" : "Open Calendar settings"),
        tint: .orange) {
        if let event { close(); calendar.show(event) } else { open(.calendar) }
      }
    case .focus:
      widget(kind.title, symbol: focus.menuTitle == nil ? "bell" : "timer",
        value: focus.menuTitle ?? reminders.menuTitle ?? "Ready",
        detail: focus.menuTitle != nil ? "Focus session" : reminders.store.active.first?.title ?? "Open timers",
        tint: .mint) {
        open(focus.menuTitle != nil || !utilities.isEnabled(.reminders) ? .focus : .reminders)
      }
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
