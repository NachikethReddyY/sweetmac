import Combine
import SwiftUI

/// Today’s events for the menu bar, the notch and the Dock Shelf, each turned on by itself. It reads
/// the calendar when it changes, and otherwise sleeps until something shown would read differently.
@MainActor final class CalendarController: NSObject, ObservableObject {
  static let shared = CalendarController()

  enum Place: String, CaseIterable, Identifiable {
    // The first two were settings of the menu bar countdown and the notch, and keep their names.
    case menuBar = "meetingCountdown", notch = "notchCalendar", dock = "calendarDock"
    var id: Self { self }
  }
  static let leads = [0, 10, 30, 60]

  private let defaults: UserDefaults
  private let source: CalendarSource
  private let utilities: UtilityStore
  private let dock: DockShelfStore
  private let current: () -> Date
  private let showsItem: Bool
  let clock: CalendarClock

  @Published private(set) var places: Set<Place>
  @Published private(set) var access: CalendarAccess
  /// Turning it on was refused, by you or by a rule on this Mac.
  @Published private(set) var refused = false
  @Published private(set) var calendars: [CalendarInfo] = []
  /// Everything read, without the calendars and kinds switched off.
  @Published private(set) var events: [CalendarEvent] = []
  @Published private(set) var agenda = CalendarAgenda()
  @Published private(set) var now: Date
  /// The first read is in.
  @Published private(set) var loaded = false

  @Published var personalWeekStart: Date? {
    didSet { defaults.set(personalWeekStart, forKey: "calendarPersonalWeekStart") }
  }

  var personalWeek: Int? {
    guard let personalWeekStart else { return nil }
    let calendar = clock.calendar
    let elapsed = calendar.dateComponents([.day], from: calendar.startOfDay(for: personalWeekStart),
      to: calendar.startOfDay(for: now)).day ?? 0
    return elapsed >= 0 ? elapsed / 7 + 1 : nil
  }

  /// Calendars switched off, so new ones show by themselves.
  @Published var hidden: Set<String> {
    didSet {
      defaults.set(hidden.sorted(), forKey: "calendarHidden")
      update()
    }
  }
  @Published var showsAllDay: Bool {
    didSet {
      defaults.set(showsAllDay, forKey: "calendarAllDay")
      update()
    }
  }
  @Published var showsDeclined: Bool {
    didSet {
      defaults.set(showsDeclined, forKey: "calendarDeclined")
      update()
    }
  }
  /// How many minutes before the start the menu bar counts down. 0 is never.
  @Published var lead: Int {
    didSet {
      defaults.set(lead, forKey: "meetingLead")
      updateItem()
    }
  }

  private var installed: [String: String] = [:]
  private(set) var running = false
  private var read: [CalendarEvent] = []
  private var reading: Task<Void, Never>?
  private var alarm: Timer?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var watching: Set<AnyCancellable> = []
  private var item: NSStatusItem?
  private var shownItem = ""
  private lazy var panel = CalendarPanel(controller: self)

  init(
    defaults: UserDefaults = .standard, source: CalendarSource = EventKitSource(), utilities: UtilityStore = .shared,
    dock: DockShelfStore = .shared, clock: CalendarClock = CalendarClock(), showsItem: Bool = true,
    now: @escaping () -> Date = Date.init
  ) {
    self.defaults = defaults
    personalWeekStart = defaults.object(forKey: "calendarPersonalWeekStart") as? Date
    self.source = source
    self.utilities = utilities
    self.dock = dock
    self.clock = clock
    self.showsItem = showsItem
    current = now
    self.now = now()
    access = source.access
    places = Set(Place.allCases.filter { defaults.bool(forKey: $0.rawValue) })
    hidden = Set(defaults.stringArray(forKey: "calendarHidden") ?? [])
    showsAllDay = defaults.object(forKey: "calendarAllDay") as? Bool ?? true
    showsDeclined = defaults.bool(forKey: "calendarDeclined")
    lead = defaults.object(forKey: "meetingLead") as? Int ?? 30
  }

  // MARK: Turning on and off

