import SwiftUI

/// The notch’s Calendar page: the coming week beside the month.
struct NotchCalendarPage: View {
  let notch: NotchController
  @ObservedObject var calendar: CalendarController = .shared
  @State private var selectedDay: Date?

  var body: some View {
    HStack(alignment: .top, spacing: 28) {
      VStack(alignment: .leading, spacing: 8) {
        header
        if !calendar.shows(.notch) || calendar.access != .allowed {
          CalendarPrompt(controller: calendar, place: .notch, size: 12)
        } else if calendar.loaded && days.isEmpty {
          Text(selectedDay == nil ? "Nothing in the next week" : "No events on this day").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
          ScrollView { agenda }
            .defaultScrollAnchor(.top)
            .id(selectedDay)
        }
      }.frame(width: 260, alignment: .leading)
      VStack(alignment: .trailing, spacing: 8) {
        HStack(spacing: 6) {
          if calendar.running {
            NotchRound(title: "New Event", symbol: "plus", side: 22) {
              notch.setExpanded(false)
              calendar.newEvent()
            }
          }
          NotchRound(title: "Open Calendar", symbol: "arrow.up.forward", side: 22) {
            notch.setExpanded(false)
            calendar.openCalendar()
          }
          NotchRound(title: "Calendars and Options", symbol: "ellipsis", side: 22) {
            // The notch stays open under the menu.
            notch.sliding = true
            calendar.openOptions(at: NSEvent.mouseLocation)
            notch.sliding = false
          }
          Spacer()
          Text(calendar.now.formatted(.dateTime.month(.abbreviated)).uppercased())
            .font(.system(size: 13, weight: .bold)).foregroundStyle(.red)
        }.frame(width: 236)
        MonthGrid(now: calendar.now, busy: calendar.shows(.notch) ? calendar.busy : [], calendar: calendar.clock.calendar, selected: $selectedDay)
      }.frame(maxWidth: .infinity, alignment: .trailing)
    }
    .onAppear { calendar.checkAccess() }
  }

  private var header: some View {
    HStack(spacing: 5) {
      Text(calendar.now.formatted(.dateTime.weekday(.abbreviated)).uppercased()).foregroundStyle(.red)
      Text(calendar.now.formatted(.dateTime.day()))
      if let week = calendar.personalWeek {
        Text("Week \(week)").foregroundStyle(.secondary)
      }
      if selectedDay != nil {
        Button("Upcoming") { selectedDay = nil }.buttonStyle(.borderless)
      }
    }.font(.system(size: 13, weight: .bold)).frame(height: 22)
  }

  private var days: [CalendarAgenda.Day] {
    guard let selectedDay else { return calendar.week }
    let events = calendar.events(on: selectedDay)
    return events.isEmpty ? [] : [.init(date: selectedDay, events: events)]
  }

  private var agenda: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(days) { day in
        if day.date != calendar.clock.calendar.startOfDay(for: calendar.now) {
          Text(calendar.clock.day(day.date, now: calendar.now))
            .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).padding(.top, 2)
        }
        ForEach(day.events) { event in
          EventRow(event: event, day: day.date, now: calendar.now, clock: calendar.clock, size: 12, join: calendar.join)
            .padding(.horizontal, 8).frame(height: 40)
            .background(Color(nsColor: event.color).opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle()).onTapGesture { calendar.show(event) }
            .accessibilityAddTraits(.isButton).accessibilityAction { calendar.show(event) }
        }
      }
    }
  }
}

/// This month, with a dot under the days that have something on them.
struct MonthGrid: View {
  let now: Date
  let busy: Set<Date>
  let calendar: Calendar
  var selected: Binding<Date?> = .constant(nil)

