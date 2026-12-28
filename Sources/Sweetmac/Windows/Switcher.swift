import ApplicationServices
import Carbon.HIToolbox
import Combine
import ScreenCaptureKit
import SwiftUI

/// The switcher's decisions, apart from the windows and the keys.
enum SwitcherRules {
  enum Action: Equatable {
    /// `appOnly` lists just the windows of the app in front.
    case open(back: Bool, appOnly: Bool)
    case move(Int)
    /// Up or down a row.
    case row(Int)
    case close, minimize, fullScreen, hide, quit
    case search, type(String), erase
    /// Ends the search and leaves the switcher open.
    case clear
    case commit, cancel
  }

  /// What a key press means. Nil leaves it for the app in front.
  static func action(
    code: Int, flags: CGEventFlags, open: CGEventFlags?, commandTab: Bool, searching: Bool = false,
    character: String = ""
  ) -> Action? {
    guard let open else {
      let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl])
      let back = flags.contains(.maskShift)
      if code == kVK_ANSI_Grave && held == .maskAlternate { return .open(back: back, appOnly: true) }
      guard code == kVK_Tab, held == .maskAlternate || (commandTab && held == .maskCommand) else { return nil }
      return .open(back: back, appOnly: false)
    }
    // Only while the key that opened it is still down.
    let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl])
    guard held == open else { return nil }
    switch code {
    case kVK_Tab, kVK_ANSI_Grave: return .move(flags.contains(.maskShift) ? -1 : 1)
    case kVK_RightArrow: return .move(1)
    case kVK_LeftArrow: return .move(-1)
    case kVK_DownArrow: return .row(1)
    case kVK_UpArrow: return .row(-1)
    case kVK_Return: return .commit
    case kVK_Escape: return searching ? .clear : .cancel
    case kVK_Delete: return searching ? .erase : nil
    default: break
    }
    let typed: Action? = character.count == 1 && character.first.map { $0.isLetter || $0.isNumber || $0 == " " } == true
      ? .type(character) : nil
    if searching { return typed }
    switch character.lowercased() {
    case "w": return .close
    case "m": return .minimize
    case "f": return .fullScreen
    case "h": return .hide
    case "q": return .quit
    case "/": return .search
    default:
      // Any other letter starts a search.
      return character != " " ? typed : nil
    }
  }

  /// Which windows are listed. A hidden app's windows on another desktop count as being there, not as hidden.
  static func lists(
    minimized: Bool, hidden: Bool, elsewhere: Bool, onScreen: Bool, scope: SwitcherScope, showsMinimized: Bool,
    showsHidden: Bool
  ) -> Bool {
    if minimized && !showsMinimized || hidden && !elsewhere && !showsHidden { return false }
    switch scope {
    case .all: return true
    case .desktop: return !elsewhere
    case .screen: return !elsewhere && onScreen
    }
  }

  /// Where the highlight starts: the window before the one you are in, or the latest if you aren't in any of them.
  static func start(back: Bool, inFirst: Bool, count: Int) -> Int {
    step(0, by: back ? -1 : inFirst ? 1 : 0, count: count)
  }

  /// As few rows as `width` allows, of much the same length, rather than full ones and a leftover.
  static func balanced(_ widths: [CGFloat], into width: CGFloat, spacing: CGFloat) -> [[Int]] {
    let best = rows(widths, into: width, spacing: spacing)
    guard best.count > 1 else { return best }
    var low = widths.max() ?? 0, high = width
    for _ in 0..<12 {
      let middle = (low + high) / 2
      if rows(widths, into: middle, spacing: spacing).count > best.count { low = middle } else { high = middle }
    }
    return rows(widths, into: high, spacing: spacing)
  }

  /// Items packed left to right into rows no wider than `width`, as their indices.
  static func rows(_ widths: [CGFloat], into width: CGFloat, spacing: CGFloat) -> [[Int]] {
    var rows: [[Int]] = []
    var used: CGFloat = 0
    for (index, item) in widths.enumerated() {
      if rows.isEmpty || used + spacing + item > width {
        rows.append([index])
        used = item
      } else {
        rows[rows.count - 1].append(index)
        used += spacing + item
      }
    }
    return rows
  }

  /// The item closest to straight above or below, with each row centred.
  static func vertical(_ index: Int, by: Int, rows: [[Int]], widths: [CGFloat], spacing: CGFloat) -> Int {
    guard let at = rows.firstIndex(where: { $0.contains(index) }) else { return index }
    let target = rows[step(at, by: by, count: rows.count)]
    func centres(_ row: [Int]) -> [(Int, CGFloat)] {
      var x = -(row.map { widths[$0] }.reduce(0, +) + spacing * CGFloat(row.count - 1)) / 2
      return row.map { item in
        defer { x += widths[item] + spacing }
        return (item, x + widths[item] / 2)
      }
    }
    let here = centres(rows[at]).first { $0.0 == index }?.1 ?? 0
    return centres(target).min { abs($0.1 - here) < abs($1.1 - here) }?.0 ?? index
  }

  static func step(_ index: Int, by: Int, count: Int) -> Int {
    count > 0 ? ((index + by) % count + count) % count : 0
  }

  /// Apps most recently used first; any not seen yet keep their order after them.
  static func order(_ apps: [pid_t], recent: [pid_t]) -> [pid_t] {
    recent.filter(apps.contains) + apps.filter { !recent.contains($0) }
  }

  /// The desktop a window is on: the current one if it is there, else the first that holds it.
  static func home(of app: String, desktops: [Desktop], current: UUID, hidden: Bool) -> UUID {
    let holds = desktops.filter { $0.apps.contains(app) }
    if !hidden || holds.contains(where: { $0.id == current }) { return current }
    return holds.first?.id ?? current
  }
}