  func observe() {
    // Events were part of the notch and the menu bar before they had a page of their own.
    if !places.isEmpty { utilities.install(.calendar) }
    utilities.$installations.sink { [weak self] states in MainActor.assumeIsolated { self?.changed(states) } }
      .store(in: &watching)
    dock.$config.map(\.hasCalendar).removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
      .sink { [weak self] has in
        MainActor.assumeIsolated {
          guard let self, has != self.places.contains(.dock) else { return }
          // Putting the section on the shelf is turning it on, but only its button may ask for access.
          if !has { self.set(.dock, false) } else if self.source.access == .allowed { self.set(.dock, true) }
        }
      }.store(in: &watching)
  }

  private func changed(_ states: [String: String]) {
    let removed = installed["calendar"] != nil && states["calendar"] == nil
    installed = states
    if removed { Place.allCases.forEach(drop) }
    apply()
  }

  private var enabled: Bool { installed["calendar"] == InstallationState.enabled.rawValue }

  /// On, and in a utility that is on too.
  private func isLive(_ place: Place) -> Bool {
    guard enabled, places.contains(place) else { return false }
    switch place {
    case .menuBar: return true
    case .notch: return installed["notch"] == InstallationState.enabled.rawValue
    case .dock: return installed["dockshelf"] == InstallationState.enabled.rawValue
    }
  }

  func shows(_ place: Place) -> Bool { enabled && places.contains(place) }

  func set(_ place: Place, _ on: Bool) { Task { await turn(place, on) } }

  /// The only way to the question about access, and only by turning something on.
  func turn(_ place: Place, _ on: Bool) async {
    refused = false
    guard on else {
      drop(place)
      return apply()
    }
    await askForAccess()
    guard access == .allowed else {
      refused = true
      return
    }
    places.insert(place)
    defaults.set(true, forKey: place.rawValue)
    if place == .dock && !dock.config.hasCalendar {
      let after = dock.config.left.firstIndex { $0.kind == .clock }.map { $0 + 1 } ?? 0
      dock.config.left.insert(DockWidget(kind: .calendar), at: after)
    }
    utilities.install(.calendar)
    utilities.setEnabled(true, for: .calendar)
    apply()
  }

  func askForAccess() async {
    if source.access == .notAsked { _ = await source.request() }
    checkAccess()
  }

  private func drop(_ place: Place) {
    places.remove(place)
    defaults.set(false, forKey: place.rawValue)
    if place == .dock && dock.config.hasCalendar {
      dock.config.left.removeAll { $0.kind == .calendar }
      dock.config.right.removeAll { $0.kind == .calendar }
    }
  }

  /// Access can be given or taken away in System Settings at any time.
  func checkAccess() {
    let next = source.access
    guard next != access else { return }
    access = next
    if next == .allowed { refused = false }
    apply()
  }

  private func apply() {
    let should = access == .allowed && Place.allCases.contains(where: isLive)
    if should && !running { start() } else if !should && running { stop() }
    updateItem()
  }

