import SwiftUI

/// One event, drawn the same way in the menu bar, the notch and the Dock Shelf.
struct EventRow: View {
  enum Style {
    /// Times in a column, as in a menu.
    case line(times: CGFloat)
    /// The time under the title, for narrow places.
    case stacked
  }

  let event: CalendarEvent
  /// The day it is listed under; an event over several days reads differently on each.
  let day: Date
  let now: Date
  let clock: CalendarClock
  var style = Style.stacked
  /// Text size; the rest follows it.
  var size: CGFloat = 13
  var selected = false
  var offersJoin = true
  var join: (CalendarEvent) -> Void = { _ in }

  private var over: Bool { event.isOver(now) && !event.isAllDay }
  private var canJoin: Bool { offersJoin && clock.canJoin(event, now: now) }
  private var faint: Color { selected ? .white.opacity(0.85) : .secondary }

  var body: some View {
    HStack(spacing: size * 0.62) {
      switch style {
      case .line(let times):
        HStack(alignment: .firstTextBaseline, spacing: size * 0.75) {
          Text(clock.label(event, on: day)).monospacedDigit().foregroundStyle(faint)
            .lineLimit(1).frame(width: times, alignment: .leading)
          HStack(alignment: .top, spacing: size * 0.55) {
            Circle().fill(bar).frame(width: size * 0.62, height: size * 0.62).padding(.top, size * 0.29)
              .overlay { if selected { Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1).padding(.top, size * 0.29) } }
            words(note)
          }
        }
      case .stacked:
        Capsule().fill(bar).frame(width: size * 0.24, height: size * 2.3)
        words(clock.status(event, now: now).map { status in event.isOn(now) ? status : "\(status), \(clock.time(event.start))" }
          ?? clock.when(event, now: now))
      }
      Spacer(minLength: 0)
      if canJoin { joinButton }
    }
    .font(.system(size: size))
    .opacity(over || event.standing != .on ? 0.75 : 1)
    .help(help)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(spoken)
  }

  private var bar: Color { Color(nsColor: event.color) }

  private func words(_ detail: String?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(event.title).fontWeight(isStacked ? .semibold : .regular).strikethrough(event.standing != .on)
        .foregroundStyle(selected ? .white : .primary)
      if let detail { Text(detail).font(.system(size: size * 0.85)).monospacedDigit().foregroundStyle(faint) }
    }.lineLimit(1).truncationMode(.tail)
  }

  private var isStacked: Bool { if case .stacked = style { true } else { false } }

  /// How it is going, and where Join leads.
  private var note: String? {
    if event.standing != .on { return event.standing == .declined ? "Declined" : "Cancelled" }
    let parts = [clock.status(event, now: now), canJoin ? event.link?.host() : nil].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var joinButton: some View {
    Button { join(event) } label: {
      Text("Join").font(.system(size: size * 0.88, weight: .semibold)).foregroundStyle(.white)
        .padding(.horizontal, size * 0.75).frame(height: size * 1.6)
        .background(selected ? Color.white.opacity(0.25) : Color(red: 0.1, green: 0.53, blue: 0.24), in: Capsule())
        .contentShape(Capsule())
    }
    .buttonStyle(.plain).help("Join at \(event.link?.host() ?? "")")
    .accessibilityLabel("Join \(event.title) at \(event.link?.host() ?? "")")
  }

  private var help: String {
    [event.title, clock.when(event, now: now), event.location, canJoin ? event.link?.host() : nil]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private var spoken: String {
    [event.title, clock.when(event, now: now), clock.status(event, now: now),
      event.standing == .on ? nil : event.standing == .declined ? "declined" : "cancelled"]
      .compactMap { $0 }.joined(separator: ", ")
  }

  /// Wide enough for the longest time shown, in 12 or 24 hours.
  static func times(_ days: [CalendarAgenda.Day], clock: CalendarClock, size: CGFloat) -> CGFloat {
    let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    let widths = days.flatMap { day in
      day.events.map { (clock.label($0, on: day.date) as NSString).size(withAttributes: [.font: font]).width }
    }
    return ceil(widths.max() ?? 0) + 1
  }
}

/// Says what is missing and offers the one button that helps, in place of events.
struct CalendarPrompt: View {
  @ObservedObject var controller: CalendarController
  let place: CalendarController.Place
  var size: CGFloat = 13

  var body: some View {
    let denied = controller.access == .denied
    VStack(alignment: .leading, spacing: size * 0.6) {
      Text(denied ? "Sweetmac can’t see your calendar" : "See today’s events here").fontWeight(.semibold)
      Text(denied
        ? "Turn on Sweetmac in System Settings, under Privacy & Security → Calendars."
        : "macOS asks first. Events stay on this Mac.")
        .font(.system(size: size * 0.88)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Button(denied ? "Open System Settings" : "Show Calendar") {
        denied ? controller.openPrivacy() : controller.set(place, true)
      }.controlSize(size < 13 ? .small : .regular)
    }
    .font(.system(size: size)).frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// What hangs from the menu bar item: the day, then what to do about it.
struct CalendarPanelView: View {
  @ObservedObject var controller: CalendarController
  @ObservedObject var model: CalendarPanelModel
  var close: () -> Void = {}
  var compose: () -> Void = {}
  var options: () -> Void = {}
  var resize: (CGSize) -> Void = { _ in }
  var usesGlass = true

  /// More than this scrolls.
  private static let most = 10

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      if model.draft != nil {
        NewEventForm(controller: controller, model: model, close: close)
      } else {
        if !controller.running {
          CalendarPrompt(controller: controller, place: .menuBar).padding(10)
        } else {
          agenda
        }
        rule
        if controller.running { action(.new, "New Event", "plus.circle", compose) }
        action(.open, "Open Calendar", "calendar", controller.openCalendar)
        rule
        more
      }
    }
    .padding(5).frame(width: 312)
    .fixedSize(horizontal: false, vertical: true)
    .modifier(CalendarSurface(shape: shape, usesGlass: usesGlass))
    .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // The panel has the keyboard without the app being active, so draw controls as usable.
    .environment(\.controlActiveState, .key)
  }

  /// Leaving a row comes after arriving at the next, which must stay lit.
  private func point(at row: CalendarPanelModel.Row, _ over: Bool) {
    if over { model.selected = row } else if model.selected == row { model.selected = nil }
  }

  // MARK: Events

  @ViewBuilder private var agenda: some View {
    let days = controller.agenda.days
    if days.flatMap(\.events).count > Self.most {
      ScrollViewReader { scroll in
        ScrollView { list(days) }.frame(height: 330)
          .onAppear {
            // The morning is out of the way by the afternoon.
            guard let event = controller.agenda.headline, let day = days.first(where: { $0.events.contains(event) }) else { return }
            scroll.scrollTo(CalendarPanelModel.Row.event(event.id, day.date), anchor: .center)
          }
          .onChange(of: model.selected) { _, row in if let row { scroll.scrollTo(row) } }
      }
    } else {
      list(days)
    }
  }

  private func list(_ days: [CalendarAgenda.Day]) -> some View {
    let times = EventRow.times(days, clock: controller.clock, size: 13)
    let today = controller.clock.span(controller.now).start
    return VStack(alignment: .leading, spacing: 0) {
      if days.first?.date != today {
        header(today)
        Text(controller.loaded ? "Nothing more today" : "Looking…").foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 24)
      }
      ForEach(days) { day in
        header(day.date)
        ForEach(day.events) { event in row(event, day.date, times) }
      }
    }.font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func header(_ day: Date) -> some View {
    HStack {
      Text(controller.clock.day(day, now: controller.now))
      Spacer()
      Text(controller.clock.date(day)).fontWeight(.regular)
    }
    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 3)
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }

  private func row(_ event: CalendarEvent, _ day: Date, _ times: CGFloat) -> some View {
    let id = CalendarPanelModel.Row.event(event.id, day)
    let selected = model.selected == id
    return EventRow(
      event: event, day: day, now: controller.now, clock: controller.clock, style: .line(times: times),
      selected: selected, join: controller.join
    )
    .padding(.horizontal, 10).padding(.vertical, 4).frame(minHeight: 24)
    .modifier(MenuHighlight(selected: selected) { point(at: id, $0) })
    .onTapGesture { controller.show(event) }
    .accessibilityAddTraits(.isButton).accessibilityHint("Shows it in Calendar")
    .accessibilityAction { controller.show(event) }
    .accessibilityActions { if controller.clock.canJoin(event, now: controller.now) { Button("Join") { controller.join(event) } } }
    .contextMenu {
      Button("Show in Calendar") { controller.show(event) }
      if controller.clock.canJoin(event, now: controller.now) {
        Button("Join at \(event.link?.host() ?? "")") { controller.join(event) }
        Button("Copy Link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(event.link?.absoluteString ?? "", forType: .string)
        }
      }
    }
    .id(id)
  }

  // MARK: Actions

  private var rule: some View { Divider().padding(.horizontal, 10).padding(.vertical, 5) }

  private func action(_ row: CalendarPanelModel.Row, _ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
    let selected = model.selected == row
    return Button(action: run) {
      HStack(spacing: 7) {
        Image(systemName: symbol).frame(width: 17).foregroundStyle(selected ? .white : .secondary)
        Text(title).foregroundStyle(selected ? .white : .primary)
        Spacer(minLength: 0)
      }
      .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 24)
      .modifier(MenuHighlight(selected: selected) { point(at: row, $0) })
    }.buttonStyle(.plain)
  }

  private var more: some View {
    let selected = model.selected == .options
    return Button(action: options) {
      HStack {
        Image(systemName: "ellipsis").frame(width: 17)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
      }
      .foregroundStyle(selected ? .white : .secondary)
      .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 24)
      .modifier(MenuHighlight(selected: selected) { point(at: .options, $0) })
    }
    .buttonStyle(.plain).help("Choose calendars and more").accessibilityLabel("Calendars and options")
  }
}