  var body: some View {
    let start = calendar.dateInterval(of: .month, for: now)?.start ?? now
    let days = calendar.range(of: .day, in: .month, for: now)?.count ?? 30
    // Weeks start where the system says they do.
    let blanks = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
    let names = (0..<7).map { calendar.veryShortWeekdaySymbols[($0 + calendar.firstWeekday - 1) % 7] }
    let today = calendar.component(.day, from: now)
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 2), count: 7), spacing: 3) {
      ForEach(Array(names.enumerated()), id: \.offset) { _, name in
        Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(height: 20)
      }
      ForEach(0..<(blanks + days), id: \.self) { index in
        let day = index - blanks + 1
        if day > 0 {
          let date = calendar.date(byAdding: .day, value: day - 1, to: start) ?? start
          Button {
            selected.wrappedValue = date
          } label: {
            VStack(spacing: 1) {
              Text("\(day)").font(.system(size: 12, weight: day == today ? .bold : .medium))
              .foregroundStyle(day == today ? .white : calendar.isDateInWeekend(date) ? .secondary : .primary)
              .frame(width: 24, height: 24).background(day == today ? Color.red : selected.wrappedValue == date ? Color.white.opacity(0.2) : .clear, in: Circle())
            Circle().fill(busy.contains(calendar.startOfDay(for: date)) ? Color.secondary : .clear)
                .frame(width: 3, height: 3)
            }
          }
          .buttonStyle(.plain)
          .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
          .accessibilityAddTraits(selected.wrappedValue == date ? .isSelected : [])
        } else {
          Color.clear.frame(height: 28)
        }
      }
    }.frame(width: 236)
  }
}

/// The next few events, as a block of the notch’s first page.
struct NookCalendar: View {
  @ObservedObject var calendar: CalendarController = .shared

  var body: some View {
    let coming = calendar.week.flatMap { day in day.events.map { (event: $0, day: day.date) } }.prefix(3)
    VStack(alignment: .leading, spacing: 6) {
      Text(calendar.now, format: .dateTime.weekday(.wide).day().month()).font(.system(size: 11, weight: .semibold))
        .foregroundStyle(NotchStyle.orange)
      if !calendar.shows(.notch) {
        NotchPill(title: "Show Calendar", height: 24) { calendar.set(.notch, true) }
      } else if calendar.access != .allowed {
        NotchPill(title: "Allow in Settings", height: 24, action: calendar.openPrivacy)
      } else if calendar.loaded && coming.isEmpty {
        Text("Nothing coming up").font(.system(size: 11)).foregroundStyle(.secondary)
      } else {
        ForEach(coming, id: \.event.id) { event, day in
          EventRow(event: event, day: day, now: calendar.now, clock: calendar.clock, size: 11, join: calendar.join)
        }
      }
      Spacer(minLength: 0)
    }.frame(maxWidth: .infinity, maxHeight: 118, alignment: .leading)
  }
}

/// The Calendar section of the Dock Shelf: what is on or next. A click shows the whole day.
struct CalendarWidget: View {
  static let width: CGFloat = 214
  @ObservedObject var calendar: CalendarController = .shared
  @Environment(\.dockZoom) private var zoom

  private func pt(_ size: CGFloat) -> CGFloat { size / zoom }

  var body: some View {
    let ready = calendar.shows(.dock) && calendar.access == .allowed
    Group {
      if !ready {
        plain(calendar.access == .denied ? "Calendar is off" : "Show Calendar",
          calendar.access == .denied ? "Allow it in Settings" : "See what’s next here")
      } else if let event = calendar.agenda.headline {
        EventRow(
          event: event, day: event.start, now: calendar.now, clock: calendar.clock, size: pt(13),
          offersJoin: event.isOn(calendar.now) || event.start.timeIntervalSince(calendar.now) <= CalendarAgenda.close,
          join: calendar.join)
      } else {
        plain(calendar.loaded ? "Nothing coming up" : "Calendar", calendar.clock.date(calendar.now))
      }
    }
    .padding(.horizontal, pt(4))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .onTapGesture { activate(ready: ready) }
    .accessibilityAction { activate(ready: ready) }
    .accessibilityAddTraits(.isButton).accessibilityHint(ready ? "Shows today’s events" : "")
  }

  private func activate(ready: Bool) {
    if ready { calendar.togglePanelAboveDock() }
    else if calendar.access == .denied { calendar.openPrivacy() }
    else { calendar.set(.dock, true) }
  }

  private func plain(_ title: String, _ detail: String) -> some View {
    HStack(spacing: pt(9)) {
      Image(systemName: "calendar").font(.system(size: pt(15), weight: .semibold))
        .frame(width: pt(34), height: pt(34)).background(.primary.opacity(0.14), in: Circle())
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(.system(size: pt(13), weight: .semibold))
        Text(detail).font(.system(size: pt(11))).opacity(0.85)
      }.lineLimit(1)
    }.accessibilityElement(children: .combine)
  }
}