  private func start() {
    running = true
    source.watch { [weak self] in Task { @MainActor in self?.reload(soon: true) } }
    func listen(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
      observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { action() }
      }))
    }
    let reload: @MainActor () -> Void = { [weak self] in self?.reload() }
    listen(.default, .NSCalendarDayChanged, reload)
    listen(.default, .NSSystemClockDidChange, reload)
    listen(.default, .NSSystemTimeZoneDidChange) {
      NSTimeZone.resetSystemTimeZone()
      reload()
    }
    listen(.default, NSLocale.currentLocaleDidChangeNotification, reload)
    // Timers stand still while the Mac sleeps.
    listen(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification, reload)
    self.reload()
  }

  private func stop() {
    running = false
    source.watch(nil)
    observers.forEach { $0.0.removeObserver($0.1) }
    observers = []
    reading?.cancel()
    reading = nil
    alarm?.invalidate()
    alarm = nil
    read = []
    loaded = false
    calendars = []
    events = []
    agenda = CalendarAgenda()
  }

  // MARK: Reading

  /// The coming week, and this month for the notch’s calendar.
  private func days(_ now: Date) -> DateInterval {
    let today = clock.calendar.startOfDay(for: now)
    let week = clock.calendar.date(byAdding: .day, value: 8, to: today) ?? now
    let month = clock.calendar.dateInterval(of: .month, for: now) ?? DateInterval(start: today, end: week)
    return DateInterval(start: min(today, month.start), end: max(week, month.end))
  }

  /// A sync brings many changes at once, so those wait for a pause.
  func reload(soon: Bool = false) {
    reading?.cancel()
    reading = Task { [weak self] in
      if soon { try? await Task.sleep(for: .milliseconds(400)) }
      guard let self, !Task.isCancelled else { return }
      checkAccess()
      guard running else { return }
      let found = await source.read(days(current()))
      guard !Task.isCancelled, running else { return }
      read = found.events
      if calendars != found.calendars { calendars = found.calendars }
      if !loaded { loaded = true }
      update()
    }
  }

  private func update() {
    guard running else { return }
    let now = current()
    self.now = now
    let shown = read.filter {
      !hidden.contains($0.calendarID) && (showsAllDay || !$0.isAllDay) && (showsDeclined || $0.standing == .on)
    }
    if shown != events { events = shown }
    let next = CalendarAgenda(shown, now: now, clock: clock)
    if next != agenda { agenda = next }
    updateItem()
    wait(until: CalendarAgenda.change(after: now, events: shown, clock: clock), from: now)
  }

  private func wait(until date: Date, from now: Date) {
    alarm?.invalidate()
    let day = clock.calendar.startOfDay(for: now)
    let alarm = Timer(timeInterval: max(0.05, date.timeIntervalSince(now)), repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        // A new day needs the events of another one.
        if self.clock.calendar.startOfDay(for: self.current()) != day { self.reload() } else { self.update() }
      }
    }
    alarm.tolerance = 1
    RunLoop.main.add(alarm, forMode: .common)
    self.alarm = alarm
  }

  var isWaiting: Bool { alarm?.isValid == true }
  func events(on day: Date) -> [CalendarEvent] {
    CalendarAgenda.events(events, on: clock.span(day), clock: clock)
  }

  var week: [CalendarAgenda.Day] { CalendarAgenda.week(events, now: now, clock: clock) }
  var busy: Set<Date> { CalendarAgenda.busy(events, now: now, clock: clock) }
  /// What the menu bar counts down to.
  var soon: CalendarEvent? { CalendarCountdown.next(events, lead: TimeInterval(lead * 60), now: now) }
  /// The next one within the hour, for the Smart Card.
  var upcoming: CalendarEvent? {
    events.filter { !$0.isAllDay && $0.standing == .on && !$0.isOver(now) && DockActivities.soon($0.start, now: now) }
      .min { $0.start < $1.start }
  }

  // MARK: The menu bar

  private func updateItem() {
    guard showsItem, isLive(.menuBar) else {
      if let item {
        panel.close()
        NSStatusBar.system.removeStatusItem(item)
      }
      item = nil
      shownItem = ""
      return
    }
    if item == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      item.autosaveName = "SweetmacCalendar"
      item.button?.target = self
      item.button?.action = #selector(clicked)
      item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
      item.button?.imagePosition = .imageLeading
      self.item = item
    }
    let text = soon.map { CalendarCountdown.title($0, now: now) }
    let day = clock.calendar.component(.day, from: now)
    guard "\(day) \(text ?? "")" != shownItem else { return }
    shownItem = "\(day) \(text ?? "")"
    item?.button?.image = Self.icon(day: day)
    item?.button?.title = text.map { " " + $0 } ?? ""
    item?.button?.toolTip = text ?? "Today’s events"
    item?.button?.setAccessibilityLabel(text.map { "Calendar, \($0)" } ?? "Calendar")
  }

  /// Today’s date on a calendar page, where the system has it.
  static func icon(day: Int) -> NSImage? {
    let image = NSImage(systemSymbolName: "\(day).calendar", accessibilityDescription: "Calendar")
      ?? NSImage(systemSymbolName: "calendar", accessibilityDescription: "Calendar")
    let sized = image?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    sized?.isTemplate = true
    return sized
  }

  @objc private func clicked() {
    if NSApp.currentEvent?.type == .rightMouseDown, let frame = item?.button?.window?.frame {
      panel.close()
      return openOptions(at: CGPoint(x: frame.minX, y: frame.minY - 4))
    }
    togglePanel()
  }

  /// Under the menu bar item, or the page that turns one on.
  func togglePanel() {
    guard let window = item?.button?.window else { return openPage() }
    panel.toggle(.below(CGPoint(x: window.frame.midX, y: window.frame.minY - 4)), from: window)
  }

  /// Above the shelf where it was clicked.
  func togglePanelAboveDock() {
    let pointer = NSEvent.mouseLocation
    let top = DockShelfController.shared.top(at: pointer) ?? pointer.y
    panel.toggle(.above(CGPoint(x: pointer.x, y: top + 8)), from: NSApp.currentEvent?.window)
  }

  // MARK: Doing things

  /// Opens the form. Saving takes a click on its Add button.
  func newEvent() {
    guard running, calendars.contains(where: \.canAdd) else { return openCalendar() }
    if let window = item?.button?.window {
      panel.open(.below(CGPoint(x: window.frame.midX, y: window.frame.minY - 4)), from: window, composing: true)
    } else if let screen = NSScreen.main {
      panel.open(.below(CGPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY - 8)), from: nil, composing: true)
    }
  }

  func draft() async -> EventDraft {
    let usual = await source.usual()
    let calendars = calendars.filter(\.canAdd)
    let calendar = calendars.first { $0.id == usual } ?? calendars.first
    return EventDraft(now: current(), calendarID: calendar?.id ?? "", calendar: clock.calendar)
  }

  func add(_ draft: EventDraft) async -> String? {
    if let problem = draft.problem { return problem }
    do {
      try await source.save(draft)
      reload()
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func join(_ event: CalendarEvent) {
    guard let link = event.link, MeetingLink.isMeeting(link) else { return }
    panel.close()
    NSWorkspace.shared.open(link)
  }

  func show(_ event: CalendarEvent) {
    panel.close()
    guard let url = event.showURL, NSWorkspace.shared.open(url) else { return openCalendar() }
  }

  func openCalendar() {
    panel.close()
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
  }

  func openPage() {
    panel.close()
    NotificationCenter.default.post(name: .openPage, object: SuitePage.calendar)
  }

  /// Calendars in Privacy & Security, for when macOS no longer asks.
  func openPrivacy() {
    panel.close()
    Permission.calendars.openSettings()
  }

  func openOptions(at point: CGPoint) { options().popUp(positioning: nil, at: point, in: nil) }

  /// The choices behind “…”, the same everywhere.
  func options() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    if running {
      let accounts = Dictionary(grouping: calendars, by: \.account)
      for account in accounts.keys.sorted() {
        menu.addItem(.sectionHeader(title: account.isEmpty ? "Calendars" : account))
        for calendar in accounts[account] ?? [] {
          menu.addItem(ChoiceItem(calendar.title, on: !hidden.contains(calendar.id), color: calendar.color) { [weak self] in
            self?.hidden.formSymmetricDifference([calendar.id])
          })
        }
      }
      if !calendars.isEmpty { menu.addItem(.separator()) }
      menu.addItem(ChoiceItem("Show All-Day Events", on: showsAllDay) { [weak self] in self?.showsAllDay.toggle() })
      menu.addItem(ChoiceItem("Show Declined and Cancelled", on: showsDeclined) { [weak self] in self?.showsDeclined.toggle() })
      if shows(.menuBar) {
        let countdown = NSMenuItem(title: "Countdown in Menu Bar", action: nil, keyEquivalent: "")
        let times = NSMenu()
        for minutes in Self.leads {
          times.addItem(ChoiceItem(Self.name(lead: minutes), on: lead == minutes) { [weak self] in self?.lead = minutes })
        }
        countdown.submenu = times
        menu.addItem(countdown)
      }
      menu.addItem(.separator())
    }
    menu.addItem(ChoiceItem("Calendar Settings…") { [weak self] in self?.openPage() })
    return menu
  }

  static func name(lead: Int) -> String { lead == 0 ? "Off" : "\(lead) Minutes Before" }
}

/// A menu item that carries what it does.
private final class ChoiceItem: NSMenuItem {
  private let choose: @MainActor () -> Void

  init(_ title: String, on: Bool = false, color: NSColor? = nil, choose: @escaping @MainActor () -> Void) {
    self.choose = choose
    super.init(title: title, action: #selector(run), keyEquivalent: "")
    target = self
    state = on ? .on : .off
    if let color {
      image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
        color.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
      }
    }
  }
  required init(coder: NSCoder) { fatalError("Not made from a file") }
  @objc private func run() { MainActor.assumeIsolated { choose() } }
}