enum SwitcherStyle: String, CaseIterable {
  case thumbnails = "Thumbnails", icons = "Icons", list = "List"
}

/// ⌥Tab through every window on every desktop. Choosing one on another desktop takes you there,
/// and leaves this desktop as it was.
@MainActor final class Switcher: ObservableObject {
  static let shared = Switcher()

  struct Entry: Identifiable {
    let id = UUID()
    let app: NSRunningApplication
    let icon: NSImage
    let number: CGWindowID
    let window: AXUIElement?
    var local: NSWindow? = nil
    let name: String
    let title: String
    let frame: CGRect
    let desktop: UUID
    var minimized = false
    /// Its app was hidden when the list was made.
    var hidden = false
    var image: CGImage?
  }

  private let defaults: UserDefaults

  @Published var on: Bool { didSet { defaults.set(on, forKey: "switcher.enabled"); refresh() } }
  @Published var commandTab: Bool { didSet { defaults.set(commandTab, forKey: "switcher.commandTab") } }
  @Published var style: SwitcherStyle {
    didSet { defaults.set(style.rawValue, forKey: "switcher.style") }
  }
  @Published var size: SwitcherSize { didSet { defaults.set(size.rawValue, forKey: "switcher.size") } }
  @Published var titles: Bool { didSet { defaults.set(titles, forKey: "switcher.titles") } }
  @Published var scope: SwitcherScope { didSet { defaults.set(scope.rawValue, forKey: "switcher.scope") } }
  @Published var minimized: Bool { didSet { defaults.set(minimized, forKey: "switcher.minimized") } }
  @Published var hidden: Bool { didSet { defaults.set(hidden, forKey: "switcher.hidden") } }
  @Published private(set) var entries: [Entry] = []
  @Published private(set) var index = 0
  /// Counts windows closed from here, which the picker shrinks smoothly for.
  @Published private(set) var closed = 0
  /// Nil until "/" or a letter starts a search.
  @Published private(set) var query: String?
  /// The window under the pointer, once the pointer has moved.
  @Published private(set) var hovered: UUID?
  /// Says what the keys do, for someone who has stopped to look.
  @Published private(set) var hinting = false
  /// Where the shown windows go.
  private(set) var layout = SwitcherLayout()
  /// Where they all go, which searching goes back to.
  private var whole = SwitcherLayout()
  /// The most the cards may cover, from the screen it opens on.
  private var room = CGSize(width: 1100, height: 620)
  /// Where the pointer was left. Opening under it, or nudging it, must not change the choice.
  private var resting = CGPoint.zero