/// A menu item’s highlight, for the pointer and the arrow keys alike.
private struct MenuHighlight: ViewModifier {
  let selected: Bool
  let hover: (Bool) -> Void

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    content.background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: shape)
      .contentShape(shape).onHover(perform: hover)
  }
}

/// Liquid Glass over a thin veil, so small text stays readable on a busy desktop.
private struct CalendarSurface<S: InsettableShape>: ViewModifier {
  let shape: S
  let usesGlass: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  @ViewBuilder func body(content: Content) -> some View {
    if reduceTransparency || !usesGlass {
      content.background(Color(nsColor: .windowBackgroundColor), in: shape)
    } else if #available(macOS 26, *) {
      content.background(Color(nsColor: .windowBackgroundColor).opacity(0.45), in: shape).glassEffect(.regular, in: shape)
    } else {
      content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.primary.opacity(0.1)))
    }
  }
}

/// A small form for a new event. Only its Add button saves; Return doesn’t.
struct NewEventForm: View {
  @ObservedObject var controller: CalendarController
  @ObservedObject var model: CalendarPanelModel
  let close: () -> Void
  @FocusState private var naming: Bool

  var body: some View {
    let draft = Binding(
      get: { model.draft ?? EventDraft(now: controller.now, calendarID: "") },
      set: { if model.draft != nil { model.draft = $0 } })
    let parts: DatePickerComponents = draft.wrappedValue.isAllDay ? .date : [.date, .hourAndMinute]
    VStack(alignment: .leading, spacing: 11) {
      Text("New Event").font(.headline).accessibilityAddTraits(.isHeader)
      TextField("Title", text: draft.title).textFieldStyle(.roundedBorder).focused($naming)
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
        line("All day") { Toggle("All day", isOn: draft.isAllDay).toggleStyle(.switch).controlSize(.mini) }
        line("Starts") { DatePicker("Starts", selection: draft.start, displayedComponents: parts) }
        line("Ends") { DatePicker("Ends", selection: draft.end, displayedComponents: parts) }
        line("Calendar") {
          Picker("Calendar", selection: draft.calendarID) {
            ForEach(controller.calendars.filter(\.canAdd)) { Text($0.title).tag($0.id) }
          }
        }
      }
      if let problem = draft.wrappedValue.problem ?? model.problem {
        Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button("Cancel") { model.draft = nil }
        Button("Add Event") { save(draft.wrappedValue) }.buttonStyle(.borderedProminent)
          .disabled(model.saving || draft.wrappedValue.problem != nil)
      }
    }
    .padding(10)
    .onAppear {
      naming = true
      model.problem = nil
    }
  }

  private func line(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
    GridRow {
      Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing).accessibilityHidden(true)
      content().labelsHidden()
    }
  }

  private func save(_ draft: EventDraft) {
    model.saving = true
    Task {
      model.problem = await controller.add(draft)
      model.saving = false
      if model.problem == nil { model.draft = nil }
    }
  }
}