  /// The modifier holding it open. Nil while closed.
  private var holding: CGEventFlags?
  private var panel: Panel?
  private var showing: Task<Void, Never>?
  private var capturing: Task<Void, Never>?
  private var lingering: Task<Void, Never>?
  /// The last picture of each window, kept in memory so the next opening has them straight away.
  private var pictures: [AXUIElement: CGImage] = [:]
  private var icons: [pid_t: NSImage] = [:]
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var recent: [pid_t] = []
  private var observer: NSObjectProtocol?
  private var retry: Timer?
  private var available = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    on = defaults.object(forKey: "switcher.enabled") as? Bool ?? true
    commandTab = defaults.bool(forKey: "switcher.commandTab")
    style = SwitcherStyle(rawValue: defaults.string(forKey: "switcher.style") ?? "") ?? .thumbnails
    size = SwitcherSize(rawValue: defaults.string(forKey: "switcher.size") ?? "") ?? .medium
    scope = SwitcherScope(rawValue: defaults.string(forKey: "switcher.scope") ?? "") ?? .all
    titles = defaults.object(forKey: "switcher.titles") as? Bool ?? true
    minimized = defaults.object(forKey: "switcher.minimized") as? Bool ?? true
    hidden = defaults.object(forKey: "switcher.hidden") as? Bool ?? true
  }

  /// The windows left after searching; `index` counts through these.
  var shown: [Entry] {
    guard let query, !query.isEmpty else { return entries }
    return entries.filter {
      $0.title.localizedCaseInsensitiveContains(query) || $0.name.localizedCaseInsensitiveContains(query)
    }
  }

  /// Works out the places again after the list or the search changes.
  private func arrange() {
    func aspects(_ list: [Entry]) -> [CGFloat] { list.map { $0.frame.width / max($0.frame.height, 1) } }
    whole = SwitcherLayout.fit(aspects(entries), style: style, size: size, room: room)
    layout = query?.isEmpty == false ? whole.filtered(aspects(shown), style: style) : whole
  }

  /// What a window's card says.
  func info(_ entry: Entry, at: Int) -> WindowCard.Info {
    let store = DesktopController.shared.store
    let desktop = entry.desktop == store.current ? nil : store.desktops.first { $0.id == entry.desktop }
    // Where choosing it will take you matters most.
    let state: WindowState? =
      if let desktop {
        .desktop(name: desktop.name, symbol: desktop.symbol ?? "rectangle.on.rectangle")
      } else {
        entry.minimized ? .minimized : entry.hidden ? .hidden : nil
      }
    return WindowCard.Info(
      icon: entry.icon, app: entry.name, title: entry.title, image: style == .thumbnails ? entry.image : nil,
      aspect: entry.frame.width / max(entry.frame.height, 1), state: state,
      dimmed: entry.minimized || entry.hidden && desktop == nil, minimized: entry.minimized, selected: at == index,
      hovered: hovered == entry.id, showsTitle: titles, style: style, tile: layout.tile,
      size: layout.frames.indices.contains(at) ? layout.frames[at].size : .zero)
  }

  /// Shows made-up windows, for drawing it without anyone's real ones.
  func stage(_ list: [Entry], index: Int = 0, query: String? = nil, hinting: Bool = false, room: CGSize) {
    self.room = room
    entries = list
    self.query = query
    self.index = index
    self.hinting = hinting
    arrange()
  }

  /// Follows the Window Snap utility.
  func setAvailable(_ value: Bool) {
    available = value
    refresh()
  }

  private func refresh() {
    guard available, on else { return stop() }
    if observer == nil {
      if let front = NSWorkspace.shared.frontmostApplication { recent = [front.processIdentifier] }
      observer = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self] note in
        let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        MainActor.assumeIsolated {
          guard let self, let pid else { return }
          self.recent = [pid] + self.recent.filter { $0 != pid }
        }
      }
      // Accessibility can be granted while we run.
      retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.listen() }
      }
    }
    listen()
  }

  private func stop() {
    cancel()
    panel = nil
    pictures = [:]
    icons = [:]
    retry?.invalidate()
    retry = nil
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observer = nil
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    source = nil
    port = nil
  }

  // MARK: Keys

  private func listen() {
    guard port == nil, AXIsProcessTrusted() else { return }
    let mask = [CGEventType.keyDown, .flagsChanged, .leftMouseDown].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    // At the HID level, which is ahead of macOS's own ⌘Tab.
    guard
      let port = CGEvent.tapCreate(
        tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let switcher = Unmanaged<Switcher>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { switcher.swallows(type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    self.port = port
    warm()
    source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
  }

  private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
    switch type {
    case .keyDown:
      let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
      // The letter on the key, whatever Option would make of it.
      let character = holding == nil ? "" : NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
      guard
        let action = SwitcherRules.action(
          code: code, flags: event.flags, open: holding, commandTab: commandTab, searching: query != nil,
          character: character)
      else { return false }
      switch action {
      case .open(let back, let appOnly):
        let held: CGEventFlags = event.flags.contains(.maskCommand) ? .maskCommand : .maskAlternate
        // Listing windows asks other apps, which must not stall the keyboard.
        holding = held
        let pressed = ContinuousClock.now
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self.open(back: back, appOnly: appOnly, pressed: pressed) }
        }
      case .move(let by): move(by)
      case .row(let by):
        rest()
        index = SwitcherRules.vertical(
          index, by: by, rows: layout.rows, widths: layout.frames.map(\.width), spacing: SwitcherLayout.spacing)
        announce()
      case .close, .minimize, .fullScreen, .hide, .quit:
        DispatchQueue.main.async { MainActor.assumeIsolated { self.act(action) } }
      case .search: search("")
      case .type(let letter): search((query ?? "") + letter)
      case .erase:
        if let query, !query.isEmpty { search(String(query.dropLast())) } else { search(nil) }
      case .clear: search(nil)
      case .commit: DispatchQueue.main.async { MainActor.assumeIsolated { self.commit() } }
      case .cancel: cancel()
      }
      return true
    case .leftMouseDown:
      if holding != nil, let panel, !panel.frame.contains(NSEvent.mouseLocation) {
        cancel()
      }
      return false
    case .flagsChanged:
      if let holding, !event.flags.contains(holding) {
        // After any opening still waiting its turn.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.commit() } }
      }
      return false
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      cancel()
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    default:
      return false
    }
  }

  // MARK: Windows

  /// What an app says about one of its windows. The frame is measured from the top of the main screen.
  struct Found {
    /// The window server's number for it, or 0.
    let id: CGWindowID
    let window: AXUIElement
    let title: String
    let frame: CGRect
    let minimized: Bool
  }

  /// An app's windows, asking for everything about each in one go. Safe away from the main thread.
  nonisolated static func find(_ pid: pid_t) -> [Found] {
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, 0.1)
    var list: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &list) == .success else { return [] }
    let wanted = [kAXSubroleAttribute, kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute]
    return (list as? [AXUIElement] ?? []).compactMap { window in
      AXUIElementSetMessagingTimeout(window, 0.1)
      var answer: CFArray?
      guard AXUIElementCopyMultipleAttributeValues(window, wanted as CFArray, [], &answer) == .success,
        let values = answer as? [AnyObject], values.count == wanted.count,
        let kind = values[0] as? String, kind == kAXStandardWindowSubrole || kind == kAXDialogSubrole,
        CFGetTypeID(values[2]) == AXValueGetTypeID(), CFGetTypeID(values[3]) == AXValueGetTypeID()
      else { return nil }
      var origin = CGPoint.zero, size = CGSize.zero
      guard AXValueGetValue(values[2] as! AXValue, .cgPoint, &origin),
        AXValueGetValue(values[3] as! AXValue, .cgSize, &size)
      else { return nil }
      return Found(
        id: WindowMover.id(of: window) ?? 0, window: window, title: values[1] as? String ?? "", frame: CGRect(origin: origin, size: size),
        minimized: values[4] as? Bool ?? false)
    }
  }

  /// Every app is asked at once, so the wait is for the slowest rather than all of them in turn.
  nonisolated static func find(in pids: [pid_t]) -> [[Found]] {
    var found = [[Found]](repeating: [], count: pids.count)
    found.withUnsafeMutableBufferPointer { slots in
      let slots = UncheckedSlots(slots: slots)
      DispatchQueue.concurrentPerform(iterations: pids.count) { slots.slots[$0] = find(pids[$0]) }
    }
    return found
  }

  /// Each app writes only its own slot.
  private struct UncheckedSlots: @unchecked Sendable { let slots: UnsafeMutableBufferPointer<[Found]> }

  private func windows() -> [Entry] {
    let apps = NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }
    let byPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    let desktops = DesktopController.shared
    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
    icons = icons.filter { byPID[$0.key] != nil }
    let pids = SwitcherRules.order(apps.map(\.processIdentifier), recent: recent)
    let external = zip(pids, Self.find(in: pids)).flatMap { pid, found -> [Entry] in
      guard let app = byPID[pid], !found.isEmpty else { return [] }
      let name = app.localizedName ?? "Window"
      let hidden = app.isHidden
      let icon = icons[pid] ?? app.icon ?? NSImage()
      icons[pid] = icon
      return found.map {
        Entry(
          app: app, icon: icon, number: $0.id, window: $0.window, name: name,
          title: $0.title.isEmpty ? name : $0.title,
          frame: WindowController.flipped($0.frame, mainHeight: mainHeight),
          desktop: desktops.home(of: $0.id, app: app), minimized: $0.minimized, hidden: hidden,
          image: pictures[$0.window])
      }
    }
    let app = NSRunningApplication.current
    let icon = app.icon ?? NSApp.applicationIconImage ?? NSImage()
    let local = NSApp.orderedWindows.filter {
      OwnWindows.isOrdinary($0) && ($0.isVisible || $0.isMiniaturized)
    }.map { window in
      Entry(app: app, icon: icon, number: CGWindowID(exactly: window.windowNumber) ?? 0,
        window: nil, local: window, name: "Sweetmac", title: window.title, frame: window.frame,
        desktop: desktops.store.current, minimized: window.isMiniaturized, hidden: app.isHidden)
    }
    let order = SwitcherRules.order(pids + [app.processIdentifier], recent: recent)
    let grouped = Dictionary(grouping: external + local) { $0.app.processIdentifier }
    return order.flatMap { grouped[$0] ?? [] }
  }

  private func open(back: Bool, appOnly: Bool, pressed: ContinuousClock.Instant) {
    guard holding != nil else { return }
    query = nil
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let all = windows()
    let open = Set(all.compactMap(\.window))
    pictures = pictures.filter { open.contains($0.key) }
    let pointer = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
    let current = DesktopController.shared.store.current
    entries = all.filter {
      (!appOnly || $0.app.processIdentifier == front)
        && SwitcherRules.lists(
          minimized: $0.minimized, hidden: $0.hidden, elsewhere: $0.desktop != current,
          onScreen: screen?.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) ?? true, scope: scope,
          showsMinimized: minimized, showsHidden: hidden)
    }
    guard !entries.isEmpty else { return cancel() }
    let visible = screen?.visibleFrame.size ?? CGSize(width: 1400, height: 800)
    room = CGSize(
      width: min(visible.width * 0.88, 1600) - SwitcherView.padding * 2,
      height: visible.height - (SwitcherView.margin + SwitcherView.padding) * 2)
    resting = pointer
    index = SwitcherRules.start(
      back: back, inFirst: entries.first?.app.processIdentifier == front, count: entries.count)
    arrange()
    // New pictures start now, so they are usually ready by the time the panel is.
    if style == .thumbnails { capturing = Task { [weak self] in await self?.capture(scale: screen?.backingScaleFactor ?? 2) } }
    // A quick tap goes straight back without the panel flashing up. Finding the windows counts towards the wait.
    showing = Task { [weak self] in
      // Drawn during the wait, though not for the quickest of taps.
      try? await Task.sleep(until: pressed + .milliseconds(35), clock: .continuous)
      guard !Task.isCancelled else { return }
      self?.prepare()
      try? await Task.sleep(until: pressed + .milliseconds(70), clock: .continuous)
      guard !Task.isCancelled else { return }
      self?.show()
    }
  }

  func move(_ by: Int) {
    rest()
    index = SwitcherRules.step(index, by: by, count: shown.count)
    announce()
  }

  /// The keyboard has it now, until the pointer moves again.
  private func rest() {
    resting = NSEvent.mouseLocation
    if hovered != nil { hovered = nil }
  }

  /// The panel never has the keyboard, so VoiceOver has to be told.
  private func announce() {
    guard NSWorkspace.shared.isVoiceOverEnabled, let panel, shown.indices.contains(index) else { return }
    NSAccessibility.post(
      element: panel, notification: .announcementRequested,
      userInfo: [
        .announcement: "\(shown[index].name), \(shown[index].title)",
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  /// Nil ends the search with the same window still chosen.
  private func search(_ text: String?) {
    let chosen = shown.indices.contains(index) ? shown[index].id : nil
    query = text
    arrange()
    index = text?.isEmpty == false ? 0 : shown.firstIndex { $0.id == chosen } ?? 0
  }

  func point(at entry: Entry) {
    if let at = shown.firstIndex(where: { $0.id == entry.id }), at != index { index = at }
  }

  func hover(_ entry: Entry) {
    guard hovered != entry.id else { return }
    let pointer = NSEvent.mouseLocation
    guard hovered != nil || hypot(pointer.x - resting.x, pointer.y - resting.y) > 4 else { return }
    hovered = entry.id
    point(at: entry)
  }

  func leave(_ entry: Entry) {
    // Nil would ask for another nudge before the next card.
    if hovered == entry.id { resting = CGPoint(x: -1e6, y: -1e6); hovered = nil }
  }

  /// One of the buttons on a card.
  func press(_ control: WindowControl, on entry: Entry) {
    switch control {
    case .close: act(.close, on: entry)
    case .minimize: act(.minimize, on: entry)
    case .fullScreen: act(.fullScreen, on: entry)
    case .quit: act(.quit, on: entry)
    }
  }

  func choose(_ entry: Entry) {
    point(at: entry)
    commit()
  }

  /// Closes, minimises, hides or quits without letting go of the switcher.
  func act(_ action: SwitcherRules.Action, on chosen: Entry? = nil) {
    guard let entry = chosen ?? (shown.indices.contains(index) ? shown[index] : nil) else { return }
    switch action {
    case .close:
      if let local = entry.local {
        local.performClose(nil)
        guard !local.isVisible else { return }
      } else {
        guard let window = entry.window, let button = WindowController.value(window, kAXCloseButtonAttribute),
          CFGetTypeID(button) == AXUIElementGetTypeID(),
          AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
        else { return }
      }
      entries.removeAll { $0.id == entry.id }
      closed += 1
    case .minimize:
      let minimized = !entry.minimized
      if let local = entry.local {
        if minimized { local.miniaturize(nil) } else { local.deminiaturize(nil) }
        guard local.isMiniaturized == minimized else { return }
      } else {
        guard let window = entry.window, AXUIElementSetAttributeValue(
          window, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse) == .success
        else { return }
      }
      if let at = entries.firstIndex(where: { $0.id == entry.id }) { entries[at].minimized = minimized }
    case .fullScreen:
      point(at: entry)
      return commit(fullScreen: true)
    case .hide:
      guard entry.hidden ? entry.app.unhide() : entry.app.hide() else { return }
      for at in entries.indices where entries[at].app.processIdentifier == entry.app.processIdentifier {
        entries[at].hidden = !entry.hidden
      }
    case .quit:
      // The app may still ask to save; it does that in its own window.
      guard entry.app.terminate() else { return }
      entries.removeAll { $0.app.processIdentifier == entry.app.processIdentifier }
      closed += 1
    default: return
    }
    guard !entries.isEmpty else { return cancel() }
    arrange()
    index = min(index, max(shown.count - 1, 0))
  }

  func cancel() {
    holding = nil
    showing?.cancel()
    showing = nil
    capturing?.cancel()
    capturing = nil
    lingering?.cancel()
    lingering = nil
    // Kept for next time, since making it is most of the wait.
    panel?.orderOut(nil)
    entries = []
    query = nil
    hovered = nil
    hinting = false
  }

  private func commit(fullScreen: Bool = false) {
    guard holding != nil, shown.indices.contains(index) else { return cancel() }
    let entry = shown[index]
    cancel()
    let desktops = DesktopController.shared
    let elsewhere = entry.desktop != desktops.store.current
    if elsewhere { desktops.go(to: entry.desktop, bringing: entry.app.bundleIdentifier, window: entry.number) }
    Task {
      // Apps being unhidden need a moment before their windows can be raised.
      if elsewhere || entry.app.isHidden {
        entry.app.unhide()
        try? await Task.sleep(for: .milliseconds(150))
      }
      Self.raise(entry)
      guard fullScreen else { return }
      if let local = entry.local { local.toggleFullScreen(nil); return }
      guard let window = entry.window else { return }
      // Coming out of the Dock, it has to land first.
      if entry.minimized { try? await Task.sleep(for: .milliseconds(450)) }
      let full = WindowController.value(window, "AXFullScreen") as? Bool == true
      AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, full ? kCFBooleanFalse : kCFBooleanTrue)
    }
  }

  private static func raise(_ entry: Entry) {
    if let local = entry.local {
      NSApp.activate(ignoringOtherApps: true)
      if local.isMiniaturized { local.deminiaturize(nil) }
      local.makeKeyAndOrderFront(nil)
      return
    }
    guard let window = entry.window else { return }
    if entry.minimized {
      AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }
    WindowMover.raise(window, of: entry.app.processIdentifier)
  }

  // MARK: Showing

  /// Puts the panel in place and draws it, still unseen.
  private func prepare() {
    guard holding != nil else { return }
    let pointer = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
    let panel = panel ?? makePanel()
    self.panel = panel
    // The whole screen, clear around the picker, so it can change size as windows close.
    panel.setFrame(screen.visibleFrame, display: true)
    panel.contentView?.layoutSubtreeIfNeeded()
  }

  private func show() {
    guard holding != nil, let panel else { return }
    panel.orderFrontRegardless()
    lingering = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.5))
      if !Task.isCancelled { self?.hinting = true }
    }
  }

  /// Draws the panel once unseen, since the first drawing takes far longer than the rest.
  private func warm() {
    guard panel == nil, let screen = NSScreen.main else { return }
    let next = makePanel()
    panel = next
    next.alphaValue = 0
    next.ignoresMouseEvents = true
    // Stand-ins, so the cards have been drawn once too.
    if holding == nil {
      stage(
        (0..<2).map { _ in
          Entry(
            app: .current, icon: NSImage(), number: 0, window: AXUIElementCreateApplication(getpid()), name: "",
            title: "Window", frame: CGRect(x: 0, y: 0, width: 800, height: 500), desktop: UUID())
        }, room: room)
    }
    next.setFrame(screen.visibleFrame, display: true)
    next.orderFrontRegardless()
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        if let self, self.holding == nil {
          next.orderOut(nil)
          self.entries = []
        }
        next.alphaValue = 1
        next.ignoresMouseEvents = false
      }
    }
  }

  private func makePanel() -> Panel {
    let host = FirstClickHostingView(rootView: SwitcherView(switcher: self))
    host.sizingOptions = []
    let next = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    next.isOpaque = false
    next.backgroundColor = .clear
    next.level = .popUpMenu
    next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    next.hidesOnDeactivate = false
    next.isReleasedWhenClosed = false
    next.animationBehavior = .none
    next.contentView = host
    return next
  }

  /// Takes every picture at once, and only with Screen Recording already allowed.
  private func capture(scale: CGFloat) async {
    guard CGPreflightScreenCaptureAccess(),
      let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
      !Task.isCancelled
    else { return }
    let windows = content.windows.filter { $0.windowLayer == 0 }
    let byID = Dictionary(windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
    let known = Set(entries.map(\.number))
    var spare = windows.filter { !known.contains($0.windowID) }
    // As sharp as it will be drawn, and no more.
    let most = CGSize(width: layout.tile * 2.1 * scale, height: layout.tile * scale)
    var jobs: [Task<Void, Never>] = []
    for entry in entries {
      let window: SCWindow
      if entry.number != 0 {
        guard let exact = byID[entry.number], exact.owningApplication?.processID == entry.app.processIdentifier
        else { continue }
        window = exact
      } else {
        let matches = spare.indices.filter {
          let candidate = spare[$0]
          return candidate.owningApplication?.processID == entry.app.processIdentifier
            && candidate.frame.size == entry.frame.size && candidate.title == entry.title
        }
        guard matches.count == 1, let match = matches.first else { continue }
        window = spare.remove(at: match)
      }
      jobs.append(Task { [weak self] in
        // One that fails keeps its last picture.
        guard !Task.isCancelled, let image = await Self.picture(of: window, within: most),
          !Task.isCancelled, let self, self.on else { return }
        if let window = entry.window { self.pictures[window] = image }
        if let at = self.entries.firstIndex(where: { $0.id == entry.id }) { self.entries[at].image = image }
      })
    }
    await withTaskCancellationHandler {
      for job in jobs { await job.value }
    } onCancel: { [jobs] in
      jobs.forEach { $0.cancel() }
    }
  }

  static func picture(of window: SCWindow, within most: CGSize) async -> CGImage? {
    let setup = SCStreamConfiguration()
    let scale = min(most.width / max(1, window.frame.width), most.height / max(1, window.frame.height))
    setup.width = max(1, Int(window.frame.width * scale))
    setup.height = max(1, Int(window.frame.height * scale))
    setup.showsCursor = false
    return try? await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: setup)
  }
}
